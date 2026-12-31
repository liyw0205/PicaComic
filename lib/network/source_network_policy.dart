import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pica_comic/network/cloudflare_session.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

enum SourceRetryHint { hardChallenge }

class PageRetryDecision {
  const PageRetryDecision(
      {required this.retry,
      this.delay = Duration.zero,
      this.hardChallenge = false});

  final bool retry;
  final Duration delay;
  final bool hardChallenge;
}

/// A stable category used by built-in and JavaScript comic sources.
///
/// The category intentionally does not include exception text.  Callers can
/// show a localized message while diagnostics retain only bounded counters.
enum SourceNetworkErrorKind {
  cancelled,
  timeout,
  connection,
  tls,
  authentication,
  rateLimited,
  server,
  client,
  responseTooLarge,
  circuitOpen,
  parse,
  unknown,
}

class SourceNetworkConfig {
  const SourceNetworkConfig({
    this.maxConcurrent = 4,
    this.minInterval = const Duration(milliseconds: 100),
    this.maxResponseBytes = 32 * 1024 * 1024,
    this.maxRetries = 1,
    this.baseBackoff = const Duration(milliseconds: 500),
    this.maxBackoff = const Duration(seconds: 8),
    this.failureThreshold = 3,
    this.circuitCooldown = const Duration(seconds: 30),
  })  : assert(maxConcurrent > 0),
        assert(maxResponseBytes > 0),
        assert(maxRetries >= 0),
        assert(failureThreshold > 0);

  final int maxConcurrent;
  final Duration minInterval;
  final int maxResponseBytes;
  final int maxRetries;
  final Duration baseBackoff;
  final Duration maxBackoff;
  final int failureThreshold;
  final Duration circuitCooldown;
}

class SourceNetworkException implements Exception {
  SourceNetworkException({
    required this.kind,
    required this.sourceKey,
    this.statusCode,
    this.retryAfter,
    required this.message,
  });

  final SourceNetworkErrorKind kind;
  final String sourceKey;
  final int? statusCode;
  final Duration? retryAfter;
  final String message;

  @override
  String toString() => 'SourceNetworkException(${kind.name})';
}

class SourceNetworkHealth {
  int requests = 0;
  int successes = 0;
  int failures = 0;
  int retries = 0;
  int cancellations = 0;
  int rateLimited = 0;
  int authenticationFailures = 0;
  int serverFailures = 0;
  int connectionFailures = 0;
  int parseFailures = 0;
  int consecutiveFailures = 0;
  DateTime? openedUntil;
  final SourceRequestTelemetry requestTelemetry = SourceRequestTelemetry();

  String get state => _stateAt(DateTime.now());

  String _stateAt(DateTime now) {
    final until = openedUntil;
    if (until != null && until.isAfter(now)) return 'open';
    return consecutiveFailures == 0 ? 'healthy' : 'degraded';
  }

  Map<String, Object?> toJson({DateTime? now}) {
    final observedAt = now ?? DateTime.now();
    final until = openedUntil;
    final remaining = until == null
        ? 0
        : until.difference(observedAt).inMilliseconds.clamp(0, 1 << 31);
    return {
      'state': _stateAt(observedAt),
      'requests': requests,
      'successes': successes,
      'failures': failures,
      'retries': retries,
      'cancelled': cancellations,
      'rateLimited': rateLimited,
      'authenticationFailures': authenticationFailures,
      'serverFailures': serverFailures,
      'connectionFailures': connectionFailures,
      'parseFailures': parseFailures,
      'consecutiveFailures': consecutiveFailures,
      'cooldownRemainingMs': remaining,
      'requestTelemetry': requestTelemetry.toJson(),
    };
  }
}

/// A per-source request budget shared by Dart and JavaScript sources.
///
/// The policy is deliberately transport-facing: existing source APIs keep
/// their signatures, while retries and budgets are applied before bytes reach
/// a parser.  A host is used as a fallback key for old callers that do not
/// provide a source key.
class SourceNetworkPolicy {
  SourceNetworkPolicy({
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static final SourceNetworkPolicy instance = SourceNetworkPolicy();
  static const int maxBuckets = 256;

  final DateTime Function() _now;
  /// Set to false to stop collecting request telemetry without changing
  /// request routing, retries, caching or source health counters.
  bool telemetryEnabled = true;
  final Map<String, SourceNetworkConfig> _configs =
      <String, SourceNetworkConfig>{};
  final Map<String, _SourceBucket> _buckets = <String, _SourceBucket>{};

  void configure(String sourceKey,
      [SourceNetworkConfig config = const SourceNetworkConfig()]) {
    final key = _normaliseKey(sourceKey);
    if (key == null) return;
    _configs[key] = config;
    final bucket = _buckets[key];
    if (bucket != null) {
      if (bucket.config.maxConcurrent != config.maxConcurrent) {
        bucket.limiter.resize(config.maxConcurrent);
      }
      if (bucket.config.minInterval != config.minInterval) {
        // Preserve an already promised pacing delay while making a longer
        // newly configured interval effective for the next request.
        final minimumNextAllowed = _now().add(config.minInterval);
        if (bucket.nextAllowed.isBefore(minimumNextAllowed)) {
          bucket.nextAllowed = minimumNextAllowed;
        }
      }
      bucket.config = config;
    }
  }

  SourceNetworkConfig configFor(String sourceKey) {
    final key = _normaliseKey(sourceKey);
    return (key == null ? null : _configs[key]) ?? const SourceNetworkConfig();
  }

  String keyFor(RequestOptions options) {
    final extra = options.extra;
    final explicit =
        extra['sourceKey'] ?? extra['source_key'] ?? extra['picaSourceKey'];
    final key = _normaliseKey(explicit?.toString());
    if (key != null) return key;
    final host = options.uri.host.toLowerCase();
    return host.isEmpty ? 'unknown' : 'host:$host';
  }

  Future<SourceNetworkLease> beforeRequest(
    RequestOptions options, {
    Future<void>? cancelFuture,
  }) async {
    final key = keyFor(options);
    final bucket = _bucket(key);
    final health = bucket.health;
    health.requests++;
    final openedUntil = health.openedUntil;
    if (openedUntil != null && openedUntil.isAfter(_now())) {
      throw SourceNetworkException(
        kind: SourceNetworkErrorKind.circuitOpen,
        sourceKey: key,
        message: 'Source circuit is open',
      );
    }

    _Permit? permit;
    try {
      permit = await bucket.limiter.acquire(options, cancelFuture);
      final wait = bucket.nextAllowed.difference(_now());
      if (wait > Duration.zero) {
        final cancelled = await _waitOrCancel(wait, cancelFuture);
        if (cancelled) {
          throw _cancelled(options, key);
        }
      }
      // A permit can be available immediately when pacing is disabled. Give
      // an already-completed cancellation signal one microtask to win before
      // committing pacing state and returning a lease to the transport.
      if (await _cancelledNow(cancelFuture)) {
        throw _cancelled(options, key);
      }
      bucket.nextAllowed = _now().add(bucket.config.minInterval);
      final openedAfterWait = health.openedUntil;
      if (openedAfterWait != null && openedAfterWait.isAfter(_now())) {
        throw SourceNetworkException(
          kind: SourceNetworkErrorKind.circuitOpen,
          sourceKey: key,
          message: 'Source circuit is open',
        );
      }
      final lease = SourceNetworkLease._(bucket, permit, key);
      // A cancelled transport may never return or expose a subscribed body.
      // Release its budget without waiting for either of those events.
      cancelFuture?.then((_) => reportFailure(lease, _cancelled(options, key)));
      return lease;
    } catch (error) {
      permit?.release();
      _recordPreLeaseFailure(bucket, error);
      rethrow;
    }
  }

  void _recordPreLeaseFailure(_SourceBucket bucket, Object error) {
    if (classify(error) != SourceNetworkErrorKind.cancelled) return;
    bucket.health.failures++;
    bucket.health.cancellations++;
  }

  bool shouldRetry(
    RequestOptions options,
    SourceNetworkErrorKind kind,
    int attempt,
    String sourceKey,
  ) {
    final method = options.method.toUpperCase();
    if (!const {'GET', 'HEAD'}.contains(method)) return false;
    if (attempt >= configFor(sourceKey).maxRetries) return false;
    return const {
      SourceNetworkErrorKind.timeout,
      SourceNetworkErrorKind.connection,
      SourceNetworkErrorKind.rateLimited,
      SourceNetworkErrorKind.server,
    }.contains(kind);
  }

  Duration retryDelay(
    String sourceKey,
    int attempt, {
    Duration? retryAfter,
  }) {
    final config = configFor(sourceKey);
    if (retryAfter != null && retryAfter > Duration.zero) {
      return retryAfter > config.maxBackoff ? config.maxBackoff : retryAfter;
    }
    if (attempt <= 0) return Duration.zero;
    var micros = config.baseBackoff.inMicroseconds;
    for (var i = 1; i < attempt; i++) {
      if (micros >= config.maxBackoff.inMicroseconds) {
        micros = config.maxBackoff.inMicroseconds;
        break;
      }
      micros *= 2;
    }
    micros = micros.clamp(0, config.maxBackoff.inMicroseconds);
    return Duration(microseconds: micros);
  }

  SourceNetworkErrorKind classify(Object error, {int? statusCode}) {
    if (error is SourceNetworkException) return error.kind;
    if (error is DioException) {
      final nested = error.error;
      if (nested is SourceNetworkException) return nested.kind;
      if (error.type == DioExceptionType.cancel) {
        return SourceNetworkErrorKind.cancelled;
      }
      final code = error.response?.statusCode ?? statusCode;
      final byStatus = classifyStatus(code);
      if (byStatus != null) return byStatus;
      if (error.type == DioExceptionType.badCertificate ||
          error.error is HandshakeException) {
        return SourceNetworkErrorKind.tls;
      }
      if (error.error is FormatException || error.error is TypeError) {
        return SourceNetworkErrorKind.parse;
      }
      if (const {
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.sendTimeout,
      }.contains(error.type)) {
        return SourceNetworkErrorKind.timeout;
      }
      if (error.type == DioExceptionType.connectionError ||
          error.error is SocketException ||
          error.error is HttpException) {
        return SourceNetworkErrorKind.connection;
      }
      if (error.type == DioExceptionType.badResponse) {
        return SourceNetworkErrorKind.server;
      }
    }
    if (error is SocketException || error is HttpException) {
      return SourceNetworkErrorKind.connection;
    }
    if (error is TimeoutException) return SourceNetworkErrorKind.timeout;
    if (error is FormatException || error is TypeError) {
      return SourceNetworkErrorKind.parse;
    }
    return SourceNetworkErrorKind.unknown;
  }

  SourceNetworkErrorKind? classifyStatus(int? statusCode) {
    if (statusCode == null || statusCode < 400) return null;
    if (statusCode == 401 || statusCode == 403) {
      return SourceNetworkErrorKind.authentication;
    }
    if (statusCode == 408) return SourceNetworkErrorKind.timeout;
    if (statusCode == 429) return SourceNetworkErrorKind.rateLimited;
    if (statusCode >= 500) return SourceNetworkErrorKind.server;
    return SourceNetworkErrorKind.client;
  }

  /// Shared page/download retry policy:
  /// - explicit CF challenges (`cf-mitigated: challenge` or challenge HTML) get
  ///   one quick retry for edge-node flaps, then hand off to verification.
  /// - bare 403s, 429s, 5xxs and transport timeouts get three backoff retries.
  PageRetryDecision classifyPageRetry({
    int? statusCode,
    Object? error,
    String? body,
    bool challengeHeader = false,
    SourceRetryHint? hint,
    SourceNetworkErrorKind? subKind,
    required int attempt,
  }) {
    if (error != null) {
      if (error is DioException && error.type == DioExceptionType.cancel) {
        return const PageRetryDecision(retry: false);
      }
      final kind = classify(error);
      final transient = const {
        SourceNetworkErrorKind.timeout,
        SourceNetworkErrorKind.connection,
        SourceNetworkErrorKind.rateLimited,
        SourceNetworkErrorKind.server,
      }.contains(kind);
      if (!transient) return const PageRetryDecision(retry: false);
      return _transientPageRetry(attempt, 500);
    }
    final challenge = challengeHeader ||
        hint == SourceRetryHint.hardChallenge ||
        isCloudflareChallengePage(body, statusCode);
    if (challenge) {
      if (attempt >= 1) {
        return const PageRetryDecision(retry: false, hardChallenge: true);
      }
      return const PageRetryDecision(
          retry: true, delay: Duration(milliseconds: 300), hardChallenge: true);
    }
    if (statusCode != null &&
        statusCode != 403 &&
        statusCode != 408 &&
        statusCode != 429 &&
        statusCode < 500) {
      return const PageRetryDecision(retry: false);
    }
    if (statusCode == null && hint != SourceRetryHint.hardChallenge) {
      if (subKind == null) return const PageRetryDecision(retry: false);
    }
    return _transientPageRetry(attempt, 500);
  }

  PageRetryDecision _transientPageRetry(int attempt, int baseMs) {
    if (attempt < 0 || attempt >= 3) {
      return const PageRetryDecision(retry: false);
    }
    return PageRetryDecision(
        retry: true, delay: Duration(milliseconds: baseMs * (attempt + 1)));
  }

  Duration? retryAfter(ResponseBody response) {
    final raw = response.headers['retry-after']?.first;
    if (raw == null) return null;
    final seconds = int.tryParse(raw.trim());
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    DateTime? date;
    try {
      date = HttpDate.parse(raw);
    } catch (_) {
      date = null;
    }
    if (date == null) return null;
    final delay = date.difference(_now());
    return delay.isNegative ? Duration.zero : delay;
  }

  ResponseBody enforceResponseLimit(
    ResponseBody response,
    String sourceKey,
  ) {
    final max = configFor(sourceKey).maxResponseBytes;
    if (response.contentLength > max) {
      throw SourceNetworkException(
        kind: SourceNetworkErrorKind.responseTooLarge,
        sourceKey: sourceKey,
        statusCode: response.statusCode,
        message: 'Response exceeds source limit',
      );
    }
    final original = response.stream;
    response.stream =
        _limitedStream(original, max, sourceKey, response.statusCode);
    return response;
  }

  void reportSuccess(SourceNetworkLease lease, {ResponseBody? response}) {
    if (lease._released) return;
    if (response == null) {
      _recordSuccess(lease._bucket.health);
      lease.release();
      return;
    }
    response.stream = _reportStreamOutcome(response.stream, lease);
  }

  void reportResponse(SourceNetworkLease lease, int? statusCode) {
    final kind = classifyStatus(statusCode);
    if (kind == null) {
      reportSuccess(lease);
      return;
    }
    final error = SourceNetworkException(
      kind: kind,
      sourceKey: lease.sourceKey,
      statusCode: statusCode,
      message: 'HTTP response classified as ${kind.name}',
    );
    reportFailure(lease, error);
  }

  void recordRetry(String sourceKey) {
    _bucket(_normaliseKey(sourceKey) ?? 'unknown').health.retries++;
  }

  /// Records one completed request attempt against the same bounded health
  /// bucket used by the source policy. Never throws and stores only enum
  /// names, counters and duration buckets (never URLs or headers).
  void recordRequest({
    required String sourceKey,
    required SourceRequestCategory category,
    required SourceRequestTransport transport,
    Iterable<SourceRequestTransport>? fallbackChain,
    required SourceRequestOutcome outcome,
    required Duration duration,
    int retries = 0,
    int count = 1,
  }) {
    if (!telemetryEnabled) return;
    try {
      final key = _normaliseKey(sourceKey) ?? 'unknown';
      _bucket(key).health.requestTelemetry.record(
            category: category,
            transport: transport,
            fallbackChain: fallbackChain,
            outcome: outcome,
            duration: duration,
            retries: retries,
            count: count,
          );
    } catch (_) {
      // Instrumentation must never affect the request path.
    }
  }

  /// Convenience entry point for Dio adapters. Category/fallback hints can be
  /// passed via [RequestOptions.extra] (`requestCategory`, `requestFallback`)
  /// but sensitive options are never copied into telemetry.
  void recordRequestFromOptions(
    RequestOptions options, {
    required SourceRequestTransport transport,
    required SourceRequestOutcome outcome,
    required Duration duration,
    int retries = 0,
    int count = 1,
  }) {
    if (!telemetryEnabled) return;
    try {
      final extra = options.extra;
      final explicit = extra['sourceKey'] ??
          extra['source_key'] ??
          extra['picaSourceKey'];
      final categoryValue =
          extra['requestCategory'] ?? extra['request_category'];
      final category = categoryValue == null
          ? inferSourceRequestCategory(options.method, options.uri.path)
          : parseSourceRequestCategory(categoryValue);
      final rawChain =
          extra['requestFallback'] ?? extra['request_fallback'];
      List<SourceRequestTransport>? chain;
      if (rawChain is Iterable) {
        chain = [
          for (final value in rawChain)
            parseSourceRequestTransport(value)
        ];
      } else if (rawChain is String && rawChain.trim().isNotEmpty) {
        chain = [
          for (final value in rawChain.split('>'))
            parseSourceRequestTransport(value)
        ];
      }
      recordRequest(
        sourceKey: explicit?.toString() ?? 'unknown',
        category: category,
        transport: transport,
        fallbackChain: chain,
        outcome: outcome,
        duration: duration,
        retries: retries,
        count: count,
      );
    } catch (_) {
      // Instrumentation must never affect the request path.
    }
  }

  SourceRequestOutcome outcomeForErrorKind(SourceNetworkErrorKind kind) {
    switch (kind) {
      case SourceNetworkErrorKind.cancelled:
        return SourceRequestOutcome.cancelled;
      case SourceNetworkErrorKind.timeout:
        return SourceRequestOutcome.timeout;
      case SourceNetworkErrorKind.connection:
      case SourceNetworkErrorKind.tls:
      case SourceNetworkErrorKind.circuitOpen:
        return SourceRequestOutcome.network;
      case SourceNetworkErrorKind.authentication:
        return SourceRequestOutcome.loginExpired;
      case SourceNetworkErrorKind.rateLimited:
        return SourceRequestOutcome.rateLimited;
      case SourceNetworkErrorKind.parse:
        return SourceRequestOutcome.parse;
      case SourceNetworkErrorKind.server:
      case SourceNetworkErrorKind.client:
        return SourceRequestOutcome.httpError;
      case SourceNetworkErrorKind.responseTooLarge:
      case SourceNetworkErrorKind.unknown:
        return SourceRequestOutcome.other;
    }
  }

  SourceRequestOutcome outcomeForStatus(int? statusCode) {
    if (statusCode == null || statusCode < 400) {
      return SourceRequestOutcome.success;
    }
    if (statusCode == 401 || statusCode == 419) {
      return SourceRequestOutcome.loginExpired;
    }
    if (statusCode == 403) return SourceRequestOutcome.challenge;
    if (statusCode == 408) return SourceRequestOutcome.timeout;
    if (statusCode == 429) return SourceRequestOutcome.rateLimited;
    return SourceRequestOutcome.httpError;
  }

  SourceRequestOutcome outcomeForError(Object error) {
    if (error.runtimeType.toString().contains('CloudflareException')) {
      return SourceRequestOutcome.challenge;
    }
    if (error is DioException && error.type == DioExceptionType.cancel) {
      return SourceRequestOutcome.cancelled;
    }
    return outcomeForErrorKind(classify(error));
  }

  void reportFailure(SourceNetworkLease lease, Object error) {
    if (lease._released) return;
    final kind = classify(error);
    final health = lease._bucket.health;
    health.failures++;
    switch (kind) {
      case SourceNetworkErrorKind.cancelled:
        health.cancellations++;
      case SourceNetworkErrorKind.rateLimited:
        health.rateLimited++;
      case SourceNetworkErrorKind.authentication:
        health.authenticationFailures++;
      case SourceNetworkErrorKind.server:
        health.serverFailures++;
      case SourceNetworkErrorKind.connection:
      case SourceNetworkErrorKind.timeout:
        health.connectionFailures++;
      case SourceNetworkErrorKind.parse:
        health.parseFailures++;
      default:
        break;
    }
    if (const {
      SourceNetworkErrorKind.connection,
      SourceNetworkErrorKind.timeout,
      SourceNetworkErrorKind.rateLimited,
      SourceNetworkErrorKind.server,
    }.contains(kind)) {
      health.consecutiveFailures++;
      if (health.consecutiveFailures >= lease._bucket.config.failureThreshold) {
        health.openedUntil = _now().add(lease._bucket.config.circuitCooldown);
      }
    } else {
      // Client, parse, TLS, cancellation and size failures are not a
      // consecutive transient outage and must not contribute to the circuit.
      health.consecutiveFailures = 0;
    }
    lease.release();
  }

  SourceRequestTelemetry bucketTelemetry(String sourceKey) =>
      _bucket(_normaliseKey(sourceKey) ?? 'unknown').health.requestTelemetry;

  void _recordSuccess(SourceNetworkHealth health) {
    health.successes++;
    health.consecutiveFailures = 0;
  }

  Map<String, Object?> diagnosticSummary() {
    final now = _now();
    return {
      for (final entry in _buckets.entries)
        entry.key: entry.value.health.toJson(now: now),
    };
  }

  /// Clears open circuit cooldowns and consecutive failure counters while
  /// keeping source configuration and diagnostic counters intact.
  ///
  /// Used after the user changes proxy settings, returns to the app, or taps
  /// an explicit retry button so a stale transport outage does not keep
  /// blocking requests for the rest of the cooldown.
  void resetCircuits() {
    for (final bucket in _buckets.values) {
      bucket.health.openedUntil = null;
      bucket.health.consecutiveFailures = 0;
    }
  }

  void reset() {
    _buckets.clear();
    _configs.clear();
  }

  _SourceBucket _bucket(String key) {
    var bucket = _buckets[key];
    if (bucket != null) return bucket;
    if (_buckets.length >= maxBuckets) {
      key = 'overflow';
      bucket = _buckets[key];
      if (bucket != null) return bucket;
    }
    final config = _configs[key] ?? const SourceNetworkConfig();
    bucket = _SourceBucket(config);
    _buckets[key] = bucket;
    return bucket;
  }

  Future<bool> _waitOrCancel(
      Duration duration, Future<void>? cancelFuture) async {
    if (cancelFuture == null) {
      await Future<void>.delayed(duration);
      return false;
    }
    return Future.any<bool>([
      Future<void>.delayed(duration).then((_) => false),
      cancelFuture.then((_) => true),
    ]);
  }

  Future<bool> _cancelledNow(Future<void>? cancelFuture) {
    if (cancelFuture == null) return Future<bool>.value(false);
    // Register cancellation first so an already-completed future wins over
    // the immediate non-cancelled result. A pending cancellation still keeps
    // the fast path to one microtask.
    return Future.any<bool>([
      cancelFuture.then((_) => true),
      Future<bool>.value(false),
    ]);
  }

  DioException _cancelled(RequestOptions options, String sourceKey) =>
      DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        error: SourceNetworkException(
          kind: SourceNetworkErrorKind.cancelled,
          sourceKey: sourceKey,
          message: 'Request cancelled',
        ),
      );

  String? _normaliseKey(String? value) {
    if (value == null) return null;
    final key = value.trim().toLowerCase();
    if (key.isEmpty ||
        key.length > 96 ||
        !RegExp(r'^[a-z0-9._:-]+$').hasMatch(key)) {
      return null;
    }
    return key;
  }

  Stream<Uint8List> _limitedStream(
    Stream<Uint8List> source,
    int max,
    String sourceKey,
    int statusCode,
  ) async* {
    var total = 0;
    await for (final chunk in source) {
      total += chunk.length;
      if (total > max) {
        throw SourceNetworkException(
          kind: SourceNetworkErrorKind.responseTooLarge,
          sourceKey: sourceKey,
          statusCode: statusCode,
          message: 'Response exceeds source limit',
        );
      }
      yield chunk;
    }
  }

  Stream<Uint8List> _reportStreamOutcome(
      Stream<Uint8List> source, SourceNetworkLease lease) async* {
    try {
      await for (final chunk in source) {
        yield chunk;
      }
      if (!lease._released) _recordSuccess(lease._bucket.health);
    } catch (error) {
      reportFailure(lease, error);
      rethrow;
    } finally {
      lease.release();
    }
  }
}

class SourceNetworkLease {
  SourceNetworkLease._(this._bucket, this._permit, this.sourceKey);

  final _SourceBucket _bucket;
  final _Permit _permit;
  final String sourceKey;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _permit.release();
  }
}

class _SourceBucket {
  _SourceBucket(this.config) : limiter = _AsyncLimiter(config.maxConcurrent);

  SourceNetworkConfig config;
  _AsyncLimiter limiter;
  DateTime nextAllowed = DateTime.fromMillisecondsSinceEpoch(0);
  final SourceNetworkHealth health = SourceNetworkHealth();
}

class _Waiter {
  final Completer<_Permit> completer = Completer<_Permit>();
  bool done = false;
}

class _AsyncLimiter {
  _AsyncLimiter(this.limit);

  int limit;
  int active = 0;
  final Queue<_Waiter> queue = Queue<_Waiter>();

  void resize(int newLimit) {
    limit = newLimit;
    _drain();
  }

  Future<_Permit> acquire(RequestOptions options, Future<void>? cancelFuture) {
    if (active < limit) {
      active++;
      return Future.value(_Permit(this));
    }
    final waiter = _Waiter();
    queue.addLast(waiter);
    void cancel() {
      if (waiter.done) return;
      waiter.done = true;
      queue.remove(waiter);
      waiter.completer.completeError(DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
      ));
    }

    cancelFuture?.then((_) => cancel());
    return waiter.completer.future;
  }

  void release() {
    if (active > 0) active--;
    _drain();
  }

  void _drain() {
    while (queue.isNotEmpty) {
      if (active >= limit) return;
      final waiter = queue.removeFirst();
      if (waiter.done) continue;
      waiter.done = true;
      active++;
      waiter.completer.complete(_Permit(this));
    }
  }
}

class _Permit {
  _Permit(this.owner);

  final _AsyncLimiter owner;
  bool released = false;

  void release() {
    if (released) return;
    released = true;
    owner.release();
  }
}

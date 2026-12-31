import 'dart:async';

import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/network/res.dart';

/// Identity for an in-flight source request with session isolation.
class SourceRequestKey {
  const SourceRequestKey({
    required this.sourceKey,
    required this.operation,
    required this.requestId,
    required this.sessionRevision,
  });

  final String sourceKey;
  final String operation;
  final String requestId;
  final int sessionRevision;

  @override
  bool operator ==(Object other) =>
      other is SourceRequestKey &&
      other.sourceKey == sourceKey &&
      other.operation == operation &&
      other.requestId == requestId &&
      other.sessionRevision == sessionRevision;

  @override
  int get hashCode => Object.hash(
      sourceKey, operation, requestId, sessionRevision);
}

/// Bounded budget for challenge/recovery Headless WebViews.
///
/// This is separate from normal browser sessions, media players and download
/// transports: only one recovery WebView runs at a time across the app.
class SourceHeadlessBudget {
  static final SourceHeadlessBudget shared = SourceHeadlessBudget();

  SourceHeadlessBudget({
    this.maxQueued = 2,
    this.waitTimeout = const Duration(seconds: 30),
    DateTime Function()? now,
    int Function()? activeHeadlessCount,
  })  : _now = now ?? (() => DateTime.now()),
        _activeHeadlessCount = activeHeadlessCount ?? _defaultHeadlessCount;

  final int maxQueued;
  final Duration waitTimeout;
  final DateTime Function() _now;
  final int Function() _activeHeadlessCount;

  static int _defaultHeadlessCount() => 0;

  final _queue = <_Waiter>[];
  bool _running = false;
  int _externalHeadless = 0;

  bool get isRunning => _running || _externalHeadless > 0;

  /// Zone key marking "this budget already owns the current async chain".
  ///
  /// A fallback chain legitimately re-enters the budget: the coordinator holds
  /// it while invoking a source's browser fallback, which is itself
  /// budget-guarded. Queueing there would make the holder wait for itself, so
  /// re-entrant calls run immediately. The marker is zone-local, so an
  /// unrelated caller started from outside still queues.
  static const Object holderZoneKey = #sourceHeadlessBudgetHolder;

  /// True when the current async context already runs inside this budget.
  bool get isHeld => identical(Zone.current[holderZoneKey], this);

  /// Serializes an external recovery/challenge Headless WebView with the same
  /// budget used by [SourceRequestCoordinator.loadPageWithRetries].
  ///
  /// Returns null when the queue is full, the wait deadline expires, or the
  /// session revision changed; callers keep their existing non-budget behavior
  /// in that case instead of breaking the source. Normal players, browser
  /// sessions and MissAV download transports do not use this method.
  Future<T?> tryRun<T>(
    int sessionRevision,
    Future<T> Function() action, {
    bool Function()? stillValid,
  }) async {
    try {
      return await run(sessionRevision, action, stillValid: stillValid);
    } on SourceHeadlessBusyException {
      return null;
    }
  }

  /// Registers an externally launched recovery Headless WebView (e.g. an
  /// already-created widget that cannot wrap its own `run()` call) until
  /// [release] is called. Returns false when the budget is occupied.
  bool acquire(int sessionRevision, {bool Function()? stillValid}) {
    if (stillValid?.call() == false) return false;
    if (isRunning || _queue.isNotEmpty) return false;
    _externalHeadless = 1;
    return true;
  }

  void release() {
    if (_externalHeadless > 0) _externalHeadless--;
    _wakeNext();
  }

  /// Runs [action] exclusively, or throws [SourceHeadlessBusyException] when
  /// the queue is full or the wait deadline expires. [sessionRevision] lets
  /// account/source changes invalidate queued waiters.
  Future<T> run<T>(
    int sessionRevision,
    Future<T> Function() action, {
    bool Function()? stillValid,
  }) async {
    if (isHeld) {
      // Re-entrant: the outer holder already owns the single recovery slot.
      return action();
    }
    if (_activeHeadlessCount() > 0) {
      throw const SourceHeadlessBusyException('recovery already active');
    }
    final active = isRunning;
    if (!active) {
      return _execute(
        sessionRevision,
        action,
        () => stillValid?.call() != false && _activeHeadlessCount() == 0,
      );
    }
    if (_queue.length >= maxQueued) {
      throw const SourceHeadlessBusyException('recovery queue full');
    }
    final waiter = _Waiter(sessionRevision, stillValid: stillValid);
    _queue.add(waiter);
    final deadline = _now().add(waitTimeout);
    while (true) {
      if (waiter.cancelled ||
          waiter.stillValid?.call() == false ||
          _now().isAfter(deadline)) {
        waiter.expired = true;
        _queue.remove(waiter);
        _wakeNext();
        throw const SourceHeadlessBusyException('recovery wait expired');
      }
      if (!isRunning && _queue.first == waiter) {
        if (_activeHeadlessCount() > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          continue;
        }
        _queue.remove(waiter);
        return _execute(
          sessionRevision,
          action,
          () => stillValid?.call() != false,
          waiter: waiter,
        );
      }
      await waiter.completer.future
          .timeout(const Duration(milliseconds: 20))
          .catchError((_) {});
    }
  }

  Future<T> _execute<T>(
    int sessionRevision,
    Future<T> Function() action,
    bool Function()? stillValid, {_Waiter? waiter}
  ) async {
    _running = true;
    try {
      if (stillValid?.call() == false) {
        throw const SourceHeadlessBusyException('session changed');
      }
      final result =
          await runZoned(action, zoneValues: {holderZoneKey: this});
      if (stillValid?.call() == false) {
        throw const SourceHeadlessBusyException('session changed');
      }
      return result;
    } finally {
      _running = false;
      _queue.removeWhere((item) =>
          identical(item, waiter) || item.cancelled || item.expired);
      _wakeNext();
    }
  }

  void _wakeNext() {
    if (isRunning) return;
    _queue.removeWhere((waiter) => waiter.cancelled || waiter.expired);
    if (_queue.isEmpty) return;
    final waiter = _queue.first;
    if (!waiter.completer.isCompleted) waiter.completer.complete();
  }

  /// Drops all queued waiters, e.g. on account or source change.
  void invalidate() {
    for (final waiter in _queue) {
      waiter.cancelled = true;
      if (!waiter.completer.isCompleted) waiter.completer.complete();
    }
    _queue.clear();
  }
}

class _Waiter {
  _Waiter(this.revision, {this.stillValid});

  final int revision;
  final bool Function()? stillValid;
  final completer = Completer<void>();
  bool cancelled = false;
  bool expired = false;
}

class SourceHeadlessBusyException implements Exception {
  const SourceHeadlessBusyException(this.message);
  final String message;

  @override
  String toString() => 'SourceHeadlessBusyException: $message';
}

/// Page-level retry and single-flight primitive shared by source loaders.
///
/// Retry decisions remain delegated to [SourceNetworkPolicy.classifyPageRetry],
/// and challenge detection stays with each source's parser.
class SourceRequestCoordinator {
  SourceRequestCoordinator({
    SourceNetworkPolicy? policy,
    SourceHeadlessBudget? headlessBudget,
    this.maxPageRetries = 3,
  })  : policy = policy ?? SourceNetworkPolicy.instance,
        headlessBudget = headlessBudget ?? SourceHeadlessBudget.shared;


  final SourceNetworkPolicy policy;
  final SourceHeadlessBudget headlessBudget;
  final int maxPageRetries;

  final Map<SourceRequestKey, Future<Object?>> _inFlight = {};

  /// Coalesces identical requests within the same source, operation and
  /// session revision. Different sessions never share a pending result.
  Future<T> singleFlight<T>(
    SourceRequestKey key,
    Future<T> Function() load, {
    void Function()? onCancelWaiters,
  }) {
    final existing = _inFlight[key];
    if (existing != null) return existing.then<T>((value) => value as T);
    late final Future<T> future;
    future = Future<T>.sync(load).whenComplete(() {
      if (identical(_inFlight[key], future)) _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  /// Invalidates all pending single-flight requests, cancelling waiters with
  /// [SourceRequestCancelledException] so stale sessions cannot receive data.
  void invalidate({String? sourceKey, int? sessionRevision}) {
    final keys = _inFlight.keys.toList();
    for (final key in keys) {
      if (sourceKey != null && key.sourceKey != sourceKey) continue;
      if (sessionRevision != null && key.sessionRevision == sessionRevision) {
        continue;
      }
      _inFlight.remove(key);
    }
    headlessBudget.invalidate();
    onCancelWaiters?.call();
  }

  void Function()? onCancelWaiters;

  /// Retries challenge-shaped [Res] results using the policy's backoff, then
  /// optionally attempts a Headless fallback under the global budget.
  Future<Res<T>> loadPageWithRetries<T>(
    Future<Res<T>> Function() load, {
    required bool Function(Res<T>) looksLikeAccessChallenge,
    Future<Res<T>> Function()? browserFallback,
    bool Function()? isCancelled,
    Future<void> Function(Duration)? delay,
    String sourceKey = 'unknown',
    String operation = 'page',
    int sessionRevision = 0,
    Duration fallbackTimeout = const Duration(seconds: 30),
    bool earlyFallback = false,
  }) async {
    // Optional fast path for sources whose edge challenge is frequent: start
    // the budgeted headless fallback as soon as the first attempt looks like a
    // challenge, instead of waiting through every backoff retry. The budget
    // still serializes recovery webviews across the app, so this never causes
    // concurrent headless bursts.
    Future<Res<T>?>? earlyFallbackFuture;
    Future<Res<T>?> runFallback() async {
      final fallbackFn = browserFallback;
      if (fallbackFn == null) return null;
      try {
        final fallback = await headlessBudget.run(
          sessionRevision,
          () => fallbackFn().timeout(fallbackTimeout),
          stillValid: () => isCancelled?.call() != true,
        );
        policy.recordRequest(
          sourceKey: sourceKey,
          category: SourceRequestCategory.detail,
          transport: SourceRequestTransport.headless,
          fallbackChain: const [
            SourceRequestTransport.dio,
            SourceRequestTransport.headless,
          ],
          outcome:
              fallback.error ? SourceRequestOutcome.challenge : SourceRequestOutcome.success,
          duration: Duration.zero,
        );
        return fallback;
      } on SourceHeadlessBusyException {
        policy.recordRequest(
          sourceKey: sourceKey,
          category: SourceRequestCategory.detail,
          transport: SourceRequestTransport.headless,
          outcome: SourceRequestOutcome.rateLimited,
          duration: Duration.zero,
        );
        return null;
      }
    }

    var result = await load();
    if (earlyFallback &&
        browserFallback != null &&
        result.error &&
        isCancelled?.call() != true &&
        looksLikeAccessChallenge(result)) {
      earlyFallbackFuture = runFallback();
    }
    for (var attempt = 0; attempt < maxPageRetries + 1; attempt++) {
      if (!result.error || isCancelled?.call() == true) break;
      final decision = policy.classifyPageRetry(
        challengeHeader: result.subData == SourceRetryHint.hardChallenge,
        hint: result.subData is SourceRetryHint
            ? result.subData as SourceRetryHint
            : null,
        subKind: result.subData is SourceNetworkErrorKind
            ? result.subData as SourceNetworkErrorKind
            : null,
        statusCode: result.subData is SourceNetworkErrorKind
            ? (result.subData == SourceNetworkErrorKind.authentication
                ? 403
                : null)
            : result.errorMessage.toString().contains('CloudflareException')
                ? 403
                : null,
        attempt: attempt,
      );
      if (!decision.retry || isCancelled?.call() == true) break;
      final wait = (delay ??
          (duration) => Future<void>.delayed(duration))(decision.delay);
      if (earlyFallbackFuture == null) {
        await wait;
      } else {
        // Let the retry backoff run concurrently with the recovery webview and
        // return as soon as the fallback produces a usable page.
        final winner = await Future.any<Res<T>?>([
          wait.then((_) => null),
          earlyFallbackFuture,
        ]);
        if (winner != null && !winner.error) return winner;
      }
      if (isCancelled?.call() == true) {
        return const Res.error('Cancelled');
      }
      result = await load();
    }
    if (!result.error && isCancelled?.call() != true) {
      // The Dio retry succeeded while the early fallback was still running.
      return result;
    }
    if (earlyFallbackFuture != null) {
      final fallback = await earlyFallbackFuture;
      if (fallback != null && !fallback.error) return fallback;
      return result;
    }
    if (!result.error || isCancelled?.call() == true || browserFallback == null) {
      return result;
    }
    if (!looksLikeAccessChallenge(result)) return result;
    try {
      final fallback = await headlessBudget.run(
        sessionRevision,
        () => browserFallback().timeout(fallbackTimeout),
        stillValid: () => isCancelled?.call() != true,
      );
      if (!fallback.error) {
        policy.recordRequest(
          sourceKey: sourceKey,
          category: SourceRequestCategory.detail,
          transport: SourceRequestTransport.headless,
          fallbackChain: const [
            SourceRequestTransport.dio,
            SourceRequestTransport.headless,
          ],
          outcome: SourceRequestOutcome.success,
          duration: Duration.zero,
        );
        return fallback;
      }
      policy.recordRequest(
        sourceKey: sourceKey,
        category: SourceRequestCategory.detail,
        transport: SourceRequestTransport.headless,
        fallbackChain: const [
          SourceRequestTransport.dio,
          SourceRequestTransport.headless,
        ],
        outcome: SourceRequestOutcome.challenge,
        duration: Duration.zero,
      );
      return result;
    } on SourceHeadlessBusyException {
      policy.recordRequest(
        sourceKey: sourceKey,
        category: SourceRequestCategory.detail,
        transport: SourceRequestTransport.headless,
        outcome: SourceRequestOutcome.rateLimited,
        duration: Duration.zero,
      );
      return result;
    }
  }
}

class SourceRequestCancelledException implements Exception {
  const SourceRequestCancelledException();
}

import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

class MissAvBrowserRequest {
  const MissAvBrowserRequest(
      {required this.url,
      required this.method,
      required this.headers,
      required this.cancelToken,
      required this.timeout,
      this.data,
      this.form = false});
  final String url, method;
  final Map<String, String> headers;
  final Object? data;
  final bool form;
  final CancelToken cancelToken;
  final Duration timeout;
}

class MissAvBrowserResponse {
  const MissAvBrowserResponse(
      {required this.url,
      required this.status,
      required this.body,
      this.challenge = false,
      this.retryAfter,
      this.blocked = false});
  final String url, body;
  final int status;
  final bool challenge;
  final String? retryAfter;
  final bool blocked;
}

class MissAvBrowserConnection {
  const MissAvBrowserConnection(
      {required this.owner,
      required this.source,
      required this.isCurrent,
      required this.fetch,
      this.readMedia,
      this.readRecommendations,
      this.invalidate,
      this.detailVideoId});
  final String? detailVideoId;
  final Object owner;
  final ComicSource source;
  final bool Function() isCurrent;
  final Future<MissAvBrowserResponse> Function(MissAvBrowserRequest) fetch;
  final Future<void> Function()? invalidate;
  final Future<String?> Function(String videoId)? readMedia;
  final Future<Map<String, dynamic>?> Function(String videoId, bool more)?
      readRecommendations;
}

/// Reuse a mounted, received first-party document, never a saved controller.
class MissAvBrowserSessions {
  MissAvBrowserSessions(
      {SourceNetworkPolicy? policy,
      DateTime Function()? now,
      int Function(Uri)? verificationRevision})
      : policy = policy ?? SourceNetworkPolicy.instance,
        _now = now ?? DateTime.now,
        _verificationRevision =
            verificationRevision ?? cloudflareVerificationRevision;
  static final shared = MissAvBrowserSessions();
  final SourceNetworkPolicy policy;
  final DateTime Function() _now;
  final int Function(Uri) _verificationRevision;
  final _connections = <Object, MissAvBrowserConnection>{};
  final _cooldowns = <(ComicSource, int, String), _BrowserCooldown>{};

  (ComicSource, int, String) _key(ComicSource source, String url) =>
      (source, source.requestEpoch.value, Uri.parse(url).origin);

  MissAvBrowserResponse? blockedResponse(ComicSource source, String url) {
    _cooldowns.removeWhere((key, value) =>
        key.$2 != key.$1.requestEpoch.value ||
        !value.until.isAfter(_now()) ||
        value.challenge &&
            value.verificationRevision !=
                _verificationRevision(Uri.parse(key.$3)));
    final cooldown = _cooldowns[_key(source, url)];
    if (cooldown == null) return null;
    return MissAvBrowserResponse(
        url: url,
        status: cooldown.challenge ? 403 : 429,
        body: '',
        challenge: cooldown.challenge,
        blocked: true,
        retryAfter: '${cooldown.until.difference(_now()).inSeconds + 1}');
  }

  void clearChallenge(ComicSource source) => _cooldowns.removeWhere(
      (key, value) => identical(key.$1, source) && value.challenge);

  Future<MissAvBrowserResponse> fetch(
      MissAvBrowserConnection connection, MissAvBrowserRequest request) async {
    final source = connection.source;
    final epoch = source.requestEpoch.value;
    final blocked = blockedResponse(source, request.url);
    if (blocked != null) return blocked;
    final watch = Stopwatch()..start();
    var attempted = false;
    var outcome = SourceRequestOutcome.network;
    final options = RequestOptions(
        path: request.url,
        method: request.method,
        extra: {
          'sourceKey': 'missav-browser:${identityHashCode(source)}:$epoch'
        });
    final lease = await policy.beforeRequest(options,
        cancelFuture: request.cancelToken.whenCancel);
    try {
      if (source.requestEpoch.value != epoch ||
          request.cancelToken.isCancelled ||
          !connection.isCurrent()) {
        throw StateError('Browser session changed');
      }
      final queuedBlock = blockedResponse(source, request.url);
      if (queuedBlock != null) {
        lease.release();
        return queuedBlock;
      }
      attempted = true;
      final result = await connection.fetch(request);
      if (source.requestEpoch.value != epoch ||
          request.cancelToken.isCancelled ||
          !connection.isCurrent()) {
        throw StateError('Browser session changed');
      }
      final challenge = result.challenge ||
          isCloudflareChallengePage(result.body, result.status);
      if (challenge) {
        outcome = SourceRequestOutcome.challenge;
      } else if (result.status == 429) {
        outcome = SourceRequestOutcome.rateLimited;
      } else if (result.status >= 400) {
        outcome = policy.outcomeForStatus(result.status);
      } else {
        outcome = SourceRequestOutcome.success;
      }
      if (challenge || result.status == 429) {
        final delay = policy
            .retryAfter(ResponseBody.fromString('', result.status, headers: {
          if (result.retryAfter != null) 'retry-after': [result.retryAfter!]
        }));
        final until = _now().add(delay ?? const Duration(seconds: 30));
        final key = _key(source, request.url);
        final previous = _cooldowns[key];
        if (previous == null || until.isAfter(previous.until)) {
          _cooldowns[key] = _BrowserCooldown(
              until, challenge, _verificationRevision(Uri.parse(request.url)));
        }
        while (_cooldowns.length > 32) {
          _cooldowns.remove(_cooldowns.keys.first);
        }
      }
      policy.reportResponse(lease, result.status);
      return result;
    } catch (error) {
      outcome = request.cancelToken.isCancelled
          ? SourceRequestOutcome.cancelled
          : SourceRequestOutcome.network;
      policy.reportFailure(lease, error);
      rethrow;
    } finally {
      if (attempted) {
        policy.recordRequest(
          sourceKey: source.key,
          category: inferSourceRequestCategory(
              request.method, Uri.parse(request.url).path),
          transport: SourceRequestTransport.bridge,
          fallbackChain: const [SourceRequestTransport.bridge],
          outcome: outcome,
          duration: watch.elapsed,
        );
      }
    }
  }

  void attach(MissAvBrowserConnection connection) {
    _connections.remove(connection.owner);
    _connections[connection.owner] = connection;
  }

  void detach(Object owner) => _connections.remove(owner);

  Future<void> invalidateSource(ComicSource source) async {
    _cooldowns.removeWhere((key, _) => identical(key.$1, source));
    final removed = _connections.values
        .where((connection) => identical(connection.source, source))
        .toList();
    for (final connection in removed) {
      _connections.remove(connection.owner);
    }
    for (final connection in removed) {
      await connection.invalidate?.call();
    }
  }

  MissAvBrowserConnection? forDetailVideo(ComicSource source, String videoId) {
    for (final connection in _connections.values.toList().reversed) {
      if (!connection.isCurrent()) {
        _connections.remove(connection.owner);
      } else if (identical(connection.source, source) &&
          connection.detailVideoId == videoId &&
          connection.readRecommendations != null) {
        return connection;
      }
    }
    return null;
  }

  MissAvBrowserConnection? forSource(ComicSource source) {
    for (final connection in _connections.values.toList().reversed) {
      if (!connection.isCurrent()) {
        _connections.remove(connection.owner);
      } else if (identical(connection.source, source)) {
        return connection;
      }
    }
    return null;
  }
}

class _BrowserCooldown {
  const _BrowserCooldown(this.until, this.challenge, this.verificationRevision);
  final DateTime until;
  final bool challenge;
  final int verificationRevision;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/video/stream_range_cache.dart';

import 'rule34video_network.dart';

/// A single stream, not a general-purpose proxy. Credentials stay in memory.
class R34StreamRelay {
  R34StreamRelay._(
      this._target,
      this._client,
      this._server,
      this._path,
      this._timeout,
      this._maxConnections,
      this._referer,
      this._cookieJar,
      this._userAgent,
      this._cache) {
    _server.listen((request) => unawaited(_serve(request)));
  }

  final Uri _target;
  final HttpClient _client;
  final HttpServer _server;
  final String _path;
  final Duration _timeout;
  final int _maxConnections;
  final String _referer;
  final CookieJarSql? _cookieJar;
  final String _userAgent;
  final StreamRangeCache? _cache;
  final _requests = <HttpClientRequest>{};
  final _serving = <Future<void>>{};
  int _connections = 0;
  bool _closed = false;
  Future<void>? _closing;

  Uri get uri => Uri.http('127.0.0.1:${_server.port}', _path);

  static Future<R34StreamRelay> start(Uri target,
      {HttpClient? client,
      String referer = '${Rule34VideoNetwork.baseUrl}/',
      CookieJarSql? cookieJar,
      String? userAgent,
      Duration timeout = const Duration(seconds: 20),
      int maxConnections = 4,
      int maxCacheBytes = 512 * 1024 * 1024,
      Directory? cacheParentDirectory}) async {
    if (!{'http', 'https'}.contains(target.scheme) ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        target.hasFragment ||
        timeout <= Duration.zero ||
        maxConnections < 1 ||
        maxCacheBytes < 0) {
      throw ArgumentError('Invalid video stream');
    }
    if (client == null) {
      final proxy = await getProxyConfig();
      client =
          ProxyHttpOverrides(proxy?.proxyRule, proxy).createHttpClient(null);
    }
    client.autoUncompress = false;
    client.connectionTimeout = timeout;
    client.idleTimeout = timeout;
    final jar = cookieJar ?? SingleInstanceCookieJar.instance;
    final agent = userAgent ??
        await savedCloudflareUserAgent(Uri.parse(referer)) ??
        webUA;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.idleTimeout = timeout;
      final random = Random.secure();
      final token = base64Url
          .encode(List.generate(24, (_) => random.nextInt(256)))
          .replaceAll('=', '');
      StreamRangeCache? cache;
      if (maxCacheBytes > 0) {
        try {
          final directory = await (cacheParentDirectory ?? Directory.systemTemp)
              .createTemp('video-relay-');
          cache = StreamRangeCache(directory, maxCacheBytes);
        } on FileSystemException {
          // A full/unavailable temporary directory must not stop streaming.
        }
      }
      return R34StreamRelay._(target, client, server, '/$token/video.mp4',
          timeout, maxConnections, referer, jar, agent, cache);
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  Future<void> _serve(HttpRequest incoming) async {
    final outgoing = incoming.response;
    HttpClientRequest? active;
    var counted = false;
    var finished = false;
    StreamRangeWriter? writer;
    final serving = Completer<void>();
    _serving.add(serving.future);
    try {
      if (_closed ||
          incoming.uri.path != _path ||
          incoming.uri.hasQuery ||
          incoming.headers.value(HttpHeaders.hostHeader) != uri.authority) {
        outgoing.statusCode = HttpStatus.notFound;
        return;
      }
      if (!{'GET', 'HEAD'}.contains(incoming.method)) {
        outgoing.statusCode = HttpStatus.methodNotAllowed;
        outgoing.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        return;
      }
      final range = incoming.headers.value(HttpHeaders.rangeHeader);
      if (range != null &&
          !RegExp(r'^bytes=(?:[0-9]+-[0-9]*|-[0-9]+)$').hasMatch(range)) {
        outgoing.statusCode = HttpStatus.badRequest;
        return;
      }
      if (_connections >= _maxConnections) {
        outgoing.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      counted = true;
      _connections++;
      // A disconnected player must stop the upstream transfer too.
      void disconnected() {
        active?.abort();
      }

      unawaited(outgoing.done.then<void>((_) => disconnected(),
          onError: (Object _, StackTrace __) => disconnected()));
      final ifRange = incoming.headers.value(HttpHeaders.ifRangeHeader);
      final cached =
          incoming.method == 'GET' ? _cache?.lookup(range, ifRange) : null;
      if (cached != null) {
        cached.setHeaders(outgoing);
        outgoing.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        outgoing.bufferOutput = false;
        await for (final chunk in cached.bytes.timeout(_timeout)) {
          outgoing.add(chunk);
          await outgoing.flush().timeout(_timeout);
        }
        return;
      }
      var prefix =
          incoming.method == 'GET' ? _cache?.prefix(range, ifRange) : null;
      var target = _target;
      for (var redirects = 0; redirects <= 4; redirects++) {
        if (_closed) return;
        final request =
            await _client.openUrl(incoming.method, target).then((request) {
          if (finished || _closed) request.abort();
          return request;
        }).timeout(_timeout);
        active = request;
        if (_closed) {
          request.abort();
          return;
        }
        _requests.add(request);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
        request.headers.set(HttpHeaders.refererHeader, _referer);
        // Re-select cookies for every hop; never forward the entry host's
        // session to a CDN that does not match its cookie domain and path.
        final cookies = _cookieJar?.loadForRequest(target) ?? <Cookie>[];
        final acceptResponseCookies = _cookieJar?.responseCookieGuard(target);
        request.cookies.addAll(cookies);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final upstreamRange = prefix?.missingRange ?? range;
        final upstreamIfRange = prefix?.validator ?? ifRange;
        if (upstreamRange != null) {
          request.headers.set(HttpHeaders.rangeHeader, upstreamRange);
        }
        if (upstreamIfRange != null && upstreamIfRange.length <= 1024) {
          request.headers.set(HttpHeaders.ifRangeHeader, upstreamIfRange);
        }
        final response = await request.close().timeout(_timeout);
        if (!_closed && (acceptResponseCookies?.call() ?? false)) {
          _cookieJar?.saveFromResponse(target, response.cookies);
        }
        if ({301, 302, 303, 307, 308}.contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.listen((_) {}).cancel();
          _requests.remove(request);
          final next = location == null ? null : target.resolve(location);
          // CDN hops use only the returned URL and freshly built public headers.
          final reason = redirects == 4
              ? 'limit'
              : next == null
                  ? 'missingLocation'
                  : !{'http', 'https'}.contains(next.scheme) ||
                          next.host.isEmpty
                      ? 'invalidLocation'
                      : next.userInfo.isNotEmpty
                          ? 'credentials'
                          : next.hasFragment
                              ? 'fragment'
                              : next.scheme != 'https' &&
                                      (target.scheme == 'https' ||
                                          next.origin != target.origin)
                                  ? 'crossOrigin'
                                  : null;
          if (reason != null) {
            Log.warning('Video', 'Stream redirect rejected: $reason');
            outgoing.statusCode = HttpStatus.badGateway;
            return;
          }
          target = next!;
          continue;
        }
        if (prefix != null && !prefix.acceptsTail(response)) {
          // No cached byte or header has been sent yet. A changed entity,
          // ignored range or bad metadata must retry the player's original
          // request, never splice unrelated representations.
          await response.listen((_) {}).cancel();
          _requests.remove(request);
          prefix = null;
          redirects--;
          continue;
        }
        outgoing.statusCode = response.statusCode;
        for (final name in [
          HttpHeaders.contentTypeHeader,
          HttpHeaders.contentLengthHeader,
          HttpHeaders.contentRangeHeader,
          HttpHeaders.acceptRangesHeader,
          HttpHeaders.etagHeader,
          HttpHeaders.lastModifiedHeader,
          HttpHeaders.contentEncodingHeader,
        ]) {
          final values = response.headers[name];
          if (values != null) outgoing.headers.set(name, values);
        }
        prefix?.setHeaders(outgoing);
        outgoing.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        outgoing.bufferOutput = false;
        if (incoming.method == 'GET') writer = await _cache?.begin(response);
        await outgoing.flush().timeout(_timeout);
        if (prefix != null) {
          await for (final chunk in prefix.bytes.timeout(_timeout)) {
            outgoing.add(chunk);
            await outgoing.flush().timeout(_timeout);
          }
        }
        await for (final chunk in response.timeout(_timeout)) {
          await writer?.add(chunk);
          outgoing.add(chunk);
          await outgoing.flush().timeout(_timeout);
        }
        return;
      }
    } catch (error) {
      active?.abort();
      if (!_closed) {
        Log.warning('Video', 'Stream relay failed: ${error.runtimeType}');
        try {
          outgoing.statusCode = HttpStatus.badGateway;
        } catch (_) {
          // Headers may already have been sent; close the truncated response.
        }
      }
    } finally {
      finished = true;
      if (active != null) _requests.remove(active);
      if (counted) _connections--;
      try {
        try {
          await writer?.finish().timeout(_timeout);
        } catch (_) {
          Log.warning('Video', 'Could not close temporary stream cache writer');
        }
        try {
          await outgoing.close().timeout(_timeout);
        } catch (_) {
          active?.abort();
        }
      } finally {
        _serving.remove(serving.future);
        serving.complete();
      }
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    for (final request in _requests) {
      request.abort();
    }
    _requests.clear();
    _client.close(force: true);
    await _server.close(force: true);
    try {
      await Future.wait(_serving.toList()).timeout(_timeout * 2);
    } on TimeoutException {
      Log.warning('Video', 'Timed out closing stream transfers');
    }
    try {
      await _cache?.close();
    } on FileSystemException {
      Log.warning('Video', 'Could not clear temporary stream cache');
    }
  }
}

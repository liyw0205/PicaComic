import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/cloudflare.dart';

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
      this._userAgent) {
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
  final _requests = <HttpClientRequest>{};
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
      int maxConnections = 4}) async {
    if (!{'http', 'https'}.contains(target.scheme) ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        target.hasFragment ||
        timeout <= Duration.zero ||
        maxConnections < 1) {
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
      return R34StreamRelay._(target, client, server, '/$token/video.mp4',
          timeout, maxConnections, referer, jar, agent);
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
      unawaited(outgoing.done.then<void>((_) => active?.abort(),
          onError: (Object _, StackTrace __) => active?.abort()));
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
        if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
        final ifRange = incoming.headers.value(HttpHeaders.ifRangeHeader);
        if (ifRange != null && ifRange.length <= 1024) {
          request.headers.set(HttpHeaders.ifRangeHeader, ifRange);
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
        outgoing.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        outgoing.bufferOutput = false;
        await outgoing.flush().timeout(_timeout);
        await for (final chunk in response.timeout(_timeout)) {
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
        await outgoing.close().timeout(_timeout);
      } catch (_) {
        active?.abort();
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
  }
}

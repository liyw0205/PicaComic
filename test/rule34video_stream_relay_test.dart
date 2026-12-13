import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';

HttpClient _client() => ProxyHttpOverrides(null).createHttpClient(null);

// Exercise redirect policy with loopback HTTP fixtures, not production TLS.
class _HttpsFixtureClient implements HttpClient {
  _HttpsFixtureClient(this.hosts);

  final Map<String, int> hosts;
  final delegate = _client();
  final requested = <Uri>[];

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    requested.add(url);
    final port = hosts[url.host];
    if (url.scheme == 'http' &&
        url.host == '127.0.0.1' &&
        hosts.values.contains(url.port)) {
      return delegate.openUrl(method, url);
    }
    if (url.scheme != 'https' || port == null) {
      throw StateError('Unexpected fixture destination');
    }
    return delegate.openUrl(
        method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
  }

  @override
  set autoUncompress(bool value) => delegate.autoUncompress = value;
  @override
  set connectionTimeout(Duration? value) => delegate.connectionTimeout = value;
  @override
  set idleTimeout(Duration value) => delegate.idleTimeout = value;
  @override
  void close({bool force = false}) => delegate.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer origin;
  late HttpClient player;
  late R34StreamRelay relay;
  late Future<void> Function(HttpRequest) serve;
  late List<HttpRequest> received;

  setUp(() async {
    received = [];
    origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serve = (request) async {
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    origin.listen((request) {
      received.add(request);
      unawaited(serve(request));
    });
    player = _client();
    relay = await R34StreamRelay.start(
        Uri.parse('http://127.0.0.1:${origin.port}/video?token=secret'),
        client: _client(),
        timeout: const Duration(seconds: 2));
  });

  tearDown(() async {
    await relay.close();
    player.close(force: true);
    await origin.close(force: true);
  });

  Future<(int, List<int>, HttpHeaders)> request(
      {Uri? uri,
      String method = 'GET',
      Map<String, String> headers = const {}}) async {
    final req = await player.openUrl(method, uri ?? relay.uri);
    headers.forEach(req.headers.set);
    final res = await req.close();
    return (
      res.statusCode,
      await res.fold<List<int>>([], (all, chunk) => all..addAll(chunk)),
      res.headers
    );
  }

  test('streams bytes and only forwards the media headers', () async {
    serve = (req) async {
      expect(req.uri.query, 'token=secret');
      expect(req.headers.value('Authorization'), isNull);
      expect(req.headers.value('Cookie'), isNull);
      expect(req.headers.value('User-Agent'), isNotNull);
      expect(req.headers.value('Referer'), 'https://rule34video.com/');
      req.response.headers.set('Set-Cookie', 'private=value');
      req.response.headers.contentType = ContentType('video', 'mp4');
      req.response.contentLength = 4;
      req.response.add([1, 2, 3, 4]);
      await req.response.close();
    };
    final (status, bytes, headers) = await request(
        headers: {'Authorization': 'secret', 'Cookie': 'session=secret'});
    expect(status, 200);
    expect(bytes, [1, 2, 3, 4]);
    expect(headers.value('Set-Cookie'), isNull);
    expect(headers.value('Cache-Control'), 'no-store');
    expect(headers.contentLength, 4);
    expect(relay.uri.toString(), isNot(contains('secret')));
  });

  test('GET Range and HEAD preserve length and range metadata', () async {
    serve = (req) async {
      if (req.method == 'HEAD') {
        req.response.contentLength = 4;
      } else {
        expect(req.headers.value('Range'), 'bytes=1-2');
        expect(req.headers.value('If-Range'), 'etag-fixture');
        req.response.statusCode = 206;
        req.response.headers.set('Content-Range', 'bytes 1-2/4');
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.contentLength = 2;
        req.response.add([2, 3]);
      }
      await req.response.close();
    };
    final (status, bytes, headers) = await request(
        headers: {'Range': 'bytes=1-2', 'If-Range': 'etag-fixture'});
    expect(status, 206);
    expect(bytes, [2, 3]);
    expect(headers.value('Content-Range'), 'bytes 1-2/4');
    final (headStatus, headBytes, headHeaders) = await request(method: 'HEAD');
    expect(headStatus, 200);
    expect(headBytes, isEmpty);
    expect(headHeaders.contentLength, 4);
  });

  test('media requests reuse session cookies and the verified browser UA',
      () async {
    final jar = CookieJarSql(':memory:');
    final target = Uri.parse('https://entry.test/video');
    jar.saveFromResponse(target, [
      Cookie('session', 'fixture')..path = '/',
      Cookie('otherPath', 'private')..path = '/account',
    ]);
    await relay.close();
    relay = await R34StreamRelay.start(target,
        client: _HttpsFixtureClient({'entry.test': origin.port}),
        cookieJar: jar,
        userAgent: 'Verified browser',
        referer: 'https://entry.test/watch');
    serve = (req) async {
      expect(req.cookies.map((c) => c.name), ['session']);
      expect(req.cookies.single.value, 'fixture');
      expect(req.headers.value('Authorization'), isNull);
      expect(req.headers.value('User-Agent'), 'Verified browser');
      expect(req.headers.value('Referer'), 'https://entry.test/watch');
      req.response.statusCode = 206;
      req.response.headers.set('Content-Range', 'bytes 0-1/4');
      req.response.add([1, 2]);
      await req.response.close();
    };
    try {
      final result = await request(headers: {
        'Range': 'bytes=0-1',
        'Cookie': 'injected=secret',
        'Authorization': 'secret'
      });
      expect(result.$1, 206);
      expect(result.$2, [1, 2]);
    } finally {
      await relay.close();
      jar.dispose();
    }
  });

  test('redirects reselect scoped cookies and retain new CDN cookies',
      () async {
    final jar = CookieJarSql(':memory:');
    jar.saveFromResponse(Uri.parse('https://entry.test/'), [
      Cookie('entrySession', 'private')..path = '/',
    ]);
    jar.saveFromResponse(Uri.parse('https://cdn.test/'), [
      Cookie('cdnSession', 'fixture')..path = '/',
    ]);
    await relay.close();
    relay = await R34StreamRelay.start(Uri.parse('https://entry.test/video'),
        cookieJar: jar,
        userAgent: 'Fixture browser',
        client: _HttpsFixtureClient(
            {'entry.test': origin.port, 'cdn.test': origin.port}));
    serve = (req) async {
      if (req.uri.path == '/video') {
        expect(req.cookies.map((c) => c.name), ['entrySession']);
        req.response.statusCode = 302;
        req.response.headers.set('Location', 'https://cdn.test/redirect');
      } else if (req.uri.path == '/redirect') {
        expect(req.cookies.map((c) => c.name), ['cdnSession']);
        req.response.statusCode = 302;
        req.response.cookies.add(Cookie('media', 'fresh')..path = '/media');
        req.response.headers.set('Location', '/media/final');
      } else {
        expect(req.cookies.map((c) => c.name),
            unorderedEquals(['cdnSession', 'media']));
        expect(req.headers.value('Range'), 'bytes=0-1');
        req.response.statusCode = 206;
        req.response.add([1, 2]);
      }
      await req.response.close();
    };
    try {
      final result = await request(headers: {'Range': 'bytes=0-1'});
      expect(result.$1, 206);
      expect(result.$2, [1, 2]);
      expect(received.length, 3);
      expect(
          jar
              .loadForRequest(Uri.parse('https://entry.test/'))
              .map((c) => c.name),
          ['entrySession']);
    } finally {
      await relay.close();
      jar.dispose();
    }
  });

  test('unknown token, query, host, method and multi-range are rejected',
      () async {
    expect((await request(uri: relay.uri.replace(path: '/other'))).$1, 404);
    expect(
        (await request(uri: relay.uri.replace(query: 'url=https://other.test')))
            .$1,
        404);
    expect((await request(headers: {'Host': 'other.test'})).$1, 404);
    expect((await request(method: 'POST')).$1, 405);
    expect((await request(headers: {'Range': 'bytes=0-1,3-4'})).$1, 400);
    expect(received, isEmpty);
  });

  test('same-origin redirects work, insecure cross-origin redirects do not',
      () async {
    serve = (req) async {
      if (req.uri.path == '/video') {
        req.response.statusCode = 302;
        req.response.headers.set('Location', '/next');
      } else {
        req.response.add([9]);
      }
      await req.response.close();
    };
    expect((await request()).$2, [9]);
    serve = (req) async {
      req.response.statusCode = 302;
      req.response.headers
          .set('Location', 'http://localhost:${origin.port}/next');
      await req.response.close();
    };
    received.clear();
    expect((await request()).$1, 502);
    expect(received.length, 1);
    expect(
        LogManager.logs.last.content, 'Stream redirect rejected: crossOrigin');
  });

  test('HTTPS CDN redirects preserve Range without copying credentials',
      () async {
    final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client =
        _HttpsFixtureClient({'entry.test': origin.port, 'cdn.test': cdn.port});
    final cdnRequests = <HttpRequest>[];
    cdn.listen((req) async {
      cdnRequests.add(req);
      if (req.method == 'HEAD') {
        req.response.contentLength = 4;
      } else {
        req.response.statusCode = 206;
        req.response.headers.set('Content-Range', 'bytes 1-2/4');
        req.response.contentLength = 2;
        req.response.add([2, 3]);
      }
      await req.response.close();
    });
    try {
      await relay.close();
      relay = await R34StreamRelay.start(
          Uri.parse('https://entry.test/video?token=secret'),
          client: client);
      serve = (req) async {
        req.response.statusCode = 302;
        req.response.headers.set('Set-Cookie', 'private=secret');
        req.response.headers.set('Location', 'https://cdn.test/media?cdn=1');
        await req.response.close();
      };
      final (status, bytes, headers) = await request(headers: {
        'Range': 'bytes=1-2',
        'If-Range': 'etag-fixture',
        'Cookie': 'session=secret',
        'Authorization': 'Bearer secret'
      });
      expect(status, 206);
      expect(bytes, [2, 3]);
      expect(headers.value('Content-Range'), 'bytes 1-2/4');
      expect(
          client.requested.map((uri) => uri.host), ['entry.test', 'cdn.test']);
      expect(cdnRequests, hasLength(1));
      final incoming = cdnRequests.single;
      expect(incoming.uri.query, 'cdn=1');
      expect(incoming.headers.value('Cookie'), isNull);
      expect(incoming.headers.value('Authorization'), isNull);
      expect(incoming.headers.value('Range'), 'bytes=1-2');
      expect(incoming.headers.value('If-Range'), 'etag-fixture');
      expect(incoming.headers.value('Referer'), 'https://rule34video.com/');
      expect(headers.value('Set-Cookie'), isNull);
      final (headStatus, headBytes, headHeaders) =
          await request(method: 'HEAD');
      expect(headStatus, 200);
      expect(headBytes, isEmpty);
      expect(headHeaders.contentLength, 4);
      expect(cdnRequests.last.method, 'HEAD');
    } finally {
      await relay.close();
      await cdn.close(force: true);
    }
  });

  test(
      'HTTPS redirects reject downgrades and invalid targets before requesting',
      () async {
    final client = _HttpsFixtureClient({'entry.test': origin.port});
    await relay.close();
    relay = await R34StreamRelay.start(
        Uri.parse('https://entry.test/video?token=secret'),
        client: client);
    for (final location in [
      'http://cdn.test/video',
      'http://entry.test/video',
      'https://user:secret@cdn.test/video',
      'https://cdn.test/video#fragment',
      'file:///video.mp4',
      'javascript:alert(1)',
      'https:///video.mp4'
    ]) {
      serve = (req) async {
        req.response.statusCode = 302;
        req.response.headers.set('Location', location);
        await req.response.close();
      };
      client.requested.clear();
      expect((await request()).$1, 502, reason: location);
      expect(client.requested, hasLength(1), reason: location);
    }
  });

  test('HTTPS CDN hop cannot downgrade to the initial HTTP origin', () async {
    final client = _HttpsFixtureClient({'cdn.test': origin.port});
    await relay.close();
    relay = await R34StreamRelay.start(
        Uri.parse('http://127.0.0.1:${origin.port}/video'),
        client: client);
    serve = (req) async {
      if (req.uri.path == '/final') {
        req.response.add([9]);
      } else {
        req.response.statusCode = 302;
        req.response.headers.set(
            'Location',
            req.uri.path == '/video'
                ? 'https://cdn.test/cdn'
                : 'http://127.0.0.1:${origin.port}/final');
      }
      await req.response.close();
    };
    expect((await request()).$1, 502);
    expect(client.requested, hasLength(2));
  });

  test('redirect loops are bounded and invalid targets are rejected', () async {
    serve = (req) async {
      req.response.statusCode = 302;
      req.response.headers.set('Location', '/loop');
      await req.response.close();
    };
    expect((await request()).$1, 502);
    expect(received.length, 5);
    expect(LogManager.logs.last.content, 'Stream redirect rejected: limit');
    for (final target in [
      'file:///video.mp4',
      'https://u:p@media.test/v',
      'https://media.test/v#fragment'
    ]) {
      await expectLater(
          R34StreamRelay.start(Uri.parse(target)), throwsArgumentError);
    }
  });

  test('close aborts an in-flight request and is idempotent', () async {
    final arrived = Completer<void>();
    serve = (req) async => arrived.complete();
    final pending = request();
    final checked = expectLater(pending, throwsA(isA<HttpException>()));
    await arrived.future;
    await relay.close();
    await relay.close();
    await checked;
  });

  test('response is streamed before the upstream body is complete', () async {
    final finish = Completer<void>();
    serve = (req) async {
      req.response.bufferOutput = false;
      req.response.add([7]);
      await req.response.flush();
      await finish.future;
      req.response.add([8]);
      await req.response.close();
    };
    final req = await player.getUrl(relay.uri);
    final res = await req.close();
    final chunks = StreamIterator(res);
    expect(await chunks.moveNext(), isTrue);
    expect(chunks.current, [7]);
    finish.complete();
    expect(await chunks.moveNext(), isTrue);
    expect(chunks.current, [8]);
    expect(await chunks.moveNext(), isFalse);
  });

  test('concurrency is bounded while another request waits for headers',
      () async {
    await relay.close();
    relay = await R34StreamRelay.start(
        Uri.parse('http://127.0.0.1:${origin.port}/video'),
        client: _client(),
        maxConnections: 1);
    final arrived = Completer<void>();
    serve = (req) async => arrived.complete();
    final first = request();
    final checked = expectLater(first, throwsA(isA<HttpException>()));
    await arrived.future;
    expect((await request()).$1, 503);
    await relay.close();
    await checked;
  });

  test('idle upstream requests time out without keeping a connection slot',
      () async {
    await relay.close();
    relay = await R34StreamRelay.start(
        Uri.parse('http://127.0.0.1:${origin.port}/video'),
        client: _client(),
        timeout: const Duration(milliseconds: 60),
        maxConnections: 1);
    serve = (req) async {};
    expect((await request()).$1, 502);
    serve = (req) async {
      req.response.add([9]);
      await req.response.close();
    };
    expect((await request()).$2, [9]);
  });

  test('the stream client uses the configured application HTTP proxy',
      () async {
    await relay.close();
    final proxy =
        AppProxyConfig(scheme: 'http', host: '127.0.0.1', port: origin.port);
    relay = await R34StreamRelay.start(
        Uri.parse('http://media.test/video?token=secret'),
        client:
            ProxyHttpOverrides(proxy.proxyRule, proxy).createHttpClient(null));
    serve = (req) async {
      expect(req.uri.toString(), 'http://media.test/video?token=secret');
      req.response.add([6]);
      await req.response.close();
    };
    expect((await request()).$2, [6]);
    expect(received.length, 1);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/script_http.dart';
import 'package:pica_comic/foundation/page_translation/script_runtime.dart';
import 'package:pica_comic/foundation/page_translation/translation_error.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';

class _DirectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server, other;
  late TranslationScriptHttp http;
  late Uri base;
  final requests = <HttpRequest>[];
  final bodies = <String>[];
  final handlers = <Future<void>>[];
  final releases = <Completer<void>>[];
  final transports = <TranslationScriptHttp>[];
  var foreignRequests = 0;
  var receivedBytes = 0;

  Future<void> handle(HttpRequest request) async {
    requests.add(request);
    bodies.add(await utf8.decoder.bind(request).join());
    try {
      switch (request.uri.path) {
        case '/hold':
          final gate = Completer<void>();
          releases.add(gate);
          await gate.future;
          request.response.write('late');
        case '/stream':
          // Own the held socket: HttpResponse.close can stall after a cancelled
          // peer and a flushed partial response gets another buffered write.
          request.response.headers.chunkedTransferEncoding = true;
          final socket = await request.response.detachSocket();
          try {
            socket.write('7\r\npartial\r\n');
            await socket.flush();
            final gate = Completer<void>();
            releases.add(gate);
            await gate.future;
            socket.write('4\r\nlate\r\n0\r\n\r\n');
          } finally {
            socket.destroy();
          }
          return;
        case '/redirect':
          request.response.statusCode = 302;
          request.response.headers.set('location', '$base/target');
        case '/foreign-redirect':
          request.response.statusCode = 307;
          request.response.headers
              .set('location', 'http://127.0.0.1:${other.port}/foreign');
        case '/large-announced':
          request.response.contentLength =
              TranslationScriptHttp.maxBodyBytes + 1;
        case '/large-chunked':
          request.response
              .add(List.filled(TranslationScriptHttp.maxBodyBytes + 1, 120));
        case '/invalid-utf8':
          request.response.add([0xff, 0xfe]);
        case '/error':
          request.response.statusCode = 429;
          request.response.headers.set('retry-after', '3');
          request.response.write('quota');
        default:
          request.response.headers.contentType = ContentType.json;
          request.response.headers.add('set-cookie', 'fixture-secret=cookie');
          request.response.write('{"translated":"OK"}');
      }
      await request.response.close();
    } on HttpException {
      // Rejected or cancelled streams intentionally close before server writes.
    } on SocketException {
      // The client owns cancellation of each connection.
    }
  }

  TranslationScriptHttp transport(
      {FutureOr<void> Function()? beforeSend, Duration? receiveTimeout}) {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 3),
      receiveTimeout: receiveTimeout ?? const Duration(seconds: 3),
    ))
      ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => HttpOverrides.runWithHttpOverrides(
              () => HttpClient()..findProxy = (_) => 'DIRECT', _DirectHttp()));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      options.onReceiveProgress = (count, _) => receivedBytes = count;
      handler.next(options);
    }));
    final result =
        TranslationScriptHttp(base, client: dio, beforeSend: beforeSend);
    transports.add(result);
    return result;
  }

  String message(String path,
          {String method = 'GET',
          Map<String, Object?> headers = const {},
          Object? data}) =>
      jsonEncode({
        'method': 'http',
        'httpMethod': method,
        'url': base.resolve(path).toString(),
        'headers': headers,
        'data': data,
      });

  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 500 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(condition(), isTrue);
  }

  Future<String> run(String path,
      {TranslationScope? scope,
      Duration timeout = const Duration(seconds: 3),
      String? source}) async {
    try {
      return await TranslationScriptRuntime.run(
          source ??
              '''
        async function translate({url}) {
          const response = await Network.sendRequest('POST', url,
            {'Authorization':'Bearer fixture-explicit-key', 'Content-Type':'text/plain'}, 'fixture-input');
          return {texts:[response.body], status:response.status};
        }
      ''',
          {'url': base.resolve(path).toString()},
          request: http.request,
          cancelRequests: http.cancel,
          scope: scope,
          timeout: timeout);
    } finally {
      await http.close();
    }
  }

  setUp(() async {
    requests.clear();
    bodies.clear();
    handlers.clear();
    releases.clear();
    transports.clear();
    foreignRequests = 0;
    receivedBytes = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}/');
    server.listen((request) => handlers.add(handle(request)));
    other.listen((request) {
      foreignRequests++;
      request.response.close();
    });
    http = transport();
  });
  tearDown(() async {
    for (final gate in releases) {
      if (!gate.isCompleted) gate.complete();
    }
    for (final transport in transports) {
      await transport.close();
    }
    await server.close(force: true);
    await other.close(force: true);
    await Future.wait(handlers);
  });

  test('real script HTTP sends only explicit headers and no stored cookies',
      () async {
    final result = await run('/ok');
    expect(jsonDecode(result), {
      'texts': ['{"translated":"OK"}'],
      'status': 200
    });
    expect(requests.single.headers.value('authorization'),
        'Bearer fixture-explicit-key');
    expect(requests.single.headers.value('cookie'), isNull);
    expect(bodies.single, 'fixture-input');
    http = transport();
    await http.request(message('/ok'));
    expect(requests.last.headers.value('authorization'), isNull);
    expect(requests.last.headers.value('cookie'), isNull);
  });

  test('non-success HTTP is returned without automatic retry', () async {
    final body = jsonDecode(await http.request(message('/error')));
    expect(body['status'], 429);
    expect(body['body'], 'quota');
    expect(body['headers']['retry-after'], '3');
    expect(body['headers']['content-type'], 'text/plain; charset=utf-8');
    expect(requests.length, 1);
    expect(http.dispatched, 1);
  });

  test('same-origin and foreign redirects are rejected without second request',
      () async {
    for (final path in ['/redirect', '/foreign-redirect']) {
      await expectLater(
          http.request(message(path)), throwsA(isA<TranslationError>()));
    }
    expect(requests.map((request) => request.uri.path),
        ['/redirect', '/foreign-redirect']);
    expect(foreignRequests, 0);
  });

  test('invalid URLs methods headers and payloads reject before send boundary',
      () async {
    var before = 0;
    http = transport(beforeSend: () => before++);
    final original = jsonDecode(message('/ok')) as Map<String, dynamic>;
    for (final entry in <Map<String, Object?>>[
      {'url': 'http://example.invalid/'},
      {'url': 'file:///fixture'},
      {'url': 'http://user:pass@127.0.0.1:${server.port}/'},
      {'url': '$base#fragment'},
      {'url': 'http://127.0.0.1:${other.port}/'},
      {'httpMethod': 'CONNECT'},
      {'httpMethod': 'TRACE'},
      {'method': 'load_data'},
      {
        'headers': {'Cookie': 'private'}
      },
      {
        'headers': {'Proxy-Authorization': 'private'}
      },
      {
        'headers': {'Content-Length': '100'}
      },
      {
        'headers': {'X-Header': 'value\r\nCookie:private'}
      },
      {
        'headers': {'Authorization': 'a', 'authorization': 'b'}
      },
      {
        'data': {'unexpected': 'object'}
      },
    ]) {
      await expectLater(http.request(jsonEncode({...original, ...entry})),
          throwsA(isA<TranslationError>()));
    }
    expect(before, 0);
    expect(http.dispatched, 0);
    expect(requests, isEmpty);
    expect(foreignRequests, 0);
  });

  test('declared chunked and invalid-text response limits reject safely',
      () async {
    for (final path in [
      '/large-announced',
      '/large-chunked',
      '/invalid-utf8'
    ]) {
      await expectLater(
          http.request(message(path)), throwsA(isA<TranslationError>()));
    }
    expect(requests.length, 3);
  });

  test('cancel before admission performs no HTTP request', () async {
    final scope = TranslationScope()..cancel();
    await expectLater(run('/ok', scope: scope),
        throwsA(isA<TranslationCancelledException>()));
    expect(http.dispatched, 0);
    expect(requests, isEmpty);
  });

  test(
      'cancel during beforeSend waits for boundary settlement and sends nothing',
      () async {
    final entered = Completer<void>(), gate = Completer<void>();
    http = transport(beforeSend: () {
      entered.complete();
      return gate.future;
    });
    final scope = TranslationScope();
    final result = run('/ok', scope: scope);
    result.ignore();
    await entered.future;
    scope.cancel();
    gate.complete();
    await expectLater(result, throwsA(isA<TranslationCancelledException>()));
    expect(http.dispatched, 0);
    expect(requests, isEmpty);
  });

  test(
      'real active HTTP cancels before headers and no later script request runs',
      () async {
    final scope = TranslationScope();
    final result = run('/hold', scope: scope, source: '''
      async function translate({url}) {
        try { await Network.sendRequest('GET', url); } catch (_) {}
        await Network.sendRequest('GET', url.replace('/hold','/ok'));
        return 'late';
      }
    ''');
    result.ignore();
    await until(() => releases.isNotEmpty);
    scope.cancel();
    await expectLater(result, throwsA(isA<TranslationCancelledException>()));
    expect(http.dispatched, 1);
    expect(requests.length, 1);
  });

  test('real streamed body cancels and runtime closes without a late result',
      () async {
    final scope = TranslationScope();
    final result = run('/stream', scope: scope);
    result.ignore();
    await until(() => releases.isNotEmpty && receivedBytes == 7);
    scope.cancel();
    await expectLater(result, throwsA(isA<TranslationCancelledException>()));
    expect(http.dispatched, 1);
    expect(requests.length, 1);
  });

  test('wall timeout aborts pending HTTP without automatic retry', () async {
    final result = run('/hold', timeout: const Duration(milliseconds: 250));
    result.ignore();
    await until(() => releases.isNotEmpty);
    await expectLater(
        result,
        throwsA(isA<ScriptRuntimeError>().having(
            (error) => error.failure, 'failure', ScriptFailure.timeout)));
    expect(http.dispatched, 1);
    expect(requests.length, 1);
  });

  test('cancelled partial response leaves no late receive-timeout error',
      () async {
    http = transport(receiveTimeout: const Duration(milliseconds: 150));
    final scope = TranslationScope();
    final result = run('/stream', scope: scope);
    result.ignore();
    await until(() => releases.isNotEmpty && receivedBytes == 7);
    scope.cancel();
    await expectLater(result, throwsA(isA<TranslationCancelledException>()));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(requests.length, 1);
  });

  test('owned HTTP deadline covers both headers and partial response bodies',
      () async {
    for (final path in ['/hold', '/stream']) {
      http = transport(receiveTimeout: const Duration(milliseconds: 150));
      await expectLater(
          http.request(message(path)), throwsA(isA<TranslationError>()));
      await expectLater(
          http.request(message('/ok')), throwsA(isA<TranslationError>()));
      expect(http.dispatched, 1);
    }
    expect(requests.map((request) => request.uri.path), ['/hold', '/stream']);
  });
}

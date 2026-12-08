import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_requests.dart';

class _Call {
  _Call(this.request);
  final HttpRequest request;
  final release = Completer<void>();
  int status = 200;
  bool finished = false;
  void complete() {
    if (!release.isCompleted) release.complete();
  }
}

class _LoopbackHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HttpServer server;
  late Dio client;
  final calls = <_Call>[];
  final handlers = <Future<void>>[];
  var active = 0, peak = 0;
  var status = 200;
  bool automatic = false;
  const page = (source: 'a', book: '42', chapter: 'c', index: 0);

  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 1000 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    expect(condition(), isTrue);
  }

  TranslationConfig config(
          [TranslationService service = TranslationService.openai]) =>
      TranslationConfig(
          'http://127.0.0.1:${server.port}', 'fixture', 'key', 'English',
          service: service);

  Future<void> handle(HttpRequest request) async {
    final call = _Call(request)..status = status;
    calls.add(call);
    active++;
    peak = math.max(peak, active);
    try {
      await request.drain<void>();
      if (automatic) call.complete();
      await call.release.future;
      request.response.statusCode = call.status;
      request.response.headers.contentType = ContentType.json;
      final path = request.uri.path;
      final translated = '{"translations":["Translated"]}';
      final Object response;
      if (path.endsWith('/messages')) {
        response = {
          'content': [
            {'type': 'text', 'text': translated}
          ]
        };
      } else if (path.endsWith(':generateContent')) {
        response = {
          'candidates': [
            {
              'finishReason': 'STOP',
              'content': {
                'parts': [
                  {'text': translated}
                ]
              }
            }
          ]
        };
      } else if (path.contains('translate_a')) {
        response = [
          [
            ['Translated', request.uri.queryParameters['q']]
          ]
        ];
      } else {
        response = {
          'choices': [
            {
              'message': {'content': translated}
            }
          ]
        };
      }
      request.response.write(jsonEncode(response));
      await request.response.close();
    } on HttpException {
      // A deliberately timed out client may have already closed its socket.
    } on SocketException {
      // A deliberately cancelled client may have already closed its socket.
    } finally {
      active--;
      call.finished = true;
    }
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-requests-http-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    calls.clear();
    handlers.clear();
    active = peak = 0;
    status = 200;
    automatic = false;
    appdata = Appdata();
    TranslationRequests.instance.concurrency = 1;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => handlers.add(handle(request)));
    client = Dio(BaseOptions(receiveTimeout: const Duration(seconds: 5)))
      ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => HttpOverrides.runWithHttpOverrides(
              () => HttpClient()..findProxy = (_) => 'DIRECT',
              _LoopbackHttp()));
    // Exercise all service protocols through the same controlled loopback server.
    client.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      final uri = options.uri;
      options.path = uri
          .replace(scheme: 'http', host: '127.0.0.1', port: server.port)
          .toString();
      handler.next(options);
    }));
  });
  tearDown(() async {
    automatic = true;
    for (final call in calls) {
      call.complete();
    }
    client.close(force: true);
    await server.close(force: true);
    await Future.wait(handlers);
    expect((
      TranslationRequests.instance.active,
      TranslationRequests.instance.waiting
    ), (
      0,
      0
    ));
  });

  test('default global permit spans actual HTTP and delays the send boundary',
      () async {
    var sent = 0;
    final first =
        config().translate(['Hello'], client: client, beforeSend: () => sent++);
    final second =
        config().translate(['Hello'], client: client, beforeSend: () => sent++);
    await until(() => calls.length == 1);
    expect((sent, peak, TranslationRequests.instance.waiting), (1, 1, 1));
    calls.first.complete();
    expect(await first, ['Translated']);
    await until(() => calls.length == 2);
    expect((sent, peak), (2, 1));
    calls.last.complete();
    expect(await second, ['Translated']);
  });

  test(
      'two global permits bound HTTP across all four services and Google segments',
      () async {
    appdata.settings[94] = '2';
    final requests = [
      for (final service in const [
        TranslationService.openai,
        TranslationService.claude,
        TranslationService.gemini,
        TranslationService.google
      ])
        config(service).translate(
            service == TranslationService.google
                ? ['Hello', 'Again']
                : ['Hello'],
            client: client)
    ];
    await until(() => calls.length == 2);
    expect((
      peak,
      TranslationRequests.instance.active,
      TranslationRequests.instance.waiting
    ), (
      2,
      2,
      2
    ));
    automatic = true;
    for (final call in calls.toList()) {
      call.complete();
    }
    final results = await Future.wait(requests);
    expect(results.last, ['Translated', 'Translated']);
    expect(calls.length, 5);
    expect(peak, lessThanOrEqualTo(2));
  });

  test(
      'queued scope and CancelToken cancellations send nothing and free entries',
      () async {
    final first = config().translate(['Hello'], client: client);
    await until(() => calls.length == 1);
    var sent = 0;
    final scope = TranslationScope();
    final pending = scope.run(() => config()
        .translate(['Hello'], client: client, beforeSend: () => sent++));
    final cancelled =
        expectLater(pending, throwsA(isA<TranslationCancelledException>()));
    scope.cancel();
    await cancelled;
    final token = CancelToken();
    final tokenPending = config().translate(['Hello'],
        client: client, cancelToken: token, beforeSend: () => sent++);
    final tokenCancelled = expectLater(
        tokenPending,
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '已取消翻译')));
    token.cancel();
    await tokenCancelled;
    expect(
        (sent, calls.length, TranslationRequests.instance.waiting), (0, 1, 0));
    calls.first.complete();
    await first;
  });

  test(
      'send validation runs after admission and cancellation during validation sends nothing',
      () async {
    final validation = Completer<void>();
    final scope = TranslationScope();
    var validating = false;
    final pending = scope.run(() =>
        config().translate(['Hello'], client: client, beforeSend: () async {
          validating = true;
          await validation.future;
        }));
    final assertion =
        expectLater(pending, throwsA(isA<TranslationCancelledException>()));
    await until(() => validating);
    scope.cancel();
    validation.complete();
    await assertion;
    expect(calls, isEmpty);
  });

  test('429 releases the permit, never retries, and next request may proceed',
      () async {
    final first = config().translate(['Hello'], client: client);
    final failed = expectLater(
        first,
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', contains('429'))));
    await until(() => calls.length == 1);
    calls.first.status = 429;
    calls.first.complete();
    await failed;
    automatic = true;
    expect(await config().translate(['Hello'], client: client), ['Translated']);
    expect(calls.length, 2);
  });

  test(
      'HTTP timeout has no automatic retry and late response cannot complete a new page',
      () async {
    client.options.receiveTimeout = const Duration(milliseconds: 100);
    final first = config().translate(['Hello'], client: client);
    final failed = expectLater(first, throwsA(isA<TranslationError>()));
    await until(() => calls.length == 1);
    await failed;
    expect((calls.length, TranslationRequests.instance.active), (1, 0));
    client.options.receiveTimeout = const Duration(seconds: 5);
    final second = config().translate(['Hello'], client: client);
    var finished = false;
    final observed = second.then((value) {
      finished = true;
      return value;
    });
    await until(() => calls.length == 2);
    calls.first.complete();
    await until(() => calls.first.finished);
    expect(finished, isFalse);
    calls.last.complete();
    expect(await observed, ['Translated']);
    expect(calls.length, 2);
  });

  test(
      'paused chapter waiting for API remains pending; resume uses OCR and sends once',
      () async {
    final first = config().translate(['Hello'], client: client);
    await until(() => calls.length == 1);
    var ocr = 0;
    final library = PageTranslation('${root.path}/paused.db', (_) async {
      ocr++;
      return [
        TextBlock(
            rect: const PixelRect(80, 60, 250, 140),
            lines: [],
            text: 'Hello',
            vertical: false,
            background: 0xffffff,
            foreground: 0)
      ];
    });
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final queue = ChapterTasks(
        '${root.path}/chapters.db',
        (_) async => (i, send) async {
              await library.translate(
                  page,
                  'English',
                  () async => bytes,
                  (lines) => config().translate(lines,
                      client: client, beforeSend: PageTranslation.markSending),
                  beforeSend: send,
                  manualSendBoundary: true);
            });
    addTearDown(() async {
      await library.beginRestore();
      library.close();
      queue.dispose();
    });
    queue.enqueue('book', 'Book', {}, 1);
    await until(() => TranslationRequests.instance.waiting == 1);
    final saved = sqlite3.open('${root.path}/chapters.db');
    expect(saved.select('SELECT state FROM work').single['state'], 'pending');
    saved.dispose();
    queue.pause('book');
    await queue.idle;
    expect((
      queue.list().single.failed,
      queue.list().single.uncertain,
      calls.length
    ), (
      0,
      0,
      1
    ));
    calls.first.complete();
    await first;
    automatic = true;
    queue.resume('book');
    await queue.idle;
    expect((ocr, calls.length, queue.list().single.state),
        (1, 2, ChapterState.finished));
  });

  test('three HTTP failures pause a chapter and do not auto resend its pages',
      () async {
    automatic = true;
    status = 429;
    final queue = ChapterTasks(
        '${root.path}/failures.db',
        (_) async => (i, send) async {
              await config()
                  .translate(['Hello'], client: client, beforeSend: send);
            });
    addTearDown(queue.dispose);
    queue.enqueue('book', 'Book', {}, 5);
    await queue.idle;
    final task = queue.list().single;
    expect((task.state, task.failed, task.done, calls.length),
        (ChapterState.paused, 3, 0, 3));
  });

  test(
      'reader joining a queued chapter keeps one request when the chapter pauses',
      () async {
    final blocker = config().translate(['Hello'], client: client);
    await until(() => calls.length == 1);
    final library = PageTranslation(
        '${root.path}/joined.db',
        (_) async => [
              TextBlock(
                  rect: const PixelRect(80, 60, 250, 140),
                  lines: [],
                  text: 'Hello',
                  vertical: false,
                  background: 0xffffff,
                  foreground: 0)
            ]);
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final queue = ChapterTasks(
        '${root.path}/joined-chapters.db',
        (_) async => (i, send) async {
              await library.translate(
                  page,
                  'English',
                  () async => bytes,
                  (lines) => config().translate(lines,
                      client: client, beforeSend: PageTranslation.markSending),
                  beforeSend: send,
                  manualSendBoundary: true);
            });
    addTearDown(() async {
      await library.beginRestore();
      library.close();
      queue.dispose();
    });
    queue.enqueue('book', 'Book', {}, 1);
    await until(() => TranslationRequests.instance.waiting == 1);
    var redundant = 0;
    final reader =
        library.translate(page, 'English', () async => bytes, (lines) async {
      redundant++;
      return ['Unexpected'];
    });
    queue.pause('book');
    await queue.idle;
    expect(TranslationRequests.instance.waiting, 1);
    automatic = true;
    calls.first.complete();
    await blocker;
    expect(await reader, isNotNull);
    expect((calls.length, redundant), (2, 0));
    queue.resume('book');
    await queue.idle;
    expect(
        (calls.length, queue.list().single.state), (2, ChapterState.finished));
  });

  test(
      'API queue saturation is explicit and causes zero extra HTTP or send marks',
      () async {
    final queue = TranslationRequests(maxWaiting: 0);
    final first =
        config().translate(['Hello'], client: client, requests: queue);
    await until(() => calls.length == 1);
    var sent = 0;
    await expectLater(
        config().translate(['Hello'],
            client: client, requests: queue, beforeSend: () => sent++),
        throwsA(isA<TranslationBusyError>()));
    expect((calls.length, sent), (1, 0));
    calls.first.complete();
    await first;
    expect((queue.active, queue.waiting), (0, 0));
  });

  test(
      'pausing an already sent Google page drains its segments and restore waits for cache',
      () async {
    final library = PageTranslation(
        '${root.path}/google.db',
        (_) async => [
              for (final text in ['Hello', 'Again'])
                TextBlock(
                    rect: const PixelRect(80, 60, 250, 140),
                    lines: [],
                    text: text,
                    vertical: false,
                    background: 0xffffff,
                    foreground: 0)
            ]);
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final queue = ChapterTasks(
        '${root.path}/google-chapters.db',
        (_) async => (i, send) async {
              await library.translate(
                  page,
                  'English',
                  () async => bytes,
                  (lines) => config(TranslationService.google).translate(lines,
                      client: client, beforeSend: PageTranslation.markSending),
                  beforeSend: send,
                  manualSendBoundary: true);
            });
    addTearDown(() async {
      await library.beginRestore();
      library.close();
      queue.dispose();
    });
    queue.enqueue('book', 'Book', {}, 1);
    await until(() => calls.length == 1);
    final saved = sqlite3.open('${root.path}/google-chapters.db');
    expect(saved.select('SELECT state FROM work').single['state'], 'sending');
    saved.dispose();
    queue.pause('book');
    var restored = false;
    final restoring = library.beginRestore().then((_) => restored = true);
    calls.first.complete();
    await until(() => calls.length == 2);
    expect((restored, TranslationRequests.instance.active), (false, 1));
    calls.last.complete();
    await queue.idle;
    await restoring;
    library.finishRestore();
    expect(queue.list().single.done, 1);
    queue.resume('book');
    await queue.idle;
    expect((calls.length, peak, queue.list().single.state),
        (2, 1, ChapterState.finished));
    expect(await library.cachedImage(page, 'English', () async => bytes),
        isNotNull);
  });
}

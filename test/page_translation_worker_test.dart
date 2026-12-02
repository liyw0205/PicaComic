import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';

void Function(SendPort) _entry(SendPort observer) =>
    (responses) => _controlledWorker(responses, observer);

void _controlledWorker(SendPort responses, SendPort observer) {
  final commands = ReceivePort();
  commands.listen((dynamic message) async {
    if (message == null) {
      commands.close();
      return;
    }
    final request = message as OcrWorkerRequest;
    final gate = ReceivePort();
    observer.send(gate.sendPort);
    await gate.first;
    gate.close();
    request.pixels.materialize();
    const rect = PixelRect(80, 60, 250, 140);
    responses.send(OcrWorkerReply(
        request.id,
        [
          TextBlock(
              rect: rect,
              lines: [TextLine(rect, 'Hello', 1)],
              text: 'Hello',
              vertical: false,
              background: 0xffffff,
              foreground: 0)
        ],
        failed: request.paths.recognizer == 'fail'));
  });
  responses.send(commands.sendPort);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late OcrWorker worker;
  late PageTranslation library;
  late ReceivePort observer;
  late Completer<SendPort> started;
  var automatic = false, failing = false, ocr = 0;
  final gates = <SendPort>[];
  const page = (source: 'a', book: '42', chapter: 'c1', index: 0);

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('ocr-worker-integration-');
    App.cachePath = App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    automatic = failing = false;
    ocr = 0;
    gates.clear();
    started = Completer<SendPort>();
    observer = ReceivePort();
    observer.listen((dynamic message) {
      final gate = message as SendPort;
      gates.add(gate);
      ocr++;
      if (!started.isCompleted) started.complete(gate);
      if (automatic) gate.send(true);
    });
    worker = OcrWorker(entryPoint: _entry(observer.sendPort));
    library = PageTranslation(
        '${root.path}/${DateTime.now().microsecondsSinceEpoch}.db',
        (image) => worker.recognize(
            image,
            OcrModelPaths(
                detector: 'det',
                recognizer: failing ? 'fail' : 'rec',
                dictionary: 'dict')));
  });
  tearDown(() async {
    automatic = true;
    for (final gate in gates) {
      gate.send(true);
    }
    await worker.dispose();
    library.close();
    observer.close();
  });

  test('reader and chapter join once; cached pages do not occupy the worker',
      () async {
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    var requests = 0, joined = false;
    Future<List<String>> request(List<String> lines) async {
      requests++;
      return ['Translated'];
    }

    final first = library.translate(page, 'en', () async => bytes, request);
    final gate = await started.future;
    final same = library.translate(page, 'en', () async => bytes, request,
        onJoin: () => joined = true);
    gate.send(true);
    final rendered = await first;
    expect(await same, rendered);
    expect(joined, isTrue);
    expect((ocr, requests), (1, 1));
    await worker.release();
    expect(await library.translate(page, 'en', () async => bytes, request),
        rendered);
    await CacheManager().deleteKeyword('translation-v1-');
    expect(await library.cachedImage(page, 'en', () async => bytes), isNotNull);
    await library.translate(page, 'fr', () async => bytes, request);
    expect((ocr, requests), (1, 2));
  });

  test('restore drains OCR and paused chapter sends no new API request',
      () async {
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    var requests = 0, drained = false;
    final queue = ChapterTasks(
        '${root.path}/chapter.db',
        (_) async => (index, send) async {
              await library.translate(page, 'en', () async => bytes,
                  (lines) async {
                requests++;
                return ['Translated'];
              }, beforeSend: send);
            });
    addTearDown(queue.dispose);
    queue.enqueue('book', 'Book', {}, 1);
    final gate = await started.future;
    final paused = queue.pauseForRestore();
    final restoring = library.beginRestore().then((_) => drained = true);
    expect(
        () => library.translate(page, 'en', () async => bytes, (_) async => []),
        throwsA(isA<TranslationError>()));
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    gate.send(true);
    await paused;
    await restoring;
    expect(requests, 0);
    expect(queue.list().single.state, ChapterState.paused);
    library.finishRestore();
    queue.resume('book');
    await queue.idle;
    expect((ocr, requests), (1, 1));
    expect(queue.list().single.state, ChapterState.finished);
  });

  test('OCR failure sends no API request; explicit retry rebuilds the worker',
      () async {
    automatic = failing = true;
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    var requests = 0;
    Future<List<String>> request(List<String> _) async {
      requests++;
      return ['Translated'];
    }

    await expectLater(
        library.translate(page, 'en', () async => bytes, request),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', contains('OCR 识别失败'))));
    expect((ocr, requests), (1, 0));
    failing = false;
    expect(await library.translate(page, 'en', () async => bytes, request),
        isNotNull);
    expect((ocr, requests), (2, 1));
  });
}

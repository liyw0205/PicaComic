import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Uint8List bytes;
  late PageTranslation library;
  late TranslationPreparation preparation;
  final gates = <Completer<void>>[];
  var ocr = 0, requests = 0, reads = 0;
  const page = (source: 'a', book: '42', chapter: 'c', index: 0);
  const next = (source: 'a', book: '42', chapter: 'c', index: 1);
  Completer<void> gate() {
    final value = Completer<void>();
    gates.add(value);
    return value;
  }

  Future<Uint8List> original() async {
    reads++;
    return bytes;
  }

  Future<List<String>> request(List<String> _) async {
    requests++;
    return ['Translated'];
  }

  Future<List<TextBlock>> recognize(RgbaImage _) async {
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
  }

  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 1000 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(condition(), isTrue);
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('page-preparation-');
    App.dataPath = App.cachePath = root.path;
    bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    reads = requests = ocr = 0;
    gates.clear();
    preparation = TranslationPreparation(maxActive: 1, maxWaiting: 2);
    library = PageTranslation(
        '${root.path}/${DateTime.now().microsecondsSinceEpoch}.db', recognize,
        preparation: preparation);
  });
  tearDown(() async {
    for (final value in gates) {
      if (!value.isCompleted) value.complete();
    }
    await library.beginRestore();
    library.close();
  });

  test('decoded page waiting for API holds its slot and next page is not read',
      () async {
    final api = gate();
    final first = library.translate(page, 'en', original, (lines) async {
      requests++;
      await api.future;
      return ['Translated'];
    });
    await until(() => requests == 1);
    final second = library.translate(next, 'en', original, request);
    expect((preparation.active, preparation.waiting, reads, ocr), (1, 1, 1, 1));
    api.complete();
    expect(await first, isNotNull);
    expect(await second, isNotNull);
    expect((reads, ocr, requests), (2, 2, 2));
  });

  test('joined queued page occupies one entry and does not mark sending early',
      () async {
    final held = gate();
    final blocker =
        preparation.run('other', TranslationScope(), () => held.future);
    var sent = 0, joined = 0;
    final first = library.translate(page, 'en', original, request,
        beforeSend: () => sent++);
    final same = library.translate(page, 'en', original, request,
        onJoin: () => joined++, beforeSend: () => sent++);
    expect(
        (reads, requests, sent, joined, preparation.waiting), (0, 0, 0, 1, 1));
    held.complete();
    await blocker;
    expect(await first, await same);
    expect((reads, ocr, requests, sent), (1, 1, 1, 2));
  });

  test('cancelled creator does not stop a reader joined to the same page',
      () async {
    final held = gate();
    final blocker =
        preparation.run('other', TranslationScope(), () => held.future);
    final creator = TranslationScope(), reader = TranslationScope();
    var creatorSent = 0, readerSent = 0;
    final first = library.translate(page, 'en', original, request,
        scope: creator, beforeSend: () => creatorSent++);
    final assertion =
        expectLater(first, throwsA(isA<TranslationCancelledException>()));
    final same = library.translate(page, 'en', original, request,
        scope: reader, beforeSend: () => readerSent++);
    creator.cancel();
    await assertion;
    expect(preparation.waiting, 1);
    held.complete();
    await blocker;
    expect(await same, isNotNull);
    expect((reads, requests, creatorSent, readerSent), (1, 1, 0, 1));
  });

  test(
      'all queued subscribers stop with zero reads and immediate queue removal',
      () async {
    final held = gate();
    final blocker =
        preparation.run('other', TranslationScope(), () => held.future);
    final scope = TranslationScope();
    final pending =
        library.translate(page, 'en', original, request, scope: scope);
    final assertion =
        expectLater(pending, throwsA(isA<TranslationCancelledException>()));
    scope.cancel();
    await assertion;
    await library.beginRestore();
    expect((reads, requests, preparation.waiting), (0, 0, 0));
    held.complete();
    await blocker;
  });

  test(
      'cancel after send drains the response, preserves cache, and never resends',
      () async {
    final api = gate();
    final scope = TranslationScope();
    final first = library.translate(page, 'en', original, (lines) async {
      requests++;
      await api.future;
      return ['Translated'];
    }, scope: scope);
    await until(() => requests == 1);
    scope.cancel();
    var drained = false;
    final restore = library.beginRestore().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    expect(preparation.active, 1);
    api.complete();
    final image = await first;
    await restore;
    library.finishRestore();
    expect(await library.translate(page, 'en', original, request), image);
    expect((ocr, requests), (1, 1));
  });

  test(
      'late joining chapter is marked sending only for the request already sent',
      () async {
    final api = gate();
    final first = library.translate(page, 'en', original, (lines) async {
      requests++;
      await api.future;
      return ['Translated'];
    });
    await until(() => requests == 1);
    var sent = 0;
    final same = library.translate(page, 'en', original, request,
        beforeSend: () => sent++);
    expect(sent, 1);
    api.complete();
    expect(await same, await first);
    expect(requests, 1);
  });

  test(
      'cache redraw shares one prepared page; cancelled cache read does not decode',
      () async {
    await library.translate(page, 'en', original, request);
    await CacheManager().deleteKeyword('translation-v1-');
    reads = 0;
    final held = gate();
    final blocker =
        preparation.run('other', TranslationScope(), () => held.future);
    final scope = TranslationScope();
    final cancelled = library.cachedImage(page, 'en', original, scope: scope);
    final assertion =
        expectLater(cancelled, throwsA(isA<TranslationCancelledException>()));
    scope.cancel();
    await assertion;
    await until(() => preparation.waiting == 0);
    final first = library.cachedImage(page, 'en', original);
    final same = library.cachedImage(page, 'en', original);
    expect((reads, preparation.waiting), (0, 1));
    held.complete();
    await blocker;
    expect(await first, await same);
    expect((reads, ocr, requests), (1, 1, 1));
  });

  test(
      'busy chapter page stays pending, pauses, and resumes without failure retry',
      () async {
    final held = gate();
    final blocker =
        preparation.run('other', TranslationScope(), () => held.future);
    final fillers = [
      for (var i = 0; i < 2; i++)
        preparation.run('queued-$i', TranslationScope(), () async {})
    ];
    final queue = ChapterTasks(
        '${root.path}/busy.db',
        (_) async => (i, send) async {
              await library.translate(page, 'en', original, request,
                  beforeSend: send);
            });
    addTearDown(queue.dispose);
    queue.enqueue('busy', 'Busy', {}, 1);
    await queue.idle;
    final task = queue.list().single;
    expect((task.state, task.done, task.failed, task.uncertain),
        (ChapterState.paused, 0, 0, 0));
    expect(task.reason, contains('繁忙'));
    expect((reads, requests), (0, 0));
    held.complete();
    await blocker;
    await Future.wait(fillers);
    queue.resume('busy');
    await queue.idle;
    expect(queue.list().single.state, ChapterState.finished);
    expect((reads, requests), (1, 1));
  });

  test('OCR busy is a displayed busy error, not a new provider request',
      () async {
    library.close();
    library = PageTranslation('${root.path}/worker-busy.db',
        (_) async => throw const OcrWorkerBusyException(),
        preparation: preparation);
    await expectLater(
        library.translate(page, 'en', original, request),
        throwsA(isA<TranslationBusyError>()
            .having((e) => e.message, 'message', contains('OCR 队列繁忙'))));
    expect(requests, 0);
  });

  test('deferred send boundary remains unsent during provider validation',
      () async {
    final validation = gate();
    final scope = TranslationScope();
    var sent = 0, validated = false;
    final first = library.translate(page, 'en', original, (lines) async {
      validated = true;
      await validation.future;
      PageTranslation.markSending();
      return request(lines);
    }, scope: scope, beforeSend: () => sent++, manualSendBoundary: true);
    final assertion =
        expectLater(first, throwsA(isA<TranslationCancelledException>()));
    await until(() => validated);
    scope.cancel();
    await assertion;
    expect((sent, requests), (0, 0));
    validation.complete();
    await library.beginRestore();
    expect((sent, requests), (0, 0));
  });
}

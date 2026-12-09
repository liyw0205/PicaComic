import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_display_settings.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/foundation/image_loader/image_task_priority.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Book extends JmReadingData {
  _Book(this.original) : super('Fixture', '42', ['chapter'], ['Chapter']);
  final File original;
  Completer<void>? gate;
  final started = Completer<void>();
  @override
  Stream<DownloadProgress> loadImage(int ep, int page, String url) async* {
    if (!started.isCompleted) started.complete();
    await gate?.future;
    yield DownloadProgress(1, 1, url, original.path);
  }
}

class _StreamBook extends JmReadingData {
  _StreamBook() : super('Streams', '42', ['chapter'], ['Chapter']);
  final streams = <StreamController<DownloadProgress>>[];
  final cancelled = <int>[];
  final priorities = <int>[];
  @override
  Stream<DownloadProgress> loadImage(int ep, int page, String url) {
    final index = streams.length;
    priorities.add(Zone.current[imageTaskPriorityZoneKey] as int);
    final stream = StreamController<DownloadProgress>(
        onCancel: () => cancelled.add(index));
    streams.add(stream);
    return stream.stream;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File original;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reader-translation-display-');
    App.dataPath = App.cachePath = root.path;
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    original = File('test/fixtures/page_translation/sample_page.png');
    final bytes = await original.readAsBytes();
    final seed = PageTranslation(
        '${root.path}/page_translation.db',
        (_) async => [
              TextBlock(
                  rect: const PixelRect(80, 60, 250, 140),
                  lines: [],
                  text: 'Hello',
                  vertical: false,
                  background: 0xff00ff,
                  foreground: 0)
            ]);
    final book = _Book(original);
    for (var i = 0; i < 2; i++) {
      await seed.translate(book.translationPage(1, i), 'en', () async => bytes,
          (_) async => ['Translation $i']);
      for (final digest in ['a' * 64, 'b' * 64]) {
        await seed.translate(
            book.translationPage(1, i),
            'en',
            () async => bytes,
            (_) async => [
                  digest.startsWith('a')
                      ? 'A $i'
                      : 'Second script translated page $i'
                ],
            scriptDigest: digest);
      }
    }
    seed.close();
  });
  tearDownAll(() async {
    PageTranslation.instance.close();
    ReaderTranslationTasks.queue.dispose();
    await root.delete(recursive: true);
  });

  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 100 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(condition(), isTrue);
  }

  ComicReadingPageLogic create(_Book book) {
    final logic = ComicReadingPageLogic(1, book, 1, () {});
    logic.urls = ['first', 'second'];
    addTearDown(() {
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      logic.dispose();
    });
    return logic;
  }

  test('manual display redraws immediately and respects the original toggle',
      () async {
    final book = _Book(original);
    final logic = create(book);
    final image = (await PageTranslation.instance
        .cachedImage(book.translationPage(1, 0), 'en', original.readAsBytes))!;
    logic.translatedImage = MemoryImage(image);
    logic.translatedIndex = 0;
    logic.translatedLanguage = 'en';
    await TranslationDisplaySettings.instance.save(const TranslationStyle(
        plate: TranslationPlate.black, removal: TranslationRemoval.plate));
    expect(logic.translatedImage, isNull);
    await until(() => logic.translatedImage != null);
    expect(logic.translatedImage!.bytes, isNot(image));
    logic.originalIndex = 0;
    logic.translatedImage = null;
    logic.translatedIndex = null;
    await TranslationDisplaySettings.instance.save(const TranslationStyle());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(logic.translatedImage, isNull);
    expect(logic.originalIndex, 0);
  });

  test(
      'fast scroll and style changes reject old responses and reload on return',
      () async {
    final book = _Book(original)..gate = Completer<void>();
    final logic = create(book);
    logic.enableTranslationDisplay('en');
    await book.started.future;
    logic.index = 2;
    await TranslationDisplaySettings.instance.save(const TranslationStyle(
        plate: TranslationPlate.white, removal: TranslationRemoval.local));
    logic.index = 1;
    book.gate!.complete();
    await until(() => logic.autoImages.containsKey(0));
    expect(logic.autoImages.keys, [0]);
    final expected = await PageTranslation.instance
        .cachedImage(book.translationPage(1, 0), 'en', original.readAsBytes);
    expect(logic.autoImages[0]!.bytes, expected);
    logic.index = 2;
    await until(() => logic.autoImages.containsKey(1));
    logic.index = 1;
    await until(() => logic.autoImages.containsKey(0));
    expect(logic.autoImages[0]!.bytes, expected);
  });

  test(
      'translation cancellation owns only its stream; reader and return still load',
      () async {
    final book = _StreamBook();
    final owner = Object();
    TranslationPreparation.instance
        .setVisible(owner, [book.translationPage(1, 0)]);
    addTearDown(() => TranslationPreparation.instance.clearVisible(owner));
    final scope = TranslationScope();
    final translated = scope.run(() => book.translationBytes(1, 0, 'same'));
    final assertion =
        expectLater(translated, throwsA(isA<TranslationCancelledException>()));
    final readerScope = ImageTaskScope(priority: 2);
    final reader = readerScope.bind(() => book.loadImage(1, 0, 'same')).first;
    await until(() => book.streams.length == 2);
    scope.cancel();
    await assertion;
    expect(book.cancelled, contains(0));
    expect(book.cancelled, isNot(contains(1)));
    book.streams[1].add(DownloadProgress(1, 1, 'same', original.path));
    expect((await reader).finished, isTrue);
    final returned =
        TranslationScope().run(() => book.translationBytes(1, 0, 'same'));
    await until(() => book.streams.length == 3);
    book.streams[2].add(DownloadProgress(1, 1, 'same', original.path));
    expect(await returned, await original.readAsBytes());
    expect(book.priorities, [2, 2, 2]);
    await readerScope.cancel();
    for (final stream in book.streams) {
      await stream.close();
    }
  });

  test(
      'manual style redraw uses its script identity and auto switch rejects late variants',
      () async {
    final book = _Book(original);
    final logic = create(book);
    final first = 'a' * 64, second = 'b' * 64;
    final image = (await PageTranslation.instance.cachedImage(
        book.translationPage(1, 0), 'en', original.readAsBytes,
        scriptDigest: first))!;
    logic.translatedImage = MemoryImage(image);
    logic.translatedIndex = 0;
    logic.translatedLanguage = 'en';
    logic.translatedScriptDigest = first;
    await TranslationDisplaySettings.instance.save(const TranslationStyle(
        plate: TranslationPlate.black, removal: TranslationRemoval.plate));
    await until(() => logic.translatedImage != null);
    final expectedA = await PageTranslation.instance.cachedImage(
        book.translationPage(1, 0), 'en', original.readAsBytes,
        scriptDigest: first);
    expect(logic.translatedImage!.bytes, expectedA);
    book.gate = Completer<void>();
    logic.enableTranslationDisplay('en', scriptDigest: first);
    await Future<void>.delayed(const Duration(milliseconds: 110));
    logic.enableTranslationDisplay('en', scriptDigest: second);
    expect(logic.autoImages, isEmpty);
    expect(logic.translatedImage, isNull);
    book.gate!.complete();
    await until(() => logic.autoImages.containsKey(0));
    final expectedB = await PageTranslation.instance.cachedImage(
        book.translationPage(1, 0), 'en', original.readAsBytes,
        scriptDigest: second);
    expect(logic.autoImages[0]!.bytes, expectedB);
    expect(expectedB, isNot(expectedA));
    logic.enableTranslationDisplay('en');
    await until(() => logic.autoImages.containsKey(0));
    expect(
        logic.autoImages[0]!.bytes,
        await PageTranslation.instance.cachedImage(
            book.translationPage(1, 0), 'en', original.readAsBytes));
    logic.resetPreloadState();
    expect(logic.autoScriptDigest, isNull);
    expect(logic.translatedScriptDigest, isNull);
  });

  test(
      'reader updates priority on first page and scroll; release clears its owner',
      () async {
    final book = _Book(original);
    final logic = create(book);
    logic.refreshTranslations();
    final first = book.translationPage(1, 0),
        second = book.translationPage(1, 1);
    expect(TranslationPreparation.instance.isForeground(first), isTrue);
    final scope = logic.translationScope;
    logic.index = 2;
    expect(scope.isCancelled, isTrue);
    expect(TranslationPreparation.instance.isForeground(first), isFalse);
    expect(TranslationPreparation.instance.isForeground(second), isTrue);
    logic.resetPreloadState();
    expect(TranslationPreparation.instance.isForeground(second), isFalse);
  });
}

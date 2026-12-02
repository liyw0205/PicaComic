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
    await TranslationDisplaySettings.instance
        .save(const TranslationStyle(plate: TranslationPlate.black));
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
}

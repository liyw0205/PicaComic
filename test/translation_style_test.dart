import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_renderer.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:pica_comic/foundation/settings_schema.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Uint8List original;
  late PageTranslation engine;
  const plateStyle = TranslationStyle(removal: TranslationRemoval.plate);
  var style = plateStyle;
  int ocr = 0, requests = 0;
  const page = (source: 'test', book: '42', chapter: '1', index: 0);
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-style-');
    App.dataPath = App.cachePath = root.path;
    original = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    style = plateStyle;
    ocr = requests = 0;
    await CacheManager().clear();
    engine = PageTranslation(
        '${root.path}/${DateTime.now().microsecondsSinceEpoch}.db', (_) async {
      ocr++;
      return [
        TextBlock(
            rect: const PixelRect(80, 60, 250, 140),
            lines: [],
            text: 'Hello',
            vertical: false,
            background: 0xff00ff,
            foreground: 0)
      ];
    }, renderStyle: () => style);
  });
  tearDown(() => engine.close());
  Future<List<String>> request(List<String> _) async {
    requests++;
    return ['Translated text'];
  }

  Future<Uint8List> offline() async => throw const SocketException('offline');

  test('old settings get defaults and malformed styles are rejected', () {
    final defaults = Appdata().settings;
    final upgraded = SettingsSchema.decode(defaults.take(93).toList(), defaults,
        strict: true);
    expect(TranslationStyle.decode(upgraded[93]), const TranslationStyle());
    const saved = TranslationStyle(
        font: TranslationFont.serif,
        scale: 1.5,
        plate: TranslationPlate.black,
        rounded: false);
    expect(TranslationStyle.decode(saved.encode()), saved);
    const local = TranslationStyle(removal: TranslationRemoval.local);
    expect(TranslationStyle.decode(local.encode()), local);
    expect(TranslationStyle.decode(saved.encode()).removal,
        TranslationRemoval.artwork);
    expect(
        TranslationStyle.decode(jsonEncode(
                jsonDecode(saved.encode()) as Map..remove('removal')))
            .removal,
        TranslationRemoval.artwork);
    expect(TranslationStyle.decode(plateStyle.encode()), plateStyle);
    for (final raw in [
      '{}',
      'null',
      '[]',
      saved.encode().replaceFirst('1.5', '100'),
      saved.encode().replaceFirst('serif', 'unknown'),
      saved.encode().replaceFirst('false', 'null'),
      local.encode().replaceFirst('local', 'unknown'),
    ]) {
      final settings = [...defaults]..[93] = raw;
      expect(() => SettingsSchema.decode(settings, defaults, strict: true),
          throwsFormatException);
      expect(SettingsSchema.decode(settings, defaults)[93], defaults[93]);
    }
  });

  test(
      'style changes reuse text, preserve each render, and never send a request',
      () async {
    final first =
        await engine.translate(page, 'en', () async => original, request);
    style = const TranslationStyle(
        plate: TranslationPlate.black,
        rounded: false,
        removal: TranslationRemoval.plate);
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    final black = await engine.cachedImage(page, 'en', () async => original);
    expect(black, isNot(first));
    final image = img.decodePng(black!)!;
    expect(image.getPixel(85, 65).r, 0);
    expect(await engine.cachedImage(page, 'en', offline), black);
    expect(await engine.translate(page, 'en', () async => original, request),
        black);
    style = plateStyle;
    expect(await engine.cachedImage(page, 'en', offline), first);
    style = const TranslationStyle(removal: TranslationRemoval.local);
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    expect(
        await engine.cachedImage(page, 'en', () async => original), isNotNull);
    expect(await engine.cachedImage(page, 'en', offline), isNotNull);
    expect((ocr, requests), (1, 1));
  });

  test('a style change during a cache read returns the latest style', () async {
    await engine.translate(page, 'en', () async => original, request);
    final gate = Completer<Uint8List>();
    final reading = engine.cachedImage(page, 'en', () => gate.future);
    style = const TranslationStyle(
        plate: TranslationPlate.white, removal: TranslationRemoval.plate);
    gate.complete(original);
    final result = await reading;
    expect(result, await engine.cachedImage(page, 'en', () async => original));
    expect(img.decodePng(result!)!.getPixel(85, 65).r, 255);
    expect((ocr, requests), (1, 1));
  });

  test('editing during an image read invalidates every old style', () async {
    await engine.translate(page, 'en', () async => original, request);
    style = const TranslationStyle(
        plate: TranslationPlate.black, removal: TranslationRemoval.plate);
    final oldBlack = await engine.cachedImage(page, 'en', () async => original);
    final gate = Completer<Uint8List>();
    final pending = engine.cachedImage(page, 'en', () => gate.future);
    await engine.editEntry(engine.libraryEntries().single, ['Corrected text']);
    gate.complete(original);
    final corrected = await pending;
    expect(corrected, isNot(oldBlack));
    expect(
        corrected, await engine.cachedImage(page, 'en', () async => original));
    style = plateStyle;
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    expect(
        await engine.cachedImage(page, 'en', () async => original), isNotNull);
    expect((ocr, requests), (1, 1));
    await engine.deleteEntries({engine.libraryEntries().single.id});
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    style = const TranslationStyle(
        plate: TranslationPlate.black, removal: TranslationRemoval.plate);
    expect(await engine.cachedImage(page, 'en', offline), isNull);
  });

  test('legacy plates remain opt-in and are never reused in artwork mode',
      () async {
    final first =
        (await engine.translate(page, 'en', () async => original, request))!;
    final id =
        jsonEncode([page.source, page.book, page.chapter, page.index, 'en']);
    final prefix =
        'translation-v1-${sha256.convert(utf8.encode(id))}-${sha256.convert(original)}';
    await CacheManager().deleteKeyword('translation-v1-');
    await CacheManager().writeCache(prefix, first);
    expect(await engine.cachedImage(page, 'en', offline), first);
    style = const TranslationStyle();
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    expect(await engine.cachedImage(page, 'en', () async => original),
        isNot(first));
    style = plateStyle;
    await engine.editEntry(engine.libraryEntries().single, ['Updated']);
    expect(await engine.cachedImage(page, 'en', offline), isNull);
    expect((ocr, requests), (1, 1));
  });

  test('fonts, scaling and long edge text stay within the page', () async {
    TranslatedBlock block(PixelRect rect, String text) => TranslatedBlock(
        rect: rect,
        lineRects: [],
        original: 'Original',
        translation: text,
        vertical: false,
        background: 0xff00ff,
        foreground: 0);
    final short = block(const PixelRect(40, 40, 500, 180), 'Hello');
    final regular = layoutBlock(short, const ui.Size(800, 1100));
    final large = layoutBlock(short, const ui.Size(800, 1100),
        style: const TranslationStyle(font: TranslationFont.serif, scale: 1.5));
    expect(large.painter.text!.style!.fontFamily, 'serif');
    expect(large.painter.text!.style!.fontSize,
        greaterThan(regular.painter.text!.style!.fontSize!));
    expect(large.plate, regular.plate);
    regular.painter.dispose();
    large.painter.dispose();
    final edge = layoutBlock(
        block(const PixelRect(700, 1000, 795, 1098),
            List.filled(20, 'long text').join(' ')),
        const ui.Size(800, 1100),
        style: const TranslationStyle(scale: 1.5));
    expect(edge.plate.left, greaterThanOrEqualTo(0));
    expect(edge.plate.right, lessThanOrEqualTo(800));
    expect(edge.plate.bottom, lessThanOrEqualTo(1100));
    expect(edge.fits, isFalse);
    expect(edge.plate.top, 1000);
    edge.painter.dispose();
    final decoded = await decodePage(original);
    try {
      final bytes = await renderTranslatedPage(decoded.image, [short],
          style: const TranslationStyle(
              plate: TranslationPlate.white,
              rounded: false,
              removal: TranslationRemoval.plate));
      final image = img.decodePng(bytes)!;
      expect(image.getPixel(42, 42).r, 255);
      expect(image.getPixel(600, 500).r,
          img.decodePng(original)!.getPixel(600, 500).r);
    } finally {
      decoded.dispose();
    }
  });
}

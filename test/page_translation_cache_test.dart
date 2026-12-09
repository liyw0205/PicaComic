import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:pica_comic/foundation/secret_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-translation-');
    App.cachePath = App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));

  test(
      'page results survive restart, missing renders, and explicit retranslation',
      () async {
    final original =
        await File('test/fixtures/page_translation/sample_page.png')
            .readAsBytes();
    const page = (source: 'a', book: '42', chapter: 'c1', index: 0);
    final db = '${root.path}/pages.db';
    var ocr = 0, requests = 0;
    final started = Completer<void>(), release = Completer<void>();
    Future<List<TextBlock>> recognize(RgbaImage image) async {
      ocr++;
      const rect = PixelRect(80, 60, 250, 140);
      return [
        TextBlock(
            rect: rect,
            lines: [TextLine(rect, 'Hello', 1)],
            text: 'Hello',
            vertical: false,
            background: 0xff00ff,
            foreground: 0)
      ];
    }

    Future<List<String>> request(List<String> lines) async {
      requests++;
      if (!started.isCompleted) started.complete();
      await release.future;
      return ['Translation $requests'];
    }

    const style = TranslationStyle(removal: TranslationRemoval.plate);
    var engine = PageTranslation(db, recognize, renderStyle: () => style);
    try {
      final first = engine.translate(page, 'en', () async => original, request);
      await started.future;
      var joined = false;
      final duplicate = engine.translate(
          page, 'en', () async => original, request,
          onJoin: () => joined = true);
      expect(joined, isTrue);
      release.complete();
      final image = (await first)!;
      expect(await duplicate, image);
      expect((ocr, requests), (1, 1));
      final rendered = img.decodePng(image)!;
      expect((rendered.width, rendered.height), (800, 1100));
      var colored = 0;
      final plate = rendered.getRange(80, 60, 170, 80);
      while (plate.moveNext()) {
        final p = plate.current;
        if (p.r == 255 && p.g == 0 && p.b == 255) colored++;
      }
      expect(colored, greaterThan(250));
      expect(rendered.getPixel(400, 500).r,
          img.decodePng(original)!.getPixel(400, 500).r);
      engine.close();
      engine = PageTranslation(db, recognize, renderStyle: () => style);
      expect(
          await engine.translate(page, 'en',
              () async => throw const SocketException('offline'), request),
          image);
      await CacheManager().deleteKeyword('translation-v1-');
      expect(await engine.cachedImage(page, 'en', () async => original), image);
      expect(
          await engine.cachedImage(
              page, 'en', () async => Uint8List.fromList([...original, 0])),
          isNull);
      expect(
          await engine.cachedImage(
              page, 'ja', () => fail('no result to redraw')),
          isNull);
      expect(await engine.translate(page, 'en', () async => original, request),
          image);
      expect((ocr, requests), (1, 1));
      await engine.translate(page, 'en', () async => original, request,
          replace: true);
      expect((ocr, requests), (1, 2));
      await engine.translate(page, 'fr', () async => original, request);
      expect((ocr, requests), (1, 3));
      final changed = Uint8List.fromList([...original, 0]);
      await engine.translate(page, 'en', () async => changed, request);
      expect((ocr, requests), (2, 4));
      await engine.translate((source: 'b', book: '42', chapter: 'c1', index: 0),
          'en', () async => original, request);
      expect((ocr, requests), (3, 5));
    } finally {
      engine.close();
    }
  });

  test('a failed provider request keeps OCR and permits retry', () async {
    final engine = PageTranslation(
        '${root.path}/retry.db',
        (_) async => [
              TextBlock(
                  rect: const PixelRect(0, 0, 100, 40),
                  lines: [],
                  text: 'test',
                  vertical: false,
                  background: 0xffffff,
                  foreground: 0)
            ]);
    addTearDown(engine.close);
    const page = (source: 'x', book: 'b', chapter: '', index: 1);
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    await expectLater(
        engine.translate(page, 'en', () async => bytes, (_) async => []),
        throwsA(isA<TranslationError>()));
    expect(
        await engine.translate(
            page, 'en', () async => bytes, (_) async => ['test']),
        isNull);
    expect(
        await engine.translate(
            page, 'en', () async => bytes, (_) => fail('cached')),
        isNull);
  });

  test('provider credentials and result validation', () async {
    SecretStoreRegistry.configure(MemorySecretStore());
    const config =
        TranslationConfig('https://example.org', 'model', 'secret', 'English');
    await config.save();
    final loaded = (await TranslationConfig.load())!;
    expect(loaded.key, 'secret');
    expect(
        loaded.endpoint.toString(), 'https://example.org/v1/chat/completions');
    Map answer(List lines) => {
          'choices': [
            {
              'message': {
                'content': jsonEncode({'translations': lines})
              }
            }
          ]
        };
    expect(TranslationConfig.parseAnswer(answer(['one', 'two']), 2),
        ['one', 'two']);
    for (final invalid in [
      answer(['one']),
      answer([null, 'two']),
      answer(['', 'two'])
    ]) {
      expect(() => TranslationConfig.parseAnswer(invalid, 2),
          throwsA(isA<TranslationError>()));
    }
  });
}

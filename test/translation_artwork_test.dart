import 'dart:typed_data';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_renderer.dart';
import 'package:pica_comic/foundation/page_translation/text_blocks.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  TranslatedBlock block(String text) => TranslatedBlock(
      rect: const PixelRect(50, 50, 100, 80),
      lineRects: const [PixelRect(50, 50, 100, 80)],
      original: 'Original',
      translation: text,
      vertical: false,
      background: 0xffffff,
      foreground: 0);

  test('long translations never expand into the neighbouring artwork', () {
    final layout = layoutBlock(block(List.filled(100, 'long text').join(' ')),
        const ui.Size(400, 400));
    addTearDown(layout.painter.dispose);
    expect(layout.plate.top, greaterThanOrEqualTo(50));
    expect(layout.plate.bottom, lessThanOrEqualTo(80));
  });

  test('unfittable text is not erased before layout is rejected', () async {
    final page = await decodePage(
        Uint8List.fromList(img.encodePng(img.Image(width: 400, height: 400))));
    addTearDown(page.dispose);
    var called = false;
    await renderTranslatedPage(
        page.image, [block(List.filled(100, 'long text').join(' '))],
        style: const TranslationStyle(removal: TranslationRemoval.local),
        pixels: page.rgba, inpaint: (_, __) async {
      called = true;
      throw StateError('must not erase a rejected layout');
    });
    expect(called, isFalse);
  });

  test('a bubble border between neighbouring lines prevents their merge', () {
    final pixels = Uint8List(400 * 400 * 4)..fillRange(0, 400 * 400 * 4, 255);
    for (var x = 60; x < 300; x++) {
      final i = (138 * 400 + x) * 4;
      pixels[i] = pixels[i + 1] = pixels[i + 2] = 0;
    }
    final result = groupLines(RgbaImage(400, 400, pixels), [
      TextLine(const PixelRect(80, 100, 280, 130), 'First bubble', .9),
      TextLine(const PixelRect(80, 145, 280, 175), 'Second bubble', .9),
    ]);
    expect(result, hasLength(2));
  });

  test('safe lettering is replaced without changing pixels outside its area',
      () async {
    final source = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final page = await decodePage(source);
    addTearDown(page.dispose);
    final pixelsBefore = Uint8List.fromList(page.rgba.pixels);
    const safe = PixelRect(90, 100, 425, 240);
    final text = TranslatedBlock(
        rect: const PixelRect(115, 123, 390, 215),
        lineRects: const [
          PixelRect(115, 123, 390, 165),
          PixelRect(115, 174, 360, 215)
        ],
        layoutRect: safe,
        confidences: const [.99, .99],
        original: 'WHAT ARE YOU DOING HERE?',
        translation: 'Hello',
        vertical: false,
        background: 0xffffff,
        foreground: 0);
    final bytes =
        await renderTranslatedPage(page.image, [text], pixels: page.rgba);
    final before = img.decodePng(source)!, after = img.decodePng(bytes)!;
    var changed = 0, outside = 0;
    for (var y = 0; y < before.height; y++) {
      for (var x = 0; x < before.width; x++) {
        final a = before.getPixel(x, y), b = after.getPixel(x, y);
        if (a.r == b.r && a.g == b.g && a.b == b.b) continue;
        changed++;
        if (x < safe.left ||
            x >= safe.right ||
            y < safe.top ||
            y >= safe.bottom) outside++;
      }
    }
    expect(changed, greaterThan(100));
    expect(outside, 0);
    expect(page.rgba.pixels, pixelsBefore);
  });

  test('low-confidence blocks preserve the entire original image', () async {
    final source = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final page = await decodePage(source);
    addTearDown(page.dispose);
    final text = TranslatedBlock.fromJson({
      ...block('Hello').toJson(),
      'confidence': [.3]
    });
    var called = false;
    final bytes = await renderTranslatedPage(page.image, [text],
        pixels: page.rgba, inpaint: (_, __) async {
      called = true;
      throw StateError('unsafe');
    });
    expect(called, isFalse);
    expect(img.decodePng(bytes)!.convert(numChannels: 4).getBytes(),
        img.decodePng(source)!.convert(numChannels: 4).getBytes());
  });
}

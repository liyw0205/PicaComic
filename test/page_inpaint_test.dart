import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_inpaint.dart';
import 'package:pica_comic/foundation/page_translation/page_renderer.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';

RgbaImage _fixture(String kind, {bool text = true}) {
  const width = 512, height = 256;
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var grey = switch (kind) {
        'gradient' => 235 - (50 * x ~/ width),
        'screentone' => (x % 8 < 3 && y % 8 < 3) ? 150 : 245,
        'dark' => 15,
        _ => 245,
      };
      if (kind == 'art' && (y - (100 + x * 0.08)).abs() < 3) grey = 20;
      final i = (y * width + x) * 4;
      pixels[i] = pixels[i + 1] = pixels[i + 2] = grey;
      pixels[i + 3] = 255;
    }
  }
  if (text) {
    for (var y = 82; y < 136; y++) {
      for (var x = 80; x < 430; x++) {
        final gx = (x - 80) % 35;
        if (gx < 6 ||
            (gx >= 18 && gx < 24) ||
            (y >= 104 && y < 111 && gx < 24)) {
          final i = (y * width + x) * 4;
          pixels[i] = pixels[i + 1] = pixels[i + 2] = kind == 'dark' ? 245 : 15;
        }
      }
    }
  }
  return RgbaImage(width, height, pixels);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const rect = PixelRect(80, 82, 430, 136);
  const regions = [
    (block: 0, lines: [rect])
  ];

  for (final kind in ['flat', 'gradient', 'dark']) {
    test('$kind background removes strokes without changing other pixels', () {
      final image = _fixture(kind);
      final expected = _fixture(kind, text: false);
      final result = eraseInpaintRegions(image, regions);
      expect(result.erased, {0});
      for (var i = 0; i < image.pixels.length; i += 4) {
        expect(
            (image.pixels[i] - expected.pixels[i]).abs(), lessThanOrEqualTo(2));
      }
    });
  }
  for (final kind in ['screentone', 'art']) {
    test('$kind rejects removal and keeps the entire source bitmap', () {
      final image = _fixture(kind);
      final before = Uint8List.fromList(image.pixels);
      expect(eraseInpaintRegions(image, regions).erased, isEmpty);
      expect(image.pixels, before);
    });
  }

  test('blank, degenerate and oversized regions fall back without mutation',
      () {
    final image = _fixture('flat', text: false);
    final before = Uint8List.fromList(image.pixels);
    final result = eraseInpaintRegions(image, [
      (block: 0, lines: [rect]),
      (block: 1, lines: [const PixelRect(-50, -50, -10, -10)]),
      (block: 2, lines: <PixelRect>[]),
      (block: 3, lines: [const PixelRect(50, 50, 50, 80)]),
    ]);
    expect(result.erased, isEmpty);
    expect(image.pixels, before);
    final large = RgbaImage(1024, 1024, Uint8List(1024 * 1024 * 4));
    expect(
        eraseInpaintRegions(large, [
          (block: 0, lines: [const PixelRect(0, 0, 1024, 1024)])
        ]).erased,
        isEmpty);
  });

  test('a rejected line rejects the whole block before any erasing', () {
    final image = _fixture('flat');
    final before = Uint8List.fromList(image.pixels);
    expect(
        eraseInpaintRegions(image, [
          (block: 0, lines: [rect, const PixelRect(1, 1, 1, 1)])
        ]).erased,
        isEmpty);
    expect(image.pixels, before);
  });

  test('cumulative window budget rejects a block before partial mutation', () {
    final image = _fixture('flat');
    final before = Uint8List.fromList(image.pixels);
    const area = PixelRect(50, 40, 450, 190);
    final result =
        eraseInpaintRegions(image, [(block: 0, lines: List.filled(50, area))]);
    // OCR rectangles total 3M pixels, but their padded windows exceed 4M.
    expect(result.erased, isEmpty);
    expect(image.pixels, before);
  });

  test('line art crossing a clipped text window still falls back', () {
    final image = _fixture('flat', text: false);
    for (var x = 0; x < 80; x++) {
      for (var y = 16; y < 22; y++) {
        final i = (y * image.width + x) * 4;
        image.pixels[i] = image.pixels[i + 1] = image.pixels[i + 2] = 15;
      }
    }
    final before = Uint8List.fromList(image.pixels);
    expect(
        eraseInpaintRegions(image, [
          (block: 0, lines: [const PixelRect(0, 0, 32, 180)])
        ]).erased,
        isEmpty);
    expect(image.pixels, before);
  });

  test('worker owns its mutable copy and multiple requests finish', () async {
    final image = _fixture('flat');
    final before = Uint8List.fromList(image.pixels);
    final pending = [
      for (var i = 0; i < 3; i++) PageInpainter.erase(image, regions)
    ];
    for (final result in await Future.wait(pending)) {
      expect(result.erased, {0});
      expect(result.image.pixels, _fixture('flat', text: false).pixels);
    }
    expect(image.pixels, before);
  });

  test('edge and vertical bold glyphs can be removed without outside damage',
      () {
    final image = _fixture('flat', text: false);
    const area = PixelRect(0, 0, 32, 180);
    for (var y = 0; y < 175; y++) {
      for (var x = 4; x < 24; x++) {
        if (x < 10 || (y % 30 >= 15 && y % 30 < 21)) {
          final i = (y * image.width + x) * 4;
          image.pixels[i] = image.pixels[i + 1] = image.pixels[i + 2] = 15;
        }
      }
    }
    expect(
        eraseInpaintRegions(image, [
          (block: 0, lines: [area])
        ]).erased,
        {0});
    expect(image.pixels, _fixture('flat', text: false).pixels);
  });

  Future<DecodedPage> decode(RgbaImage image) =>
      decodePage(Uint8List.fromList(img.encodePng(img.Image.fromBytes(
          width: image.width,
          height: image.height,
          bytes: image.pixels.buffer,
          numChannels: 4))));
  TranslatedBlock block({String translation = 'Translated text'}) =>
      TranslatedBlock(
          rect: rect,
          lineRects: [rect],
          original: 'Original',
          translation: translation,
          vertical: false,
          background: 0xff00ff,
          foreground: 0);
  const local = TranslationStyle(removal: TranslationRemoval.local);

  test(
      'accepted block draws without a plate while rejected block keeps a plate',
      () async {
    final accepted = await decode(_fixture('flat'));
    final rejected = await decode(_fixture('art'));
    try {
      final clean = img.decodePng(await renderTranslatedPage(
          accepted.image, [block()],
          style: local, pixels: accepted.rgba))!;
      final fallback = img.decodePng(await renderTranslatedPage(
          rejected.image, [block()],
          style: local, pixels: rejected.rgba))!;
      expect(clean.getPixel(85, 84).r, 245);
      expect(clean.getPixel(85, 84).b, 245);
      expect(fallback.getPixel(85, 84).r, 255);
      expect(fallback.getPixel(85, 84).g, 0);
    } finally {
      accepted.dispose();
      rejected.dispose();
    }
  });

  test(
      'worker exception falls back to identical plate render and keeps original',
      () async {
    final decoded = await decode(_fixture('flat'));
    final original = Uint8List.fromList(decoded.rgba.pixels);
    try {
      final fallback = await renderTranslatedPage(decoded.image, [block()],
          style: local,
          pixels: decoded.rgba,
          inpaint: (_, __) async => throw StateError('worker failed'));
      expect(
          fallback,
          await renderTranslatedPage(decoded.image, [block()],
              style:
                  const TranslationStyle(removal: TranslationRemoval.plate)));
      expect(decoded.rgba.pixels, original);
      var called = false;
      await renderTranslatedPage(decoded.image, [block(translation: '')],
          style: local, pixels: decoded.rgba, inpaint: (image, regions) async {
        called = true;
        return InpaintResult(image, {});
      });
      expect(called, isFalse);
    } finally {
      decoded.dispose();
    }
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/page_renderer.dart';
import 'package:pica_comic/foundation/page_translation/page_inpaint.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final runtime = Platform.environment['PICA_ORT_LIB'];
  final models = Platform.environment['PICA_OCR_MODELS'];
  test(
      'shipping OCR and protected renderer replace safe text with no outside damage',
      () async {
    final font = Platform.environment['PICA_TEST_FONT'];
    if (font != null) {
      final loader = FontLoader('sans-serif');
      loader.addFont(File(font).readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
    final source = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    final decoded = await decodePage(source);
    addTearDown(decoded.dispose);
    final originalPixels = Uint8List.fromList(decoded.rgba.pixels);
    final blocks = await recognizePage(
        decoded.rgba,
        OcrModelPaths(
            detector: '$models/det.onnx',
            recognizer: '$models/rec.onnx',
            dictionary: '$models/dict.txt'),
        runtimePath: runtime);
    expect(blocks, hasLength(4));
    const translations = [
      'Why are you here?',
      'Lovely weather! Let us go for a walk.',
      'Hello! How are you?',
      'Later that day'
    ];
    final translated = [
      for (var i = 0; i < blocks.length; i++)
        TranslatedBlock(
          rect: blocks[i].rect,
          lineRects: blocks[i].lines.map((l) => l.rect).toList(),
          original: blocks[i].text,
          translation: translations[i],
          vertical: blocks[i].vertical,
          background: blocks[i].background,
          foreground: blocks[i].foreground,
          layoutRect: blocks[i].layoutRect,
          confidences: blocks[i].lines.map((l) => l.confidence).toList(),
          regions: [
            for (final l in blocks[i].lines)
              if (l.region != null) l.region!
          ],
        )
    ];
    var accepted = <int>{};
    final png = await renderTranslatedPage(decoded.image, translated,
        style: const TranslationStyle(font: TranslationFont.sans),
        pixels: decoded.rgba, inpaint: (image, regions) async {
      final result = await PageInpainter.erase(image, regions, bounds: {
        for (final r in regions)
          r.block: translated[r.block].layoutRect ?? translated[r.block].rect
      });
      accepted = result.erased;
      return result;
    });
    expect(accepted, isNotEmpty);
    final before = img.decodePng(source)!, after = img.decodePng(png)!;
    var changed = 0, outside = 0;
    for (var y = 0; y < before.height; y++) {
      for (var x = 0; x < before.width; x++) {
        final a = before.getPixel(x, y), b = after.getPixel(x, y);
        if (a.r == b.r && a.g == b.g && a.b == b.b) continue;
        changed++;
        if (!accepted.any((i) {
          final r = translated[i].layoutRect ?? translated[i].rect;
          return x >= r.left && x < r.right && y >= r.top && y < r.bottom;
        })) outside++;
      }
    }
    expect(changed, greaterThan(100));
    expect(outside, 0);
    expect(decoded.rgba.pixels, originalPixels);
    final evidence = Platform.environment['PICA_TRANSLATION_EVIDENCE'];
    if (evidence != null) {
      await Directory(evidence).create(recursive: true);
      await File('$evidence/protected.png').writeAsBytes(png);
      await File('$evidence/render.json').writeAsString(jsonEncode({
        'accepted': accepted.toList(),
        'changedPixels': changed,
        'outsidePixels': outside,
        'blocks': [for (final b in translated) b.toJson()],
        'note':
            'Artificial multilingual fixture and fixed translations, not user-page accuracy or paid model evaluation.',
      }));
    }
  },
      skip: runtime == null || models == null
          ? 'set PICA_ORT_LIB and PICA_OCR_MODELS'
          : null);
}

import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';

/// Runs the shipping OCR pipeline on the regression page with real models.
Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('Usage: dart tool/verify_page_ocr.dart LIBRARY MODEL_DIR');
    exitCode = 64;
    return;
  }
  final fixture = File('test/fixtures/page_translation/sample_page.png');
  final decoded = img.decodePng(await fixture.readAsBytes())!;
  final image = RgbaImage(decoded.width, decoded.height,
      decoded.convert(numChannels: 4).getBytes(order: img.ChannelOrder.rgba));
  final paths = OcrModelPaths(
    detector: '${args[1]}/det.onnx',
    recognizer: '${args[1]}/rec.onnx',
    dictionary: '${args[1]}/dict.txt',
  );
  final blocks = await recognizePage(image, paths, runtimePath: args[0]);
  final recognized = blocks.expand((b) => b.lines).map((l) => l.text).join(' ');
  for (final expected in [
    'WHAT ARE YOU',
    'DOING HERE',
    '今天天气真好',
    '我们去散步吧',
    'LATER THAT DAY',
    'こんにちは',
    '元気ですか'
  ]) {
    if (!recognized.toUpperCase().contains(expected)) {
      throw StateError('Missing "$expected" in "$recognized"');
    }
  }
  stdout.writeln(
      'OCR passed: ${blocks.length} blocks, ${decoded.width} x ${decoded.height}');
}

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';

/// Runs the shipping OCR pipeline on the regression page with real models.
Future<void> main(List<String> args) async {
  if (args.length < 2 || args.length > 3) {
    stderr.writeln(
        'Usage: dart tool/verify_page_ocr.dart LIBRARY MODEL_DIR [OUTPUT_JSON]');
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

  final expected = _signature(blocks);
  final before = sha256.convert(image.pixels).toString();
  final worker = OcrWorker();
  final checks = <String>[];
  Future<void> check(String name, {OcrModelPaths? models}) async {
    final result =
        await worker.recognize(image, models ?? paths, runtimePath: args[0]);
    if (_signature(result) != expected) {
      throw StateError('$name changed OCR output');
    }
    checks.add(name);
  }

  Future<void> fails(String name, OcrModelPaths models, String library) async {
    try {
      await worker.recognize(image, models, runtimePath: library);
    } on OcrWorkerException {
      checks.add(name);
      return;
    }
    throw StateError('$name did not fail');
  }

  try {
    final concurrent = await Future.wait([
      for (var i = 0; i < 3; i++)
        worker.recognize(image, paths, runtimePath: args[0])
    ]);
    if (concurrent.any((v) => _signature(v) != expected)) {
      throw StateError('Concurrent pages changed OCR output');
    }
    checks.add('three admitted pages');
    await check('reused sessions');
    final rssBeforeIdle = ProcessInfo.currentRss;
    await Future<void>.delayed(const Duration(seconds: 11));
    final rssAfterIdle = ProcessInfo.currentRss;
    await check('idle release and rebuild');
    await worker.release();
    await check('explicit release and rebuild');
    await check('model identity switch',
        models: OcrModelPaths(
            detector: '${args[1]}/./det.onnx',
            recognizer: paths.recognizer,
            dictionary: paths.dictionary));
    await fails(
        'partial session initialization failure',
        OcrModelPaths(
            detector: paths.detector,
            recognizer: '${args[1]}/missing.onnx',
            dictionary: paths.dictionary),
        args[0]);
    await check('rebuild after model failure');
    await fails('runtime identity failure', paths, '${args[0]}.missing');
    await check('rebuild after runtime failure');
    if (sha256.convert(image.pixels).toString() != before) {
      throw StateError('Worker changed original pixels');
    }
    checks.add('original pixels preserved');
    await worker.release();

    final tall = img.Image(width: 1600, height: 6000, numChannels: 4);
    img.fill(tall, color: img.ColorRgba8(255, 255, 255, 255));
    final enlarged = img.copyResize(decoded, width: 1600);
    img.compositeImage(tall, enlarged);
    img.compositeImage(tall, enlarged, dstY: 3200);
    final longPage = RgbaImage(
        tall.width, tall.height, tall.getBytes(order: img.ChannelOrder.rgba));
    final baseline = await recognizePage(longPage, paths, runtimePath: args[0]);
    if (baseline.isEmpty) throw StateError('Long-page fixture has no OCR text');
    final longSignature = _signature(baseline);
    final longResults = await Future.wait([
      for (var i = 0; i < 3; i++)
        worker.recognize(longPage, paths, runtimePath: args[0])
    ]);
    if (longResults.any((v) => _signature(v) != longSignature)) {
      throw StateError('Worker changed long-page OCR output');
    }
    checks.add('three long pages match per-page baseline');
    final report = {
      'runtime': Platform.version,
      'checks': checks,
      'sampleBlocks': blocks.length,
      'sampleOutputSha256': expected,
      'longPage': {
        'width': longPage.width,
        'height': longPage.height,
        'blocks': baseline.length,
        'outputSha256': longSignature,
        'text': baseline.map((v) => v.text).toList()
      },
      'processMaxRss': ProcessInfo.maxRss,
      'sampledRssBeforeIdle': rssBeforeIdle,
      'sampledRssAfterIdle': rssAfterIdle,
      'notes': 'Standalone Dart, real models; not Flutter release app memory. '
          'Artificial long page checks parity, not recognition quality.',
    };
    final json = const JsonEncoder.withIndent('  ').convert(report);
    if (args.length == 3) {
      final output = File(args[2]);
      await output.parent.create(recursive: true);
      await output.writeAsString(json);
    }
    stdout.writeln(json);
  } finally {
    await worker.dispose();
  }
}

String _signature(List<TextBlock> blocks) => sha256
    .convert(utf8.encode(jsonEncode([
      for (final block in blocks)
        {
          'rect': block.rect.toList(),
          'text': block.text,
          'vertical': block.vertical,
          'background': block.background,
          'foreground': block.foreground,
          'lines': [
            for (final line in block.lines)
              {
                'rect': line.rect.toList(),
                'text': line.text,
                'confidence': line.confidence
              }
          ]
        }
    ])))
    .toString();

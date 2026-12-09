import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';
import 'package:pica_comic/foundation/page_translation/ort.dart';
import 'package:pica_comic/foundation/page_translation/text_blocks.dart';
import 'package:pica_comic/foundation/page_translation/text_detector.dart';
import 'package:pica_comic/foundation/page_translation/text_recognizer.dart';

const _modes = [
  'per-page',
  'reuse-1-thread',
  'reuse-2-threads',
  'two-workers',
  'shipping-worker'
];
final _isScript = Platform.script.path.endsWith('.dart');

/// Each scenario gets a fresh process so processMaxRss has a meaningful boundary.
Future<void> main(List<String> args) async {
  if (args.firstOrNull == '--scenario') {
    stdout.writeln(jsonEncode(
        await _scenario(args[1], args[2], args[3], int.parse(args[4]))));
    return;
  }
  if (args.length < 2 || args.length > 4) {
    stderr.writeln('Usage: dart tool/benchmark_translation_ocr.dart '
        'LIBRARY MODEL_DIR [OUTPUT_JSON] [PAGES]');
    exitCode = 64;
    return;
  }
  final library = File(args[0]).absolute.path;
  final models = Directory(args[1]).absolute.path;
  final pages = args.length > 3 ? int.parse(args[3]) : 4;
  if (pages < 2 || pages > 20) throw ArgumentError('PAGES must be 2..20');
  final cases = <Object?>[];
  for (final mode in _modes) {
    final child = await Process.run(Platform.resolvedExecutable, [
      if (_isScript) Platform.script.toFilePath(),
      '--scenario',
      mode,
      library,
      models,
      '$pages'
    ]);
    if (child.exitCode != 0) {
      throw StateError('$mode failed: ${child.stderr}');
    }
    final result = jsonDecode(child.stdout as String);
    cases.add(result);
    stderr.writeln('$mode: ${result['elapsedMs']} ms; '
        'peak ${result['processMaxRss']} bytes');
  }
  final report = {
    'runtime': Platform.version,
    'execution': _isScript ? 'Dart JIT' : 'Dart AOT',
    'fixture': 'test/fixtures/page_translation/sample_page.png',
    'librarySha256':
        (await sha256.bind(File(library).openRead()).first).toString(),
    'modelSha256': {
      for (final name in ['det.onnx', 'rec.onnx', 'dict.txt'])
        name: (await sha256.bind(File('$models/$name').openRead()).first)
            .toString()
    },
    'notes': 'Repeated fixture, real models, no translation API or '
        'Flutter rendering. RSS includes VM and decode; not release app memory.',
    'cases': cases,
  };
  final output = File(args.length > 2
      ? args[2]
      : 'build/translation-performance/ocr-report.json');
  await output.parent.create(recursive: true);
  final json = const JsonEncoder.withIndent('  ').convert(report);
  await output.writeAsString(json);
  stdout.writeln(json);
}

Future<Map<String, Object?>> _scenario(
    String mode, String library, String models, int pages) async {
  if (!_modes.contains(mode)) throw ArgumentError.value(mode);
  final decoded = img.decodePng(
      await File('test/fixtures/page_translation/sample_page.png')
          .readAsBytes())!;
  final image = RgbaImage(decoded.width, decoded.height,
      decoded.convert(numChannels: 4).getBytes(order: img.ChannelOrder.rgba));
  final paths = OcrModelPaths(
      detector: '$models/det.onnx',
      recognizer: '$models/rec.onnx',
      dictionary: '$models/dict.txt');
  final before = ProcessInfo.currentRss;
  final watch = Stopwatch()..start();
  final runs = <Map<String, Object?>>[];
  if (mode == 'per-page') {
    for (var i = 0; i < pages; i++) {
      final pageWatch = Stopwatch()..start();
      final blocks = await recognizePage(image, paths, runtimePath: library);
      _verify(blocks);
      runs.add({'elapsedMs': pageWatch.elapsedMicroseconds / 1000});
    }
  } else if (mode == 'shipping-worker') {
    final worker = OcrWorker();
    try {
      for (var i = 0; i < pages; i++) {
        final pageWatch = Stopwatch()..start();
        final blocks =
            await worker.recognize(image, paths, runtimePath: library);
        _verify(blocks);
        runs.add({
          'elapsedMs': pageWatch.elapsedMicroseconds / 1000,
          'blocks': blocks.length,
          'sampledRss': ProcessInfo.currentRss
        });
      }
    } finally {
      await worker.dispose();
    }
  } else {
    final workers = mode == 'two-workers' ? 2 : 1;
    final threads = mode == 'reuse-1-thread' || workers == 2 ? 1 : 2;
    for (final worker in await Future.wait([
      for (var i = 0; i < workers; i++)
        Isolate.run(() => _reuse(image, paths, library, threads,
            pages ~/ workers + (i < pages % workers ? 1 : 0)))
    ])) {
      runs.add(worker);
    }
  }
  watch.stop();
  return {
    'mode': mode,
    'pages': pages,
    'elapsedMs': watch.elapsedMicroseconds / 1000,
    'sampledRssBefore': before,
    'sampledRssAfter': ProcessInfo.currentRss,
    'processMaxRss': ProcessInfo.maxRss,
    'runs': runs
  };
}

Map<String, Object?> _reuse(RgbaImage image, OcrModelPaths paths,
    String library, int threads, int pages) {
  OrtRuntime.libraryPath = library;
  final setup = Stopwatch()..start();
  final dictionary = File(paths.dictionary).readAsLinesSync();
  final runtime = OrtRuntime.open();
  try {
    final detSession = runtime.openSession(paths.detector, threads: threads);
    try {
      final recSession =
          runtime.openSession(paths.recognizer, threads: threads);
      try {
        setup.stop();
        final detector = TextDetector(detSession);
        final recognizer = TextRecognizer(recSession, dictionary);
        final runs = <Map<String, Object?>>[];
        for (var i = 0; i < pages; i++) {
          final watch = Stopwatch()..start();
          final boxes = detector.detectRegions(image);
          final detectMs = watch.elapsedMicroseconds / 1000;
          final lines = [
            for (final box in boxes)
              recognizer.read(image, box.rect, region: box)
          ]
              .where((line) =>
                  line.text.isNotEmpty &&
                  line.confidence >= OcrEngine.minConfidence)
              .toList();
          final blocks = groupLines(image, lines)
              .where((block) => isWorthTranslating(block.text))
              .toList();
          _verify(blocks);
          runs.add({
            'elapsedMs': watch.elapsedMicroseconds / 1000,
            'detectMs': detectMs,
            'boxes': boxes.length,
            'blocks': blocks.length,
            'sampledRss': ProcessInfo.currentRss
          });
        }
        return {
          'threads': threads,
          'setupMs': setup.elapsedMicroseconds / 1000,
          'pages': runs
        };
      } finally {
        recSession.close();
      }
    } finally {
      detSession.close();
    }
  } finally {
    OrtRuntime.close();
  }
}

void _verify(List<TextBlock> blocks) {
  final recognized = blocks.map((block) => block.text).join(' ').toUpperCase();
  for (final expected in [
    'WHAT ARE YOU',
    'DOING HERE',
    '今天天气真好',
    '我们去散步吧',
    'LATER THAT DAY',
    'こんにちは',
    '元気ですか'
  ]) {
    if (!recognized.contains(expected)) throw StateError('Missing $expected');
  }
}

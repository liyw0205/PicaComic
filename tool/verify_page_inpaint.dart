import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_inpaint.dart';

Future<void> main(List<String> args) async {
  if (args.length > 1) {
    throw ArgumentError('Expected at most one output directory');
  }
  final output =
      Directory(args.isEmpty ? 'build/inpaint-verification' : args[0]);
  await output.create(recursive: true);
  final source = img.decodePng(
      await File('test/fixtures/page_translation/sample_page.png')
          .readAsBytes())!;
  final pixels =
      source.convert(numChannels: 4).getBytes(order: img.ChannelOrder.rgba);
  final image = RgbaImage(source.width, source.height, pixels);
  const regions = [
    (
      block: 0,
      lines: [PixelRect(118, 123, 385, 164), PixelRect(118, 179, 357, 215)]
    ),
    (
      block: 1,
      lines: [PixelRect(438, 420, 670, 460), PixelRect(438, 476, 670, 513)]
    ),
    (
      block: 2,
      lines: [PixelRect(237, 697, 284, 924), PixelRect(171, 697, 210, 924)]
    ),
    (block: 3, lines: [PixelRect(486, 729, 738, 761)]),
  ];
  final watch = Stopwatch()..start();
  final result = await PageInpainter.erase(image, regions);
  watch.stop();
  final rows = <Map<String, Object?>>[];
  for (final region in regions) {
    var before = 0, after = 0;
    for (final line in region.lines) {
      for (var y = line.top; y < line.bottom; y++) {
        for (var x = line.left; x < line.right; x++) {
          final i = (y * image.width + x) * 4;
          if (region.block == 3 ? pixels[i] > 128 : pixels[i] < 128) {
            before++;
          }
          if (region.block == 3
              ? result.image.pixels[i] > 128
              : result.image.pixels[i] < 128) {
            after++;
          }
        }
      }
    }
    rows.add({
      'block': region.block,
      'accepted': result.erased.contains(region.block),
      'foregroundBefore': before,
      'foregroundAfter': after
    });
    if (!result.erased.contains(region.block) ||
        before == 0 ||
        after > before * 0.02) {
      throw StateError('Multilingual sample did not pass: ${rows.last}');
    }
  }
  var changedOutside = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final inText = regions.any((r) => r.lines.any((line) =>
          x >= line.left - 3 &&
          x < line.right + 3 &&
          y >= line.top - 3 &&
          y < line.bottom + 3));
      if (inText) continue;
      final i = (y * image.width + x) * 4;
      for (var c = 0; c < 4; c++) {
        if (pixels[i + c] != result.image.pixels[i + c]) {
          changedOutside++;
          break;
        }
      }
    }
  }
  if (changedOutside != 0) {
    throw StateError('Artwork changed: $changedOutside pixels');
  }
  final clean = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: result.image.pixels.buffer,
      numChannels: 4);
  final comparison = img.Image(width: image.width * 2, height: image.height);
  img.compositeImage(comparison, source);
  img.compositeImage(comparison, clean, dstX: image.width);
  await File('${output.path}/comparison.png')
      .writeAsBytes(img.encodePng(comparison));
  final report = {
    'fixture': 'test/fixtures/page_translation/sample_page.png',
    'runtime': Platform.version,
    'width': image.width,
    'height': image.height,
    'regions': [
      for (final r in regions)
        {
          'block': r.block,
          'lines': [for (final line in r.lines) line.toList()]
        }
    ],
    'workerElapsedMs': watch.elapsedMicroseconds / 1000,
    'changedOutsideText': changedOutside,
    'blocks': rows
  };
  final json = const JsonEncoder.withIndent('  ').convert(report);
  await File('${output.path}/report.json').writeAsString(json);
  stdout.writeln(json);
}

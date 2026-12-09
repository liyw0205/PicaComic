import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/text_detector.dart';
import 'package:pica_comic/foundation/page_translation/text_recognizer.dart';
import 'package:pica_comic/foundation/page_translation/text_geometry.dart';
import 'package:pica_comic/foundation/page_translation/text_blocks.dart';
import 'package:pica_comic/foundation/page_translation/bubble_layout.dart';

void main() {
  RgbaImage blank(int w, int h) =>
      RgbaImage(w, h, Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255));
  TextRegion region(PixelRect r, [double score = .9]) => TextRegion(
      r,
      [
        PixelPoint(r.left.toDouble(), r.top.toDouble()),
        PixelPoint(r.right.toDouble(), r.top.toDouble()),
        PixelPoint(r.right.toDouble(), r.bottom.toDouble()),
        PixelPoint(r.left.toDouble(), r.bottom.toDouble()),
      ],
      score);

  test('slanted DB core retains its oriented corners and confidence', () {
    final result = fitTextRegion(const [
      PixelPoint(10, 10),
      PixelPoint(90, 30),
      PixelPoint(88, 38),
      PixelPoint(8, 18)
    ], .92, 200, 200, 2, 2)!;
    expect(result.angle, closeTo(math.atan2(20, 80), .01));
    expect(result.vertical, isFalse);
    expect(result.width, greaterThan(result.height * 3));
    expect(result.confidence, .92);
    expect(TextRegion.fromJson(result.toJson()).corners, hasLength(4));
    expect(fitTextRegion([], .9, 100, 100, 1, 1), isNull);
  });

  test('quadrilateral crop follows tilted lettering, not its axis bounds', () {
    final page = blank(100, 100);
    final slanted = TextRegion(
        const PixelRect(10, 10, 90, 60),
        const [
          PixelPoint(10, 10),
          PixelPoint(90, 50),
          PixelPoint(90, 60),
          PixelPoint(10, 20)
        ],
        .9);
    for (var x = 10; x < 90; x++) {
      final top = 10 + (x - 10) ~/ 2;
      for (var y = top; y < top + 10; y++) {
        final i = (y * 100 + x) * 4;
        page.pixels[i] = page.pixels[i + 1] = page.pixels[i + 2] = 0;
      }
    }
    final crop = TextRecognizer.prepare(page, slanted.rect, false, 16, 8,
        region: slanted);
    expect(crop[4 * 16 + 2], closeTo(-1, .02));
    expect(crop[4 * 16 + 13], closeTo(-1, .02));
  });

  test('long pages use overlapping full-length tiles with no uncovered rows',
      () {
    for (final size in [(800, 6000), (1600, 6000), (6000, 800)]) {
      final tiles = TextDetector.tilesFor(size.$1, size.$2);
      expect(tiles.length, greaterThan(1));
      final vertical = size.$2 > size.$1;
      var covered = 0;
      for (final tile in tiles) {
        expect(vertical ? tile.top : tile.left, lessThanOrEqualTo(covered));
        covered = vertical ? tile.bottom : tile.right;
        expect(vertical ? tile.height : tile.width,
            vertical ? tiles.first.height : tiles.first.width);
      }
      expect(covered, vertical ? size.$2 : size.$1);
    }
    expect(TextDetector.tilesFor(800, 1100), hasLength(1));
  });

  test('overlap copies are deduplicated without merging adjacent lines', () {
    final first = region(const PixelRect(10, 10, 110, 30));
    final duplicate = region(const PixelRect(11, 11, 111, 31), .8);
    final next = region(const PixelRect(10, 24, 110, 44));
    final result = TextDetector.deduplicate([duplicate, next, first]);
    expect(result, hasLength(2));
    expect(result, contains(first));
  });

  test('neighbour chains cannot drift across separate bubbles', () {
    final result = groupLines(blank(300, 300), [
      TextLine(const PixelRect(10, 30, 100, 50), 'First', .9),
      TextLine(const PixelRect(50, 54, 140, 74), 'Second', .9),
      TextLine(const PixelRect(90, 78, 180, 98), 'Third', .9),
    ]);
    expect(result, hasLength(2));
  });

  test('nearby plain layout stops at a border and another detected line', () {
    final page = blank(300, 300);
    for (var y = 50; y < 150; y++) {
      final i = (y * 300 + 60) * 4;
      page.pixels[i] = page.pixels[i + 1] = page.pixels[i + 2] = 0;
    }
    final line = TextLine(const PixelRect(80, 80, 120, 100), 'Hello', .9);
    final neighbour = TextLine(const PixelRect(140, 80, 180, 100), 'Other', .9);
    final safe =
        bubbleLayoutRect(page, line.rect, [line], [line, neighbour], 0xffffff);
    expect(safe.left, 61);
    expect(safe.right, 140);
    expect(safe.top, greaterThanOrEqualTo(50));
    expect(safe.bottom, lessThanOrEqualTo(130));
  });

  test('Latin and Japanese blocks follow their source reading order', () {
    final page = blank(300, 300);
    List<TextBlock> blocks(String left, String right) => groupLines(page, [
          TextLine(const PixelRect(10, 30, 90, 50), left, .9),
          TextLine(const PixelRect(150, 30, 230, 50), right, .9),
        ]);
    expect(blocks('Left', 'Right').map((b) => b.text), ['Left', 'Right']);
    expect(blocks('左', '右').map((b) => b.text), ['右', '左']);
  });
}

import 'dart:math' as math;
import 'dart:typed_data';

import 'ocr_types.dart';
import 'ort.dart';
import 'text_geometry.dart';

/// Finds lines of text on a page with a DBNet model (PP-OCR detection).
///
/// The model answers with a probability map the size of its input; connected
/// areas above [_pixelThreshold] become boxes, which are then grown outwards
/// because the model marks only the core of each line.
class TextDetector {
  TextDetector(this._session);

  final OrtSession _session;

  /// Longest side fed to the model. Larger pages are scaled down.
  static const maxSide = 1280;

  static const _pixelThreshold = 0.3;
  static const _boxThreshold = 0.55;

  List<PixelRect> detect(RgbaImage image) =>
      [for (final region in detectRegions(image)) region.rect];

  List<TextRegion> detectRegions(RgbaImage image) {
    final regions = <TextRegion>[];
    for (final tile in tilesFor(image.width, image.height)) {
      final scale = math.min(1.0, maxSide / math.max(tile.width, tile.height));
      final w = math.max(32, (tile.width * scale / 32).round() * 32);
      final h = math.max(32, (tile.height * scale / 32).round() * 32);
      final input = prepare(image, w, h, tile: tile);
      final output = _session.run(input, [1, 3, h, w]).data;
      for (final region
          in regionsFromMap(output, w, h, tile.width, tile.height)) {
        // A word clipped at an interior edge belongs to the overlapping tile.
        final r = region.rect;
        if (tile.top > 0 && r.top <= 2 ||
            tile.bottom < image.height && r.bottom >= tile.height - 2 ||
            tile.left > 0 && r.left <= 2 ||
            tile.right < image.width && r.right >= tile.width - 2) continue;
        regions.add(
            region.shifted(tile.left, tile.top, image.width, image.height));
      }
    }
    return deduplicate(regions).take(200).toList();
  }

  /// Overlapping long-strip tiles keep small lettering at useful resolution.
  static List<PixelRect> tilesFor(int width, int height) {
    if (math.max(width, height) <= maxSide ||
        math.max(width, height) < math.min(width, height) * 2) {
      return [PixelRect(0, 0, width, height)];
    }
    final vertical = height >= width;
    final length = vertical ? height : width;
    final extent =
        math.min(length, math.max(1024, math.min(width, height) * 2));
    final stride = math.max(1, extent - extent ~/ 4);
    final result = <PixelRect>[];
    for (var offset = 0; offset < length; offset += stride) {
      final start = math.min(offset, length - extent);
      final end = math.min(length, start + extent);
      result.add(vertical
          ? PixelRect(0, start, width, end)
          : PixelRect(start, 0, end, height));
      if (end == length) break;
    }
    return result;
  }

  static List<TextRegion> deduplicate(List<TextRegion> regions) {
    regions.sort((a, b) {
      final score = b.confidence.compareTo(a.confidence);
      return score == 0 ? b.rect.area.compareTo(a.rect.area) : score;
    });
    final accepted = <TextRegion>[];
    for (final region in regions) {
      if (accepted.any((other) {
        final a = region.rect, b = other.rect;
        final overlap = math.max(
                0, math.min(a.right, b.right) - math.max(a.left, b.left)) *
            math.max(0, math.min(a.bottom, b.bottom) - math.max(a.top, b.top));
        final thickness = math.min(math.min(region.width, region.height),
            math.min(other.width, other.height));
        final across = region.vertical
            ? (a.centerX - b.centerX).abs()
            : (a.centerY - b.centerY).abs();
        return overlap / math.max(1, math.min(a.area, b.area)) > .75 &&
            region.vertical == other.vertical &&
            across < thickness * .5;
      })) continue;
      accepted.add(region);
      if (accepted.length == 200) break;
    }
    return accepted;
  }

  /// Resizes to [w] x [h] and normalizes into planar B, G, R floats, the layout
  /// the model was trained with.
  static Float32List prepare(RgbaImage image, int w, int h, {PixelRect? tile}) {
    const mean = [0.485, 0.456, 0.406];
    const std = [0.229, 0.224, 0.225];
    var out = Float32List(3 * w * h);
    var plane = w * h;
    tile ??= PixelRect(0, 0, image.width, image.height);
    var sx = tile.width / w, sy = tile.height / h;
    var src = image.pixels;
    for (var y = 0; y < h; y++) {
      var fy = tile.top + (y + 0.5) * sy - 0.5;
      var y0 = fy.floor().clamp(0, image.height - 1);
      var y1 = math.min(y0 + 1, image.height - 1);
      var wy = (fy - y0).clamp(0.0, 1.0);
      for (var x = 0; x < w; x++) {
        var fx = tile.left + (x + 0.5) * sx - 0.5;
        var x0 = fx.floor().clamp(0, image.width - 1);
        var x1 = math.min(x0 + 1, image.width - 1);
        var wx = (fx - x0).clamp(0.0, 1.0);
        var a = (y0 * image.width + x0) * 4;
        var b = (y0 * image.width + x1) * 4;
        var c = (y1 * image.width + x0) * 4;
        var d = (y1 * image.width + x1) * 4;
        var i = y * w + x;
        for (var ch = 0; ch < 3; ch++) {
          // Channel 0 of the model is blue: read R, G, B back to front.
          var o = 2 - ch;
          var top = src[a + o] * (1 - wx) + src[b + o] * wx;
          var bottom = src[c + o] * (1 - wx) + src[d + o] * wx;
          var value = (top * (1 - wy) + bottom * wy) / 255.0;
          out[ch * plane + i] = (value - mean[ch]) / std[ch];
        }
      }
    }
    return out;
  }

  /// Turns a [w] x [h] probability map into boxes in the coordinates of an
  /// image of [imageWidth] x [imageHeight].
  static List<PixelRect> boxesFromMap(
          Float32List map, int w, int h, int imageWidth, int imageHeight) =>
      [
        for (final r in regionsFromMap(map, w, h, imageWidth, imageHeight))
          r.rect
      ];

  static List<TextRegion> regionsFromMap(
      Float32List map, int w, int h, int imageWidth, int imageHeight) {
    var scaleX = imageWidth / w, scaleY = imageHeight / h;
    var seen = Uint8List(w * h);
    var stack = <int>[];
    var boxes = <TextRegion>[];
    for (var start = 0; start < w * h; start++) {
      if (seen[start] != 0 || map[start] < _pixelThreshold) continue;
      seen[start] = 1;
      stack.add(start);
      final rows = <int, (int, int)>{};
      var sum = 0.0;
      var count = 0;
      while (stack.isNotEmpty) {
        var p = stack.removeLast();
        var px = p % w, py = p ~/ w;
        final extent = rows[py];
        rows[py] = extent == null
            ? (px, px)
            : (math.min(px, extent.$1), math.max(px, extent.$2));
        sum += map[p];
        count++;
        for (var dy = -1; dy <= 1; dy++) {
          var ny = py + dy;
          if (ny < 0 || ny >= h) continue;
          for (var dx = -1; dx <= 1; dx++) {
            var nx = px + dx;
            if (nx < 0 || nx >= w) continue;
            var n = ny * w + nx;
            if (seen[n] == 0 && map[n] >= _pixelThreshold) {
              seen[n] = 1;
              stack.add(n);
            }
          }
        }
      }
      if (sum / count < _boxThreshold) continue;
      final region = fitTextRegion([
        for (final row in rows.entries) ...[
          PixelPoint(row.value.$1.toDouble(), row.key.toDouble()),
          PixelPoint(row.value.$2 + 1.0, row.key.toDouble()),
          PixelPoint(row.value.$1.toDouble(), row.key + 1.0),
          PixelPoint(row.value.$2 + 1.0, row.key + 1.0),
        ]
      ], sum / count, imageWidth, imageHeight, scaleX, scaleY);
      if (region != null) boxes.add(region);
    }
    return boxes;
  }
}

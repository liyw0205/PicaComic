import 'dart:math' as math;

import 'ocr_types.dart';

/// Expands only through nearby plain background, never through a bubble border,
/// artwork or another detected line. This is deliberately not a page flood fill.
PixelRect bubbleLayoutRect(RgbaImage image, PixelRect rect,
    List<TextLine> group, List<TextLine> allLines, int background) {
  var result = rect.clamp(image.width, image.height);
  final thickness = group
      .map((l) => l.vertical ? l.rect.width : l.rect.height)
      .reduce(math.min);
  final limit = (thickness * 1.5).round().clamp(4, 96);
  var budget = 120000;
  bool plain(PixelRect band) {
    if (band.area > budget) return false;
    budget -= band.area;
    for (final line in allLines) {
      if (group.contains(line)) continue;
      if (band.left < line.rect.right &&
          band.right > line.rect.left &&
          band.top < line.rect.bottom &&
          band.bottom > line.rect.top) return false;
    }
    for (var y = band.top; y < band.bottom; y++) {
      for (var x = band.left; x < band.right; x++) {
        final i = (y * image.width + x) * 4;
        if (image.pixels[i + 3] < 250) return false;
        for (var c = 0; c < 3; c++) {
          if ((image.pixels[i + c] - ((background >> ((2 - c) * 8)) & 255))
                  .abs() >
              32) {
            return false;
          }
        }
      }
    }
    return true;
  }

  final stopped = List<bool>.filled(4, false);
  for (var n = 0; n < limit && budget > 0; n++) {
    for (var edge = 0; edge < 4; edge++) {
      if (stopped[edge]) continue;
      final band = switch (edge) {
        0 => PixelRect(result.left - 1, result.top, result.left, result.bottom),
        1 => PixelRect(result.left, result.top - 1, result.right, result.top),
        2 =>
          PixelRect(result.right, result.top, result.right + 1, result.bottom),
        _ => PixelRect(
            result.left, result.bottom, result.right, result.bottom + 1),
      };
      if (band.left < 0 ||
          band.top < 0 ||
          band.right > image.width ||
          band.bottom > image.height ||
          !plain(band)) {
        stopped[edge] = true;
      } else {
        result = result.union(band);
      }
    }
  }
  return result;
}

import 'dart:isolate';
import 'dart:math' as math;

import 'ocr_types.dart';
import 'text_inpaint.dart';

typedef InpaintRegion = ({int block, List<PixelRect> lines});
typedef InpaintPage = Future<InpaintResult> Function(
    RgbaImage image, List<InpaintRegion> regions);

class InpaintResult {
  InpaintResult(this.image, this.erased);
  final RgbaImage image;
  final Set<int> erased;
}

/// One worker at a time bounds the extra full-page bitmap and scratch masks.
class PageInpainter {
  static Future<void> _tail = Future.value();

  static Future<InpaintResult> erase(
      RgbaImage image, List<InpaintRegion> regions,
      {Map<int, PixelRect> bounds = const {}}) {
    final pending = _tail.then((_) => _run(image, regions, bounds));
    _tail = pending.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return pending;
  }

  static Future<InpaintResult> _run(RgbaImage image,
          List<InpaintRegion> regions, Map<int, PixelRect> bounds) =>
      Isolate.run(() => eraseInpaintRegions(image, regions, bounds: bounds));
}

/// Mutates worker-owned pixels. No Flutter objects cross the isolate boundary.
InpaintResult eraseInpaintRegions(RgbaImage image, List<InpaintRegion> regions,
    {Map<int, PixelRect> bounds = const {}}) {
  final erased = <int>{};
  var windowBudget = 4 * 1000 * 1000;
  for (final region in regions.take(200)) {
    if (region.lines.isEmpty || region.lines.length > 100) continue;
    final masks = <TextMask>[];
    var accepted = true;
    for (final rect in region.lines) {
      final line = rect.clamp(image.width, image.height);
      if (line.width < 2 || line.height < 2 || line.area > 512 * 1024) {
        accepted = false;
        break;
      }
      if (!_simpleBackground(image, line)) {
        accepted = false;
        break;
      }
      final pad =
          math.max(4, (math.min(line.width, line.height) * 0.25).round());
      final windowArea = (math.min(image.width, line.width + pad * 2) *
              math.min(image.height, line.height + pad * 2))
          .toInt();
      if (windowArea > 1000 * 1000 || windowArea > windowBudget) {
        accepted = false;
        break;
      }
      // Charge attempted windows too; all masks of a block coexist until accepted.
      windowBudget -= windowArea;
      final mask = TextInpainter.computeMask(image, line);
      if (mask == null || mask.rw * mask.rh > 1000 * 1000) {
        accepted = false;
        break;
      }
      final safe = bounds[region.block];
      if (safe != null && !_inside(mask, safe)) {
        accepted = false;
        break;
      }
      masks.add(mask);
    }
    // A partial block would leave some original lines below the translation.
    if (!accepted) continue;
    for (final mask in masks) {
      TextInpainter.eraseWithMask(image, mask);
    }
    erased.add(region.block);
  }
  return InpaintResult(image, erased);
}

bool _inside(TextMask mask, PixelRect safe) {
  for (var i = 0; i < mask.mask.length; i++) {
    if (mask.mask[i] == 0) continue;
    final x = mask.left + i % mask.rw, y = mask.top + i ~/ mask.rw;
    if (x < safe.left || x >= safe.right || y < safe.top || y >= safe.bottom) {
      return false;
    }
  }
  return true;
}

bool _simpleBackground(RgbaImage image, PixelRect line) {
  final pad = math.max(4, (math.min(line.width, line.height) * 0.25).round());
  final left = (line.left - pad).clamp(0, image.width - 1);
  final top = (line.top - pad).clamp(0, image.height - 1);
  final right = (line.right + pad).clamp(1, image.width);
  final bottom = (line.bottom + pad).clamp(1, image.height);
  final samples = <int>[];
  void sample(int x, int y) {
    // A page-clipped border can run through the OCR rectangle, not background.
    if (x >= line.left && x < line.right && y >= line.top && y < line.bottom) {
      return;
    }
    final i = (y * image.width + x) * 4;
    if (image.pixels[i + 3] < 250) {
      samples.add(-1000);
    } else {
      samples.add((image.pixels[i] * 299 +
              image.pixels[i + 1] * 587 +
              image.pixels[i + 2] * 114) ~/
          1000);
    }
  }

  for (var x = left; x < right; x++) {
    sample(x, top);
    sample(x, bottom - 1);
  }
  for (var y = top + 1; y < bottom - 1; y++) {
    sample(left, y);
    sample(right - 1, y);
  }
  if (samples.length < 12) return false;
  samples.sort();
  final median = samples[samples.length ~/ 2];
  final outliers = samples.where((value) => (value - median).abs() > 48).length;
  // Lines entering/leaving the window and patterned backgrounds need a plate.
  return median >= 0 && outliers < math.max(3, samples.length * 0.005);
}

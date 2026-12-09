import 'dart:math' as math;

import 'ocr_types.dart';

/// Fits the connected DB component without inflating a slanted line's AABB.
TextRegion? fitTextRegion(List<PixelPoint> points, double confidence,
    int imageWidth, int imageHeight, double sx, double sy) {
  if (points.length < 3) return null;
  points = List.of(points);
  points.sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
  double cross(PixelPoint a, PixelPoint b, PixelPoint c) =>
      (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
  List<PixelPoint> half(Iterable<PixelPoint> input) {
    final result = <PixelPoint>[];
    for (final p in input) {
      while (result.length > 1 &&
          cross(result[result.length - 2], result.last, p) <= 0) {
        result.removeLast();
      }
      result.add(p);
    }
    return result;
  }

  final lower = half(points), upper = half(points.reversed);
  final hull = [
    ...lower.take(lower.length - 1),
    ...upper.take(upper.length - 1)
  ];
  if (hull.length < 3) return null;
  var bestArea = double.infinity;
  var bounds = (0.0, 0.0, 0.0, 0.0, 0.0);
  // Limit orientation probes, but always project the complete hull.
  final step = math.max(1, (hull.length / 128).ceil());
  for (var i = 0; i < hull.length; i += step) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    var angle = math.atan2(b.y - a.y, b.x - a.x);
    while (angle > math.pi / 4) {
      angle -= math.pi / 2;
    }
    while (angle < -math.pi / 4) {
      angle += math.pi / 2;
    }
    final c = math.cos(angle), s = math.sin(angle);
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (final p in hull) {
      final u = p.x * c + p.y * s, v = -p.x * s + p.y * c;
      left = math.min(left, u);
      right = math.max(right, u);
      top = math.min(top, v);
      bottom = math.max(bottom, v);
    }
    final area = (right - left) * (bottom - top);
    if (area < bestArea) {
      bestArea = area;
      bounds = (left, top, right, bottom, angle);
    }
  }
  var (left, top, right, bottom, angle) = bounds;
  final w = right - left, h = bottom - top;
  if (math.min(w, h) < 3) return null;
  final grow = w * h * 1.6 / (2 * (w + h));
  left -= grow;
  right += grow;
  top -= grow;
  bottom += grow;
  final c = math.cos(angle), s = math.sin(angle);
  PixelPoint point(double u, double v) =>
      PixelPoint((u * c - v * s) * sx, (u * s + v * c) * sy);
  final corners = [
    point(left, top),
    point(right, top),
    point(right, bottom),
    point(left, bottom)
  ];
  final rect = PixelRect(
          corners.map((p) => p.x).reduce(math.min).floor(),
          corners.map((p) => p.y).reduce(math.min).floor(),
          corners.map((p) => p.x).reduce(math.max).ceil(),
          corners.map((p) => p.y).reduce(math.max).ceil())
      .clamp(imageWidth, imageHeight);
  return TextRegion(rect, corners, confidence);
}

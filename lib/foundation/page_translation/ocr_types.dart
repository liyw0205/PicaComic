import 'dart:typed_data';
import 'dart:math' as math;

/// Decoded pixels, four bytes per pixel in R, G, B, A order.
class RgbaImage {
  RgbaImage(this.width, this.height, this.pixels)
      : assert(pixels.length == width * height * 4);

  final int width;
  final int height;
  final Uint8List pixels;
}

/// An axis-aligned rectangle in image pixels.
class PixelRect {
  const PixelRect(this.left, this.top, this.right, this.bottom);

  final int left;
  final int top;
  final int right;
  final int bottom;

  int get width => right - left;
  int get height => bottom - top;
  int get area => width * height;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  /// A column of vertical writing rather than a horizontal line.
  bool get isVertical => height >= width * 1.5;

  PixelRect union(PixelRect other) => PixelRect(
        left < other.left ? left : other.left,
        top < other.top ? top : other.top,
        right > other.right ? right : other.right,
        bottom > other.bottom ? bottom : other.bottom,
      );

  PixelRect clamp(int width, int height) => PixelRect(
        left.clamp(0, width),
        top.clamp(0, height),
        right.clamp(0, width),
        bottom.clamp(0, height),
      );

  /// This rectangle on a page stretched by [sx] and [sy].
  PixelRect scaled(double sx, double sy) => PixelRect(
        (left * sx).round(),
        (top * sy).round(),
        (right * sx).round(),
        (bottom * sy).round(),
      );

  List<int> toList() => [left, top, right, bottom];

  static PixelRect fromList(List<dynamic> values) => PixelRect(
        values[0] as int,
        values[1] as int,
        values[2] as int,
        values[3] as int,
      );

  @override
  String toString() => 'PixelRect($left, $top, $right, $bottom)';
}

class PixelPoint {
  const PixelPoint(this.x, this.y);
  final double x, y;
}

/// Clockwise corners of a detected line, before axis-aligned display bounds.
class TextRegion {
  const TextRegion(this.rect, this.corners, this.confidence);
  final PixelRect rect;
  final List<PixelPoint> corners;
  final double confidence;
  double get width => _distance(corners[0], corners[1]);
  double get height => _distance(corners[0], corners[3]);
  bool get vertical => height >= width * 1.5;
  double get angle =>
      math.atan2(corners[1].y - corners[0].y, corners[1].x - corners[0].x);
  static double _distance(PixelPoint a, PixelPoint b) =>
      math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));

  TextRegion shifted(int x, int y, int width, int height) => TextRegion(
      PixelRect(rect.left + x, rect.top + y, rect.right + x, rect.bottom + y)
          .clamp(width, height),
      [for (final p in corners) PixelPoint(p.x + x, p.y + y)],
      confidence);

  Map<String, dynamic> toJson() => {
        'rect': rect.toList(),
        'corners': [
          for (final p in corners) [p.x, p.y]
        ],
        'score': confidence,
      };

  static TextRegion fromJson(Map<dynamic, dynamic> json) => TextRegion(
        PixelRect.fromList(json['rect'] as List),
        [
          for (final p in json['corners'] as List)
            PixelPoint((p[0] as num).toDouble(), (p[1] as num).toDouble())
        ],
        (json['score'] as num).toDouble(),
      );
}

/// One recognized line (or vertical column) of text.
class TextLine {
  TextLine(this.rect, this.text, this.confidence, {this.region});

  final PixelRect rect;
  final String text;

  /// Mean probability of the recognized characters, 0 to 1.
  final double confidence;
  final TextRegion? region;
  bool get vertical => region?.vertical ?? rect.isVertical;
}

/// Lines that belong together, usually one speech bubble.
class TextBlock {
  TextBlock({
    required this.rect,
    required this.lines,
    required this.text,
    required this.vertical,
    required this.background,
    required this.foreground,
    this.layoutRect,
  });

  /// Bounds of all [lines].
  final PixelRect rect;

  /// In reading order.
  final List<TextLine> lines;

  final String text;

  final bool vertical;

  /// Colour around the lettering and of the lettering itself, as 0xRRGGBB.
  final int background;
  final int foreground;
  final PixelRect? layoutRect;
}

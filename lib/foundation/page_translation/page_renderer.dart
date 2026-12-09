import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'ocr_types.dart';
import 'translation_style.dart';
import 'page_inpaint.dart';

/// One block of a page with its translation: everything needed to draw the
/// translated page again without running OCR or a translation request.
class TranslatedBlock {
  TranslatedBlock({
    required this.rect,
    required this.lineRects,
    required this.original,
    required this.translation,
    required this.vertical,
    required this.background,
    required this.foreground,
    this.layoutRect,
    this.confidences = const [],
    this.regions = const [],
  });

  final PixelRect rect;
  final List<PixelRect> lineRects;
  final String original;
  final String translation;
  final bool vertical;
  final PixelRect? layoutRect;
  final List<double> confidences;
  final List<TextRegion> regions;

  /// 0xRRGGBB.
  final int background;
  final int foreground;

  Map<String, dynamic> toJson() => {
        'rect': rect.toList(),
        'lines': [for (var line in lineRects) line.toList()],
        'original': original,
        'translation': translation,
        'vertical': vertical,
        'background': background,
        'foreground': foreground,
        if (layoutRect != null) 'layout': layoutRect!.toList(),
        if (confidences.isNotEmpty) 'confidence': confidences,
        if (regions.isNotEmpty)
          'regions': [for (final r in regions) r.toJson()],
      };

  static TranslatedBlock fromJson(Map<dynamic, dynamic> json) =>
      TranslatedBlock(
        rect: PixelRect.fromList(json['rect'] as List),
        lineRects: [
          for (var line in json['lines'] as List)
            PixelRect.fromList(line as List),
        ],
        original: json['original'] as String,
        translation: json['translation'] as String,
        vertical: json['vertical'] as bool,
        background: json['background'] as int,
        foreground: json['foreground'] as int,
        layoutRect: json['layout'] == null
            ? null
            : PixelRect.fromList(json['layout'] as List),
        confidences: [
          for (final value in json['confidence'] as List? ?? const [])
            (value as num).toDouble(),
        ],
        regions: [
          for (final r in json['regions'] as List? ?? const [])
            TextRegion.fromJson(r as Map)
        ],
      );
}

/// A page decoded for OCR and drawing. Call [dispose] when done.
class DecodedPage {
  DecodedPage(this.image, this.rgba);

  final ui.Image image;
  final RgbaImage rgba;

  void dispose() => image.dispose();
}

/// Largest page worked on, in pixels. Bigger ones (long strips) are scaled
/// down first: OCR and drawing both hold the whole page in memory.
const _maxPixels = 10 * 1000 * 1000;
const _maxSide = 6000;

/// Size [width] x [height] is worked on at.
(int, int) workingSize(int width, int height) {
  var scale = 1.0;
  if (width * height > _maxPixels) {
    scale = math.sqrt(_maxPixels / (width * height));
  }
  if (math.max(width, height) * scale > _maxSide) {
    scale = _maxSide / math.max(width, height);
  }
  if (scale >= 1.0) return (width, height);
  return (
    math.max(1, (width * scale).round()),
    math.max(1, (height * scale).round()),
  );
}

Future<DecodedPage> decodePage(Uint8List bytes) async {
  var buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  var descriptor = await ui.ImageDescriptor.encoded(buffer);
  ui.Codec? codec;
  try {
    var (w, h) = workingSize(descriptor.width, descriptor.height);
    codec = await descriptor.instantiateCodec(targetWidth: w, targetHeight: h);
    var image = (await codec.getNextFrame()).image;
    var data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) {
      image.dispose();
      throw Exception('cannot read the pixels of this image');
    }
    return DecodedPage(
        image, RgbaImage(image.width, image.height, data.buffer.asUint8List()));
  } finally {
    codec?.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

/// Where and how large one block's translation is drawn.
class BlockLayout {
  BlockLayout(this.plate, this.painter, {this.fits = true});

  /// The area covered with the bubble colour.
  final ui.Rect plate;

  /// Laid out, to be painted centred in [plate].
  final TextPainter painter;
  final bool fits;
}

/// Fits [block]'s translation into its area on a page of [pageSize]: the
/// largest readable type that fits. Overflow never enlarges the safe region.
BlockLayout layoutBlock(TranslatedBlock block, ui.Size pageSize,
    {TranslationStyle style = const TranslationStyle()}) {
  final region = block.layoutRect ?? block.rect;
  var rect = ui.Rect.fromLTRB(region.left.toDouble(), region.top.toDouble(),
      region.right.toDouble(), region.bottom.toDouble());
  var page = ui.Offset.zero & pageSize;
  var plate = rect.intersect(page);
  var padding = math.max(2.0, plate.shortestSide * 0.05);
  var maxWidth = math.max(8.0, plate.width - padding * 2);

  // The original lettering's size: the thickness of its lines.
  var thickness = block.lineRects.isEmpty
      ? rect.shortestSide
      : block.lineRects
              .map((line) => block.vertical ? line.width : line.height)
              .reduce((a, b) => a + b) /
          block.lineRects.length;
  var largest = (thickness * 0.85).clamp(10.0, 72.0) * style.scale;
  final smallest = 9.0 * style.scale;

  TextPainter paint(double size) {
    return TextPainter(
      text: TextSpan(
        text: block.translation,
        style: TextStyle(
          color: ui.Color(0xFF000000 |
              switch (style.plate) {
                TranslationPlate.sampled => block.foreground,
                TranslationPlate.white => 0,
                TranslationPlate.black => 0xffffff,
              }),
          fontFamily: style.fontFamily,
          fontFamilyFallback: const ['sans-serif', 'Noto Sans CJK SC'],
          fontSize: size,
          height: 1.2,
          fontWeight: FontWeight.w500,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth);
  }

  bool fits(TextPainter painter) =>
      painter.height <= plate.height - padding * 2 &&
      painter.width <= maxWidth + 0.5;

  var low = smallest, high = largest;
  var best = paint(low);
  if (fits(best)) {
    for (var i = 0; i < 7 && high - low > 0.5; i++) {
      var mid = (low + high) / 2;
      var candidate = paint(mid);
      if (fits(candidate)) {
        best.dispose();
        best = candidate;
        low = mid;
      } else {
        candidate.dispose();
        high = mid;
      }
    }
    var top = paint(largest);
    if (fits(top)) {
      best.dispose();
      best = top;
    } else {
      top.dispose();
    }
  }
  return BlockLayout(plate, best, fits: fits(best));
}

/// Protected mode draws only safely erased blocks. Explicit legacy modes can
/// use a plate, but no mode enlarges an overflowing layout.
void paintTranslatedBlocks(ui.Canvas canvas, ui.Size size,
    List<TranslatedBlock> blocks, TranslationStyle style,
    {Set<int> erased = const {}}) {
  for (var index = 0; index < blocks.length; index++) {
    final block = blocks[index];
    if (block.translation.trim().isEmpty) continue;
    final clean = erased.contains(index);
    if (style.removal == TranslationRemoval.artwork && !clean) continue;
    var layout = layoutBlock(block, size,
        style: clean ? style.copyWith(plate: TranslationPlate.sampled) : style);
    var plate = layout.plate;
    if (!layout.fits) {
      layout.painter.dispose();
      continue;
    }
    if (!clean) {
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(plate,
            ui.Radius.circular(style.rounded ? plate.shortestSide * 0.12 : 0)),
        ui.Paint()
          ..color = ui.Color(0xFF000000 |
              switch (style.plate) {
                TranslationPlate.sampled => block.background,
                TranslationPlate.white => 0xffffff,
                TranslationPlate.black => 0,
              }),
      );
    }
    final offset = ui.Offset(
      plate.left + (plate.width - layout.painter.width) / 2,
      plate.top + (plate.height - layout.painter.height) / 2,
    );
    canvas.save();
    canvas.clipRect(plate);
    if (clean) {
      final text = layout.painter.text! as TextSpan;
      final foreground = block.foreground;
      final luminance = ((foreground >> 16) & 255) * 299 +
          ((foreground >> 8) & 255) * 587 +
          (foreground & 255) * 114;
      final outline = TextPainter(
          text: TextSpan(
              text: text.text,
              style: text.style!.copyWith(
                  foreground: ui.Paint()
                    ..style = ui.PaintingStyle.stroke
                    ..strokeWidth = math.max(1, text.style!.fontSize! * 0.08)
                    ..strokeJoin = ui.StrokeJoin.round
                    ..color = luminance < 128000
                        ? const ui.Color(0xddffffff)
                        : const ui.Color(0xdd000000))),
          textAlign: layout.painter.textAlign,
          textDirection: layout.painter.textDirection)
        ..layout(maxWidth: layout.painter.width);
      outline.paint(canvas, offset);
      outline.dispose();
    }
    layout.painter.paint(canvas, offset);
    canvas.restore();
    layout.painter.dispose();
  }
}

Future<Uint8List> renderTranslatedPage(
    ui.Image base, List<TranslatedBlock> blocks,
    {TranslationStyle style = const TranslationStyle(),
    RgbaImage? pixels,
    InpaintPage? inpaint}) async {
  ui.Image? cleaned;
  var erased = <int>{};
  final eligible = <int>{};
  final size = ui.Size(base.width.toDouble(), base.height.toDouble());
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block.translation.trim().isEmpty) continue;
    final layout = layoutBlock(block, size, style: style);
    try {
      if (!layout.fits) continue;
      if (style.removal == TranslationRemoval.artwork &&
          (block.confidences.any((value) => value < .6 || !value.isFinite) ||
              blocks.indexed.any((other) =>
                  other.$1 != i &&
                  layout.plate.overlaps(ui.Rect.fromLTRB(
                      (other.$2.layoutRect ?? other.$2.rect).left.toDouble(),
                      (other.$2.layoutRect ?? other.$2.rect).top.toDouble(),
                      (other.$2.layoutRect ?? other.$2.rect).right.toDouble(),
                      (other.$2.layoutRect ?? other.$2.rect)
                          .bottom
                          .toDouble()))))) {
        continue;
      }
      eligible.add(i);
    } finally {
      layout.painter.dispose();
    }
  }
  if (style.removal != TranslationRemoval.plate &&
      pixels != null &&
      eligible.isNotEmpty) {
    try {
      final regions = <InpaintRegion>[
        for (var i = 0; i < blocks.length; i++)
          if (eligible.contains(i))
            (
              block: i,
              lines: blocks[i].lineRects.isEmpty
                  ? [blocks[i].rect]
                  : blocks[i].lineRects
            )
      ];
      final result = inpaint != null
          ? await inpaint(pixels, regions)
          : await PageInpainter.erase(pixels, regions,
              bounds: style.removal == TranslationRemoval.artwork
                  ? {
                      for (final i in eligible)
                        i: blocks[i].layoutRect ?? blocks[i].rect
                    }
                  : const {});
      final removed = result.erased.intersection(eligible);
      if (removed.isNotEmpty) {
        cleaned = await _imageFromPixels(result.image);
        erased = removed;
      }
    } catch (_) {
      // Local removal is optional; the untouched base supports plate fallback.
    }
  }
  try {
    try {
      return await _renderPage(cleaned ?? base, blocks, style, erased);
    } catch (_) {
      if (cleaned == null) rethrow;
      return await _renderPage(base, blocks, style, const {});
    }
  } finally {
    cleaned?.dispose();
  }
}

Future<ui.Image> _imageFromPixels(RgbaImage pixels) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels.pixels);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = ui.ImageDescriptor.raw(buffer,
        width: pixels.width,
        height: pixels.height,
        pixelFormat: ui.PixelFormat.rgba8888);
    codec = await descriptor.instantiateCodec();
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

Future<Uint8List> _renderPage(ui.Image base, List<TranslatedBlock> blocks,
    TranslationStyle style, Set<int> erased) async {
  var size = ui.Size(base.width.toDouble(), base.height.toDouble());
  var recorder = ui.PictureRecorder();
  var canvas = ui.Canvas(recorder, ui.Offset.zero & size);
  canvas.drawImage(base, ui.Offset.zero, ui.Paint());
  paintTranslatedBlocks(canvas, size, blocks, style, erased: erased);
  var picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(base.width, base.height);
    var data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw Exception('cannot encode the translated page');
    return data.buffer.asUint8List();
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

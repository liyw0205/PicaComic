import 'dart:convert';

enum TranslationFont { system, sans, serif }

enum TranslationPlate { sampled, white, black }

class TranslationStyle {
  const TranslationStyle({
    this.font = TranslationFont.system,
    this.scale = 1,
    this.plate = TranslationPlate.sampled,
    this.rounded = true,
  });

  final TranslationFont font;
  final double scale;
  final TranslationPlate plate;
  final bool rounded;

  String? get fontFamily => switch (font) {
        TranslationFont.system => null,
        TranslationFont.sans => 'sans-serif',
        TranslationFont.serif => 'serif',
      };

  String encode() => jsonEncode({
        'font': font.name,
        'scale': scale,
        'plate': plate.name,
        'rounded': rounded,
      });

  static TranslationStyle decode(String raw) {
    if (raw.isEmpty) return const TranslationStyle();
    try {
      final data = jsonDecode(raw);
      if (data is! Map ||
          data['scale'] is! num ||
          !(data['scale'] as num).isFinite ||
          data['scale'] < 0.75 ||
          data['scale'] > 1.5 ||
          data['rounded'] is! bool) {
        throw const FormatException('Invalid translation display style');
      }
      return TranslationStyle(
          font: TranslationFont.values.byName(data['font']),
          scale: (data['scale'] as num).toDouble(),
          plate: TranslationPlate.values.byName(data['plate']),
          rounded: data['rounded']);
    } catch (_) {
      throw const FormatException('Invalid translation display style');
    }
  }

  TranslationStyle copyWith({
    TranslationFont? font,
    double? scale,
    TranslationPlate? plate,
    bool? rounded,
  }) =>
      TranslationStyle(
          font: font ?? this.font,
          scale: scale ?? this.scale,
          plate: plate ?? this.plate,
          rounded: rounded ?? this.rounded);

  @override
  bool operator ==(Object other) =>
      other is TranslationStyle &&
      font == other.font &&
      scale == other.scale &&
      plate == other.plate &&
      rounded == other.rounded;

  @override
  int get hashCode => Object.hash(font, scale, plate, rounded);
}

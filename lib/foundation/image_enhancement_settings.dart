import 'dart:convert';

class ImageEnhancementSettings {
  const ImageEnhancementSettings({
    this.enabled = false,
    this.sharpness = 25,
    this.clarity = 0,
    this.contrast = 0,
    this.vibrance = 0,
  });

  static const index = 98;
  final bool enabled;
  final int sharpness;
  final int clarity;
  final int contrast;
  final int vibrance;

  bool get hasEffect =>
      enabled && (sharpness + clarity + contrast + vibrance > 0);

  ImageEnhancementSettings copyWith({
    bool? enabled,
    int? sharpness,
    int? clarity,
    int? contrast,
    int? vibrance,
  }) =>
      ImageEnhancementSettings(
        enabled: enabled ?? this.enabled,
        sharpness: sharpness ?? this.sharpness,
        clarity: clarity ?? this.clarity,
        contrast: contrast ?? this.contrast,
        vibrance: vibrance ?? this.vibrance,
      );

  String encode() => jsonEncode({
        'version': 1,
        'enabled': enabled,
        'sharpness': sharpness,
        'clarity': clarity,
        'contrast': contrast,
        'vibrance': vibrance,
      });

  static ImageEnhancementSettings decode(String raw) {
    if (raw.isEmpty) return const ImageEnhancementSettings();
    final data = jsonDecode(raw);
    const effects = ['sharpness', 'clarity', 'contrast', 'vibrance'];
    if (data is! Map ||
        data['version'] != 1 ||
        data['enabled'] is! bool ||
        effects.any(
            (key) => data[key] is! int || data[key] < 0 || data[key] > 100)) {
      throw const FormatException('Invalid image enhancement settings');
    }
    return ImageEnhancementSettings(
      enabled: data['enabled'],
      sharpness: data['sharpness'],
      clarity: data['clarity'],
      contrast: data['contrast'],
      vibrance: data['vibrance'],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ImageEnhancementSettings &&
      enabled == other.enabled &&
      sharpness == other.sharpness &&
      clarity == other.clarity &&
      contrast == other.contrast &&
      vibrance == other.vibrance;

  @override
  int get hashCode =>
      Object.hash(enabled, sharpness, clarity, contrast, vibrance);
}

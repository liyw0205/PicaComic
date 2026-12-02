import 'dart:convert';

class ReadProgressFilterSettings {
  const ReadProgressFilterSettings(
      {this.enabled = false, this.threshold = 100});

  static const index = 100;
  final bool enabled;
  final int threshold;

  ReadProgressFilterSettings copyWith({bool? enabled, int? threshold}) =>
      ReadProgressFilterSettings(
          enabled: enabled ?? this.enabled,
          threshold: threshold ?? this.threshold);

  String encode() =>
      jsonEncode({'version': 1, 'enabled': enabled, 'threshold': threshold});

  static ReadProgressFilterSettings decode(String raw) {
    if (raw.isEmpty) return const ReadProgressFilterSettings();
    final data = jsonDecode(raw);
    if (data is! Map ||
        data['version'] != 1 ||
        data['enabled'] is! bool ||
        data['threshold'] is! int ||
        data['threshold'] < 1 ||
        data['threshold'] > 100) {
      throw const FormatException('Invalid read progress filter settings');
    }
    return ReadProgressFilterSettings(
        enabled: data['enabled'], threshold: data['threshold']);
  }
}

import 'dart:convert';
import 'image_enhancement_settings.dart';

/// Only presentation and input preferences can be overridden for a book.
class ReaderSettingsData {
  static const index = 95;
  static const firstPageIndex = 96;
  static const statusIndex = 97;
  static const indices = {
    0,
    4,
    7,
    9,
    14,
    18,
    28,
    33,
    40,
    41,
    43,
    49,
    55,
    57,
    70,
    76,
    81,
    firstPageIndex,
    statusIndex,
    ImageEnhancementSettings.index,
  };

  static String identity(String source, String book) =>
      jsonEncode([source, book]);

  static bool valid(int index, String value) {
    if (index == ImageEnhancementSettings.index) {
      try {
        ImageEnhancementSettings.decode(value);
        return true;
      } on FormatException {
        return false;
      }
    }
    final number = int.tryParse(value);
    if (number == null || number.toString() != value) return false;
    return switch (index) {
      9 => number >= 1 && number <= 6,
      28 => const {'0', '1', '2', '3', '4', '5', '10', '15'}.contains(value),
      33 => number >= 1 && number <= 60,
      40 => number >= 0 && number <= 50,
      41 || 76 => number >= 0 && number <= 2,
      _ => indices.contains(index) && (number == 0 || number == 1),
    };
  }

  static Map<String, Map<String, String>> decode(String raw) {
    if (raw.isEmpty) return {};
    final data = jsonDecode(raw);
    if (data is! Map || data['version'] != 1 || data['books'] is! Map) {
      throw const FormatException('Invalid book reader settings');
    }
    final result = <String, Map<String, String>>{};
    for (final entry in (data['books'] as Map).entries) {
      if (entry.key is! String || entry.value is! Map) {
        throw const FormatException('Invalid reader setting identity');
      }
      final key = jsonDecode(entry.key as String);
      if (key is! List ||
          key.length != 2 ||
          key.any((part) => part is! String || part.isEmpty) ||
          jsonEncode(key) != entry.key) {
        throw const FormatException('Invalid reader setting identity');
      }
      final values = <String, String>{};
      for (final item in (entry.value as Map).entries) {
        final setting = item.key is String ? int.tryParse(item.key) : null;
        if (setting == null ||
            item.key != setting.toString() ||
            item.value is! String ||
            !valid(setting, item.value)) {
          throw const FormatException('Invalid reader setting value');
        }
        values[item.key as String] = item.value as String;
      }
      if (values.isNotEmpty) result[entry.key as String] = values;
    }
    return result;
  }

  static String encode(Map<String, Map<String, String>> books) =>
      books.isEmpty ? '' : jsonEncode({'version': 1, 'books': books});
}

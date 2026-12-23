import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';

/// Localized display names for Iwara tags.
///
/// Dictionary data comes from FoxSensei001/LoveIwara (MIT), which ships an
/// AI-translated four-language mapping (`zh-CN`, `zh-TW`, `ja`, `en`) for the
/// full Iwara tag catalogue. Without it, tags only show raw ids such as
/// `mother`; the app cannot translate them on its own because Iwara's API
/// exposes no localized names and its search/UI language parameters have no
/// effect on results.
class IwaraTagLocalization {
  IwaraTagLocalization._();

  static Map<String, String>? _names;

  static Future<void> ensureLoaded() async {
    if (_names != null) return;
    try {
      final raw = await rootBundle
          .loadString('assets/data/iwara_tags_min.json');
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['tags'] is! Map) {
        Log.warning('Iwara', 'Tag dictionary asset has unexpected shape');
        _names = const {};
        return;
      }
      final localeKey = _localeKey();
      final tags = decoded['tags'] as Map;
      _names = {
        for (final entry in tags.entries)
          if (entry.key is String && entry.value is Map)
            entry.key as String: _nameFor(entry.value as Map, localeKey),
      }..removeWhere((_, value) => value.isEmpty);
    } catch (error) {
      Log.warning(
          'Iwara', 'Tag dictionary load failed: ${error.runtimeType}');
      _names = const {};
    }
  }

  static String _localeKey() {
    final code = App.locale.languageCode;
    if (code == 'zh') {
      return App.locale.countryCode == 'TW' || App.locale.countryCode == 'HK'
          ? 'zh-TW'
          : 'zh-CN';
    }
    if (code == 'ja') return 'ja';
    return 'en';
  }

  static String _nameFor(Map value, String localeKey) {
    final names = value['n'];
    if (names is Map) {
      final localized = names[localeKey];
      if (localized is String && localized.trim().isNotEmpty) {
        return localized.trim();
      }
    }
    return '';
  }

  /// Localized display name, or the raw id when no translation exists.
  static String? displayName(String id) => _names?[id];

  static String label(String id) => displayName(id) ?? id.replaceAll('_', ' ');
}

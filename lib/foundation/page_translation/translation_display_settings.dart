import 'package:flutter/foundation.dart';

import '../../base.dart';
import '../data_maintenance.dart';
import 'translation_style.dart';

class TranslationDisplaySettings extends ChangeNotifier {
  static final instance = TranslationDisplaySettings();
  static const index = 93;

  TranslationStyle get style {
    try {
      return TranslationStyle.decode(appdata.settings[index]);
    } on FormatException {
      return const TranslationStyle();
    }
  }

  Future<void> save(TranslationStyle value) => DataMaintenance.run(() async {
        final raw = value.encode();
        TranslationStyle.decode(raw);
        final previous = appdata.settings[index];
        if (raw == previous) return;
        appdata.settings[index] = raw;
        try {
          await appdata.updateSettings(false);
        } catch (_) {
          appdata.settings[index] = previous;
          rethrow;
        }
        notifyListeners();
      });
}

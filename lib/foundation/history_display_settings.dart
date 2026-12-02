import 'package:flutter/foundation.dart';

import '../base.dart';
import 'data_maintenance.dart';
import 'reader_settings.dart';

enum HistoryDisplayStyle { cover, text }

class HistoryDisplaySettings {
  const HistoryDisplaySettings._();
  static const instance = HistoryDisplaySettings._();
  static const index = 99;

  HistoryDisplayStyle get style =>
      appdata.settings.elementAtOrNull(index) == '1'
          ? HistoryDisplayStyle.text
          : HistoryDisplayStyle.cover;

  // Appdata uses this notifier for saved settings and settled restores.
  Listenable get changes => ReaderSettings.instance;

  Future<void> save(HistoryDisplayStyle style) => DataMaintenance.run(() async {
        final data = appdata;
        final previous = data.settings[index];
        final next = style.index.toString();
        if (previous == next) return;
        data.settings[index] = next;
        try {
          await data.updateSettings(false);
        } catch (_) {
          data.settings[index] = previous;
          rethrow;
        }
      });
}

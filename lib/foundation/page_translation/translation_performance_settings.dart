import '../../base.dart';
import '../data_maintenance.dart';
import 'translation_requests.dart';

class TranslationPerformanceSettings {
  static final instance = TranslationPerformanceSettings();
  static const index = 94;

  int get concurrency => appdata.settings.elementAtOrNull(index) == '2' ? 2 : 1;

  void apply() => TranslationRequests.instance.concurrency = concurrency;

  Future<void> save(int value) => DataMaintenance.run(() async {
        if (value != 1 && value != 2) throw ArgumentError.value(value);
        final previous = appdata.settings[index];
        appdata.settings[index] = value.toString();
        try {
          await appdata.updateSettings(false);
        } catch (_) {
          appdata.settings[index] = previous;
          rethrow;
        }
        apply();
      });
}

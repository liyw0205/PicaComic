import '../../base.dart';
import '../data_maintenance.dart';

class CommentSnapshotSettings {
  static const index = 101;
  static int _generation = 0;
  static int get generation => _generation;
  static Object get owner => appdata.settings;
  static bool get enabled => appdata.settings.elementAtOrNull(index) == '1';

  static Future<void> save(bool value) => DataMaintenance.run(() async {
        final previous = appdata.settings[index];
        final next = value ? '1' : '0';
        if (previous == next) return;
        _generation++;
        appdata.settings[index] = next;
        try {
          await appdata.updateSettings(false);
        } catch (_) {
          _generation++;
          appdata.settings[index] = previous;
          rethrow;
        }
      }, operationName: 'comment-snapshot-setting');
}

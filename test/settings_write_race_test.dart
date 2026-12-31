import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';

/// A cold start can overlap with the previous process that is still finishing
/// its own settings write. Both writers target the same `settings` file, so a
/// shared temporary file name lets one rename or delete the other's pending
/// file. That is what made startup report a failure that only went away after
/// pressing 重试.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final root = Directory.systemTemp.createTempSync('pica-settings-race-');
  App.dataPath = root.path;
  final settingsFile = File('${root.path}/settings');

  void clearFiles() {
    for (final entity in root.listSync()) {
      try {
        entity.deleteSync(recursive: true);
      } catch (_) {
        // Ignore races with the code under test.
      }
    }
  }

  tearDown(clearFiles);
  tearDownAll(() => root.deleteSync(recursive: true));

  test('overlapping settings writes from separate instances both succeed',
      () async {
    final first = Appdata();
    final second = Appdata();
    first.settings[0] = 'first';
    second.settings[0] = 'second';

    await Future.wait([
      first.updateSettings(false),
      second.updateSettings(false),
      first.updateSettings(false),
      second.updateSettings(false),
    ]);

    expect(settingsFile.existsSync(), isTrue);
    final decoded = jsonDecode(await settingsFile.readAsString());
    expect(decoded, isA<List<dynamic>>());
    // Either snapshot wins, but the file must stay complete and parseable.
    expect((decoded as List<dynamic>)[0], anyOf('first', 'second'));

    // No temporary file may survive a completed write.
    expect(
      root.listSync().whereType<File>().where((f) => f.path.contains('.tmp')),
      isEmpty,
    );
  });

  test('settings stay readable when a write is interrupted midway', () async {
    final writer = Appdata();
    writer.settings[0] = 'saved';
    await writer.updateSettings(false);
    final before = await settingsFile.readAsString();

    // Remove the temporary file while the rename is pending, which is what a
    // competing writer used to do. The next write must still land cleanly.
    writer.settings[0] = 'after';
    final pending = writer.updateSettings(false);
    for (final file in root.listSync().whereType<File>()) {
      if (file.path.endsWith('.tmp') || file.path.contains('.tmp.')) {
        file.deleteSync();
      }
    }
    await pending;

    final after = await settingsFile.readAsString();
    expect(jsonDecode(after), isA<List<dynamic>>());
    // The write recovered on its own instead of surfacing a startup error.
    expect((jsonDecode(after) as List<dynamic>)[0], 'after');
    expect(before, isNotEmpty);
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/startup.dart';
import 'package:pica_comic/tools/io_tools.dart';

class _SettingsProbe extends Appdata {
  int saves = 0;

  @override
  Future<void> updateSettings([bool syncData = true]) async {
    saves++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Appdata previous;
  late _SettingsProbe settings;
  late Directory root;

  setUp(() async {
    previous = appdata;
    settings = _SettingsProbe();
    appdata = settings;
    root = await Directory.systemTemp.createTemp('pica-download-location-');
  });

  tearDown(() async {
    appdata = previous;
    await root.delete(recursive: true);
  });

  test('missing custom download root is preserved without saving a fallback',
      () async {
    final selected = '${root.path}/temporarily-unavailable';
    settings.settings[22] = selected;
    await checkDownloadPath();
    expect(settings.settings[22], selected);
    expect(settings.saves, 0);
    expect(await Directory(selected).exists(), isFalse);
  });

  test('default and existing download locations are not rewritten', () async {
    settings.settings[22] = '';
    await checkDownloadPath();
    expect(settings.settings[22], '');
    settings.settings[22] = root.path;
    final database = File('${root.path}/download.db');
    await database.writeAsString('existing download records');
    await checkDownloadPath();
    expect(settings.settings[22], root.path);
    expect(await database.readAsString(), 'existing download records');
    expect(settings.saves, 0);
  });

  test('startup retry reopens the same location after storage returns',
      () async {
    final selected = Directory('${root.path}/selected');
    final unavailable = '${root.path}/unmounted';
    await selected.create();
    await File('${selected.path}/download.db').writeAsString('saved records');
    settings.settings[22] = selected.path;
    await selected.rename(unavailable);
    String? opened;
    final startup = StartupCoordinator([
      const StartupStep('download location', checkDownloadPath),
      StartupStep('downloads', () async {
        opened =
            await File('${settings.settings[22]}/download.db').readAsString();
      })
    ]);
    expect((await startup.run()).ready, isFalse);
    expect(settings.settings[22], selected.path);
    expect(
        await File('$unavailable/download.db').readAsString(), 'saved records');
    await Directory(unavailable).rename(selected.path);
    expect((await startup.run()).ready, isTrue);
    expect(opened, 'saved records');
    expect(settings.saves, 0);
  });
}

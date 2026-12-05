import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/interface_font_manager.dart';
import 'package:pica_comic/foundation/interface_font_settings.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Uint8List realFont;
  final manager = InterfaceFontManager.instance;
  late Appdata previousData;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('interface-font-persistence-');
    App.dataPath = root.path;
    realFont = await File('fonts/NotoSansSC-Regular.ttf').readAsBytes();
  });

  tearDownAll(() => root.delete(recursive: true));

  setUp(() async {
    previousData = appdata;
    appdata = Appdata();
    SharedPreferences.setMockInitialValues({});
    await manager.restore();
  });

  tearDown(() async {
    appdata = previousData;
    await for (final entry in root.list()) {
      await entry.delete(recursive: true);
    }
  });

  test('real font loads, selection persists, and a fresh manager restores it',
      () async {
    final translationStyle = appdata.settings[93];
    final candidate = await manager.prepareImport('NotoSansSC.ttf', realFont);
    final installed = await manager.installAndSelect(candidate);
    expect(appdata.settings[interfaceFontSettingIndex], installed.id);
    expect(TranslationStyle.decode(appdata.settings[93]),
        TranslationStyle.decode(translationStyle));

    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    final restarted = InterfaceFontManager.forTesting(
      dataPath: root.path,
      selectedFontId: () => appdata.settings[interfaceFontSettingIndex],
      saveSelection: (id) async {},
    );
    await restarted.restore();
    expect(restarted.activeFontFamily, installed.family);
    expect(restarted.activeFontName, installed.name);
    restarted.dispose();

    await manager.select('');
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(appdata.settings[interfaceFontSettingIndex], '');
    expect(manager.activeFontFamily, isNull);
    expect(await File(installed.path).exists(), isTrue);
  });

  test('real settings write failure rolls back memory and the imported file',
      () async {
    final candidate = await manager.prepareImport('NotoSansSC.ttf', realFont);
    final blockedSettings = Directory('${root.path}/settings');
    await blockedSettings.create();
    var notifications = 0;
    void changed() => notifications++;
    manager.addListener(changed);
    try {
      await expectLater(manager.installAndSelect(candidate),
          throwsA(isA<FileSystemException>()));
      expect(appdata.settings[interfaceFontSettingIndex], '');
      expect(manager.activeFontFamily, isNull);
      expect(notifications, 0);
      expect(await manager.listFonts(), isEmpty);
    } finally {
      manager.removeListener(changed);
    }
  });

  test('backup and sync do not export or overwrite a local font reference',
      () async {
    appdata.settings[interfaceFontSettingIndex] = 'a' * 64;
    final export = appdata.toJson();
    expect((export['settings'] as List)[interfaceFontSettingIndex], '');
    expect(
        (appdata.toJson(includeSensitive: true)['settings']
            as List)[interfaceFontSettingIndex],
        '');

    final incoming = Appdata().toJson();
    (incoming['settings'] as List)[interfaceFontSettingIndex] = 'b' * 64;
    await appdata.readDataFromJson(incoming,
        importHistory: false, persist: false);
    expect(appdata.settings[interfaceFontSettingIndex], 'a' * 64);
  });

  testWidgets('real imported font renders glyphs instead of a blank preview',
      (tester) async {
    final candidate = await tester
        .runAsync(() => manager.prepareImport('NotoSansSC.ttf', realFont));
    final boundaryKey = GlobalKey();
    Future<Uint8List> pixels(String? family) async {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
            child: RepaintBoundary(
          key: boundaryKey,
          child: SizedBox(
              width: 300,
              height: 60,
              child: ColoredBox(
                color: Colors.white,
                child: Text('字体预览 Aa 012345',
                    style: TextStyle(
                        fontFamily: family, fontSize: 24, color: Colors.black)),
              )),
        )),
      ));
      await tester.pumpAndSettle();
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      }))!;
    }

    final baseline = await pixels(null);
    final imported = await pixels(candidate!.previewFamily);
    expect(sha256.convert(imported), isNot(sha256.convert(baseline)));
    expect(imported.where((byte) => byte != 255).length, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  test('clear-data removes private font files and restores the default runtime',
      () async {
    final candidate = await manager.prepareImport('NotoSansSC.ttf', realFont);
    await manager.installAndSelect(candidate);
    await DataMaintenance.run(() async {
      await manager.clearLocalFiles();
      appdata = Appdata();
    });
    expect(await manager.listFonts(), isEmpty);
    expect(manager.activeFontFamily, isNull);
    expect(manager.selectedFontId, '');
  });
}

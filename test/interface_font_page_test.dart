import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/interface_font_manager.dart';
import 'package:pica_comic/pages/settings/interface_font_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'fixtures/interface_font_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File sourceFont;
  late InterfaceFontManager manager;
  var selectedId = '';
  var failSave = false;

  final bytes = interfaceFontFixture();

  setUpAll(() async {
    final translations =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = {
      for (final locale in translations.entries)
        locale.key as String: Map<String, String>.from(locale.value as Map),
    };
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('interface-font-page-');
    sourceFont = File('${root.path}/Custom.ttf');
    await sourceFont.writeAsBytes(bytes);
    selectedId = '';
    failSave = false;
    appdata.settings[50] = 'cn';
    manager = InterfaceFontManager.forTesting(
      dataPath: root.path,
      selectedFontId: () => selectedId,
      saveSelection: (id) async {
        if (failSave) throw const FileSystemException('settings unavailable');
        selectedId = id;
      },
      fontLoader: (family, bytes) async {},
    );
  });

  tearDown(() async {
    manager.dispose();
    await root.delete(recursive: true);
  });

  Future<void> pumpAsyncWork(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 500; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
      }
    });
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> pumpPage(WidgetTester tester,
      {InterfaceFontPicker? picker, double textScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: InterfaceFontPage(
          manager: manager,
          filePicker: picker ?? () async => XFile(sourceFont.path)),
    ));
    await pumpAsyncWork(tester);
  }

  testWidgets('canceling import preview leaves selection and files unchanged',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.add));
    await pumpAsyncWork(tester);

    expect(find.text('导入并预览'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();

    expect(selectedId, '');
    expect(manager.activeFontFamily, isNull);
    expect(await tester.runAsync(manager.listFonts), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmed import persists and activates the chosen font',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.add));
    await pumpAsyncWork(tester);
    await tester.tap(find.text('导入并应用'));
    await pumpAsyncWork(tester);

    expect(selectedId, isNotEmpty);
    expect(
        manager.activeFontFamily, InterfaceFontManager.familyFor(selectedId));
    expect((await tester.runAsync(manager.listFonts))!.single.id, selectedId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid files and failed saves leave the system font selected',
      (tester) async {
    await tester
        .runAsync(() => sourceFont.writeAsBytes(List<int>.filled(12, 0)));
    await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.add));
    await pumpAsyncWork(tester);
    expect(find.text('字体文件无效'), findsOneWidget);
    expect(selectedId, '');

    await tester.runAsync(() => sourceFont.writeAsBytes(bytes));
    await tester.tap(find.byIcon(Icons.add));
    await pumpAsyncWork(tester);
    failSave = true;
    await tester.tap(find.text('导入并应用'));
    await pumpAsyncWork(tester);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('字体保存失败，当前字体未改变'), findsOneWidget);
    expect(selectedId, '');
    expect(await tester.runAsync(manager.listFonts), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a closed page discards the late file picker result',
      (tester) async {
    final picked = Completer<XFile?>();
    await pumpPage(tester, picker: () => picked.future);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    picked.complete(XFile(sourceFont.path));
    await pumpAsyncWork(tester);
    expect(selectedId, '');
    expect(await tester.runAsync(manager.listFonts), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unavailable font reference can be cleared by choosing system',
      (tester) async {
    selectedId = 'a' * 64;
    await tester.runAsync(manager.restore);
    await pumpPage(tester);
    expect(find.text('所选字体不可用，当前使用系统字体'), findsOneWidget);
    await tester.tap(find.text('系统字体'));
    await pumpAsyncWork(tester);
    expect(selectedId, '');
    expect(manager.activeFontFamily, isNull);
    expect(find.text('所选字体不可用，当前使用系统字体'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow layout and preview support large text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpPage(tester, textScale: 2);
    await tester.tap(find.byIcon(Icons.add));
    await pumpAsyncWork(tester);
    expect(find.text('导入并预览'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/pages/settings/translation_library_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PageTranslation library;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-library-ui-');
    App.cachePath = App.dataPath = root.path;
    final path = '${root.path}/pages.db';
    final db = sqlite3.open(path);
    db.execute(
        'CREATE TABLE results (id TEXT PRIMARY KEY, digest TEXT, blocks TEXT)');
    final blocks = jsonEncode([
      {
        'rect': [0, 0, 80, 20],
        'lines': [],
        'original': 'Hello world',
        'translation': '你好',
        'vertical': false,
        'background': 0xffffff,
        'foreground': 0
      }
    ]);
    db.execute('INSERT INTO results VALUES (?, ?, ?)', [
      jsonEncode(['source', '42', 'chapter', 0, '简体中文']),
      'digest',
      blocks
    ]);
    db.dispose();
    library = PageTranslation(path, (_) => fail('no OCR expected'));
  });
  tearDownAll(() async {
    library.close();
    await root.delete(recursive: true);
  });
  testWidgets(
      'searches, edits and deletes selected saved text on a narrow viewport',
      (tester) async {
    Future<void> flushStorage() async {
      await tester.runAsync(() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 30));
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
    }

    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: TranslationLibraryPage(library: library)));
    expect(find.text('42'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('暂无匹配的译文'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('42'), findsOneWidget);
    await tester.tap(find.byTooltip('校对译文'));
    await tester.pumpAndSettle();
    expect(find.text('Hello world'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '校对后的文字');
    await tester.tap(find.text('保存'));
    await flushStorage();
    expect(library.libraryEntries().single.blocks.single.translation, '校对后的文字');
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('删除所选译文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await flushStorage();
    expect(library.libraryEntries(), isEmpty);
    expect(find.text('暂无匹配的译文'), findsOneWidget);
  });
}

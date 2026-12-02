import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/pages/settings/translation_glossary_page.dart';

void main() {
  late Directory root;
  late PageTranslation library;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('glossary-ui-');
    library = PageTranslation('${root.path}/db', (_) => fail('no OCR'));
  });
  tearDownAll(() async {
    library.close();
    await root.delete(recursive: true);
  });
  testWidgets(
      'adds, edits, filters and deletes terms without changing other language',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: TranslationGlossaryPage(
            source: 'a',
            book: '42',
            title: 'A book',
            language: 'English',
            library: library)));
    await tester.tap(find.byTooltip('添加术语'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), 'Alice');
    await tester.enterText(find.byType(TextField).at(2), 'Alice Smith');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
        library.glossary('a', '42', 'English').terms, {'Alice': 'Alice Smith'});
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(2), 'A. Smith');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('A. Smith'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump();
    expect(find.text('暂无匹配的术语'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文').last);
    await tester.pumpAndSettle();
    expect(find.text('暂无匹配的术语'), findsOneWidget);
    expect(library.glossary('a', '42', 'English').terms, {'Alice': 'A. Smith'});
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除术语'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(library.glossary('a', '42', 'English').terms, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/translation_display_settings.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:pica_comic/pages/reader/translation_display_dialog.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-display-ui-');
    App.dataPath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
  });
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showTranslationDisplaySettings(context),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  test(
      'failed persistence keeps the previous style and does not notify readers',
      () async {
    final target = File('${root.path}/settings');
    final blockedTarget = Directory(target.path);
    await blockedTarget.create();
    var changes = 0;
    void changed() => changes++;
    TranslationDisplaySettings.instance.addListener(changed);
    try {
      await expectLater(
          TranslationDisplaySettings.instance
              .save(const TranslationStyle(plate: TranslationPlate.black)),
          throwsA(isA<FileSystemException>()));
      expect(
          TranslationDisplaySettings.instance.style, const TranslationStyle());
      expect(changes, 0);
    } finally {
      await blockedTarget.delete();
      TranslationDisplaySettings.instance.removeListener(changed);
    }
  });

  testWidgets(
      'preview changes are drafts, cancel discards and reset restores defaults',
      (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('translation-removal-artwork')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地消除').last);
    await tester.pumpAndSettle();
    expect(find.text('回退色块'), findsOneWidget);
    await tester
        .ensureVisible(find.byKey(const ValueKey('translation-plate-sampled')));
    await tester.tap(find.byKey(const ValueKey('translation-plate-sampled')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('黑底白字').last);
    await tester.pumpAndSettle();
    final painter = tester
        .widget<CustomPaint>(find.byKey(const ValueKey('translation-preview')))
        .painter! as TranslationStylePreview;
    expect(painter.style.plate, TranslationPlate.black);
    expect(painter.style.removal, TranslationRemoval.local);
    expect(TranslationDisplaySettings.instance.style, const TranslationStyle());
    await tester.tap(find.byTooltip('恢复默认值'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('translation-plate-sampled')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('translation-removal-artwork')),
        findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(appdata.settings[93], isEmpty);
  });

  testWidgets(
      'narrow layout saves without provider settings and survives reload',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    await tester.ensureVisible(
        find.byKey(const ValueKey('translation-removal-artwork')));
    await tester.tap(find.byKey(const ValueKey('translation-removal-artwork')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地消除').last);
    await tester.pumpAndSettle();
    await tester
        .ensureVisible(find.byKey(const ValueKey('translation-plate-sampled')));
    await tester.tap(find.byKey(const ValueKey('translation-plate-sampled')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('白底黑字').last);
    await tester.pumpAndSettle();
    var changes = 0;
    void changed() => changes++;
    TranslationDisplaySettings.instance.addListener(changed);
    addTearDown(
        () => TranslationDisplaySettings.instance.removeListener(changed));
    await tester.tap(find.text('保存'));
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('译文显示'), findsNothing);
    expect(changes, 1);
    expect(TranslationDisplaySettings.instance.style.plate,
        TranslationPlate.white);
    expect(TranslationDisplaySettings.instance.style.removal,
        TranslationRemoval.local);
    appdata = Appdata();
    await tester.runAsync(() async => appdata.readData());
    expect(TranslationDisplaySettings.instance.style.plate,
        TranslationPlate.white);
    expect(TranslationDisplaySettings.instance.style.removal,
        TranslationRemoval.local);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling local removal leaves the persisted mode untouched',
      (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('translation-removal-artwork')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地消除').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(appdata.settings[93], isEmpty);
    expect(TranslationDisplaySettings.instance.style.removal,
        TranslationRemoval.artwork);
  });
}

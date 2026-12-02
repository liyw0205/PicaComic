import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/translation_performance_settings.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_requests.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/translation_performance_dialog.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-performance-');
    App.dataPath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    TranslationRequests.instance.concurrency = 1;
    SecretStoreRegistry.configure(MemorySecretStore());
    await TranslationConfig('http://127.0.0.1', 'm', 'key', 'English').save();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () =>
                        showTranslationPerformanceSettings(context),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String value) async {
    await tester
        .tap(find.byKey(const ValueKey('translation-request-concurrency')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(value).last);
    await tester.pumpAndSettle();
  }

  test('default and malformed values use one request; restore can apply two',
      () async {
    final settings = TranslationPerformanceSettings.instance;
    expect(settings.concurrency, 1);
    for (final value in ['', '3', '-1', '{}']) {
      appdata.settings[94] = value;
      settings.apply();
      expect(TranslationRequests.instance.concurrency, 1);
    }
    appdata.settings[94] = '2';
    settings.apply();
    expect(TranslationRequests.instance.concurrency, 2);
    await expectLater(settings.save(3), throwsArgumentError);
    expect(settings.concurrency, 2);
  });

  test('failed persistence restores prior setting and runtime request limit',
      () async {
    final settings = TranslationPerformanceSettings.instance;
    final target = Directory('${root.path}/settings');
    if (await File(target.path).exists()) await File(target.path).delete();
    await target.create();
    try {
      await expectLater(settings.save(2), throwsA(isA<FileSystemException>()));
      expect((settings.concurrency, TranslationRequests.instance.concurrency),
          (1, 1));
    } finally {
      await target.delete();
    }
  });

  testWidgets(
      'cancel discards draft and saving changes only performance settings',
      (tester) async {
    final credentials =
        await SecretStoreRegistry.instance.read(TranslationConfig.storageKey);
    await open(tester);
    await choose(tester, '2');
    expect(TranslationRequests.instance.concurrency, 1);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(appdata.settings[94], '1');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await choose(tester, '2');
    await tester.tap(find.text('保存'));
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(TranslationRequests.instance.concurrency, 2);
    expect(
        await SecretStoreRegistry.instance.read(TranslationConfig.storageKey),
        credentials);
    await tester.runAsync(() async {
      appdata = Appdata();
      await appdata.readSettings(await SharedPreferences.getInstance());
    });
    expect(TranslationPerformanceSettings.instance.concurrency, 2);
  });

  testWidgets('narrow dialog fits and opens without any provider credentials',
      (tester) async {
    await SecretStoreRegistry.instance.delete(TranslationConfig.storageKey);
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    await choose(tester, '2');
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await TranslationConfig.load(), isNull);
  });
}

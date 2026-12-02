import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/pages/reader/translation_settings_dialog.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  setUpAll(() => AppTranslation.translations = {});
  const old = TranslationConfig(
      'https://example.org/v1', 'old-model', 'old-key', 'English');

  testWidgets('Google needs no credentials and fits a narrow screen',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    TranslationConfig? result;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      result = await showDialog<TranslationConfig>(
                          context: context,
                          builder: (_) => const TranslationSettingsDialog(old));
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI 兼容'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google 翻译（免 Key）').last);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.service, TranslationService.google);
    expect(result?.target, 'English');
    expect(result?.key, isEmpty);
    expect(result?.valid, isTrue);
  });

  testWidgets(
      'switching services retains drafts and never copies a Key to another service',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const TranslationSettingsDialog(old)));
    await tester.tap(find.text('OpenAI 兼容'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude').last);
    await tester.pumpAndSettle();
    final inputs =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(inputs[0].controller?.text, TranslationService.claude.base);
    expect(inputs[1].controller?.text, isEmpty);
    expect(inputs[2].controller?.text, isEmpty);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('请检查服务地址、模型、Key 和目标语言'), findsOneWidget);
    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI 兼容').last);
    await tester.pumpAndSettle();
    final restored =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(restored[1].controller?.text, 'old-model');
    expect(restored[2].controller?.text, 'old-key');
  });
}

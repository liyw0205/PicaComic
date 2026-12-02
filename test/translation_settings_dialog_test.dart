import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/translation_settings_dialog.dart';
import 'package:pica_comic/tools/translations.dart';

class _SettingsApi implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    requests.add(options);
    return ResponseBody.fromString(
        jsonEncode(options.method == 'GET'
            ? {
                'data': [
                  {'id': 'selected-model'}
                ]
              }
            : {
                'choices': [
                  {
                    'message': {
                      'content': '{"translations":["Hello translated"]}'
                    }
                  }
                ]
              }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUpAll(() => AppTranslation.translations = {});
  setUp(() => SecretStoreRegistry.configure(MemorySecretStore()));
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
    await tester.tap(find.byKey(const ValueKey('service-openai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google 翻译（免 Key）').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider-key')), findsNothing);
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
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('service-openai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude').last);
    await tester.pumpAndSettle();
    TextField input(String key) =>
        tester.widget<TextField>(find.byKey(ValueKey(key)));
    expect(input('provider-base').controller?.text,
        TranslationService.claude.base);
    expect(input('provider-model').controller?.text, isEmpty);
    expect(input('provider-key').controller?.text, isEmpty);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('请填写配置名称并检查服务地址、模型、Key 和目标语言'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('service-claude')));
    await tester.tap(find.byKey(const ValueKey('service-claude')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI 兼容').last);
    await tester.pumpAndSettle();
    expect(input('provider-model').controller?.text, 'old-model');
    expect(input('provider-key').controller?.text, 'old-key');
  });

  testWidgets('named profile edits and deletion remain drafts until save',
      (tester) async {
    const second = TranslationConfig(
        'https://other.example', 'other-model', 'other-key', 'English');
    await TranslationProfiles('a', [
      const TranslationProfile('a', 'First', old),
      const TranslationProfile('b', 'Second', second)
    ]).save();
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const TranslationSettingsDialog(old)));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('profile-name')), 'Renamed');
    await tester.tap(find.byKey(const ValueKey('profile-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second').last);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('provider-key')))
            .controller
            ?.text,
        'other-key');
    await tester.ensureVisible(find.byTooltip('删除配置'));
    await tester.tap(find.byTooltip('删除配置'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('profile-name')))
            .controller
            ?.text,
        'Renamed');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    final saved = (await TranslationProfiles.load())!;
    expect(saved.entries.map((entry) => entry.name), ['First', 'Second']);
    expect(saved.active, 'a');
  });

  testWidgets('adding a named configuration keeps its own Key and prompt',
      (tester) async {
    await old.save();
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const TranslationSettingsDialog(old)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加配置'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('provider-key')))
            .controller
            ?.text,
        isEmpty);
    await tester.enterText(
        find.byKey(const ValueKey('profile-name')), 'Backup');
    await tester.ensureVisible(find.byKey(const ValueKey('provider-model')));
    await tester.enterText(
        find.byKey(const ValueKey('provider-model')), 'new-model');
    await tester.ensureVisible(find.byKey(const ValueKey('provider-key')));
    await tester.enterText(
        find.byKey(const ValueKey('provider-key')), 'new-key');
    await tester.ensureVisible(find.byKey(const ValueKey('provider-prompt')));
    await tester.enterText(
        find.byKey(const ValueKey('provider-prompt')), 'Keep names.');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await TranslationProfiles.load())!;
    expect(saved.entries.length, 2);
    expect(saved.entries.first.config.key, 'old-key');
    expect(saved.activeConfig.key, 'new-key');
    expect(saved.activeConfig.prompt, 'Keep names.');
    expect(saved.entries.last.name, 'Backup');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'model selection stays a draft and testing sends only the fixed sentence',
      (tester) async {
    final api = _SettingsApi();
    final client = Dio()..httpClientAdapter = api;
    addTearDown(() => client.close(force: true));
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: TranslationSettingsDialog(old, client: client)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('获取模型列表'));
    Future<void> flushRequests() async {
      await tester.runAsync(() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 30));
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
    }

    await tester.tap(find.byTooltip('获取模型列表'));
    await flushRequests();
    expect(api.requests.length, 1);
    expect(find.text('selected-model'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('selected-model'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('provider-model')))
            .controller
            ?.text,
        'selected-model');
    expect(await TranslationConfig.load(), isNull);
    await tester.tap(find.text('测试翻译'));
    await flushRequests();
    await tester.pumpAndSettle();
    expect(api.requests.length, 2);
    final request = api.requests.last;
    expect(request.data['model'], 'selected-model');
    expect(request.data['messages'][1]['content'], '{"lines":["Hello."]}');
    expect(find.text('Hello translated'), findsOneWidget);
    expect(await TranslationConfig.load(), isNull);
  });
}

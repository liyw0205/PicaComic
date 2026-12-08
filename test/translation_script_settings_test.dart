import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/script_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/translation_settings_dialog.dart';
import 'package:pica_comic/tools/translations.dart';

class _DelayedApi implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final release = Completer<void>();
  int closed = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body,
      Future<void>? cancelFuture) async {
    requests.add(options);
    await release.future;
    return ResponseBody.fromString('{"texts":["Late sentence"]}', 200);
  }

  @override
  void close({bool force = false}) => closed++;
}

void main() {
  setUpAll(() => AppTranslation.translations = {});
  setUp(() => SecretStoreRegistry.configure(MemorySecretStore()));
  const old = TranslationConfig(
      'https://fixture.example', 'old-model', 'old-key', 'English');
  const source =
      'function translate({texts}) { return {texts:texts.map(t => "Test:" + t)}; }';
  const scripted = TranslationConfig(
      'https://fixture.example', '', 'script-key', 'English',
      service: TranslationService.script, script: source);
  const networkSource = '''
async function translate({texts, provider}) {
  const response = await Network.sendRequest('POST', provider.url,
    {'Content-Type':'application/json'}, JSON.stringify({texts}));
  return JSON.parse(response.body);
}
''';

  Future<void> select(WidgetTester tester, String key, String label) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  String input(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;
  Future<void> enter(WidgetTester tester, String key, String value) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.enterText(find.byKey(ValueKey(key)), value);
    await tester.pump();
  }

  Future<void> until(WidgetTester tester, bool Function() condition) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 200 && !condition(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 10));
      }
    });
    expect(condition(), isTrue);
  }

  Widget app(TranslationConfig config, {Dio? client, double scale = 1}) =>
      MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: Builder(
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => showDialog<TranslationConfig>(
                          context: context,
                          builder: (_) => TranslationSettingsDialog(config,
                              client: client)),
                      child: const Text('open')))));
  Future<void> open(WidgetTester tester, TranslationConfig config,
      {Dio? client, double scale = 1}) async {
    await tester.pumpWidget(app(config, client: client, scale: scale));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'script editor saves exact source on narrow large-text screens without copying a service Key',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, old, scale: 1.8);
    await select(tester, 'service-openai', '自定义脚本');
    expect(input(tester, 'provider-key'), isEmpty);
    expect(find.byTooltip('获取模型列表'), findsNothing);
    expect(find.byKey(const ValueKey('provider-prompt')), findsNothing);
    expect(
        input(tester, 'provider-script'), TranslationScriptTranslator.template);
    await enter(tester, 'provider-base', 'https://fixture.example/api');
    await enter(tester, 'provider-script', '  $source\n');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await TranslationConfig.load())!;
    expect(saved.script, '  $source\n');
    expect(saved.service, TranslationService.script);
    expect(saved.key, isEmpty);
    expect(saved.model, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'script and service drafts remain isolated across profile switches',
      (tester) async {
    final second = TranslationConfig(scripted.base, '', 'second-key', 'English',
        service: TranslationService.script, script: '//second\n$source');
    await TranslationProfiles('a', [
      const TranslationProfile('a', 'First', scripted),
      TranslationProfile('b', 'Second', second)
    ]).save();
    await open(tester, scripted);
    await enter(tester, 'provider-script', '//edited first\n$source');
    await select(tester, 'service-script', 'OpenAI 兼容');
    expect(input(tester, 'provider-key'), isEmpty);
    await enter(tester, 'provider-model', 'draft-model');
    await select(tester, 'profile-a', 'Second');
    expect(input(tester, 'provider-script'), second.script);
    expect(input(tester, 'provider-key'), 'second-key');
    await enter(tester, 'provider-script', '//edited second\n$source');
    await select(tester, 'profile-b', 'First');
    expect(input(tester, 'provider-model'), 'draft-model');
    await select(tester, 'service-openai', '自定义脚本');
    expect(input(tester, 'provider-script'), '//edited first\n$source');
    expect(input(tester, 'provider-key'), 'script-key');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await TranslationProfiles.load())!;
    expect(saved.entries.first.config.script, '//edited first\n$source');
    expect(saved.entries.last.config.script, '//edited second\n$source');
    expect(saved.entries.last.config.key, 'second-key');
    expect(tester.takeException(), isNull);
  });

  testWidgets('template replacement is explicit and empty source is not saved',
      (tester) async {
    await open(tester, scripted);
    await tester.ensureVisible(find.byTooltip('插入模板'));
    await tester.tap(find.byTooltip('插入模板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(input(tester, 'provider-script'), source);
    await tester.tap(find.byTooltip('插入模板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('替换'));
    await tester.pumpAndSettle();
    expect(
        input(tester, 'provider-script'), TranslationScriptTranslator.template);
    await enter(tester, 'provider-script', '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(await TranslationConfig.load(), isNull);
    expect(find.text('请填写配置名称并检查服务地址、模型、Key 和目标语言'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'sample cancellation drains the worker and late response never replaces a new sample',
      (tester) async {
    final api = _DelayedApi();
    final client = Dio()..httpClientAdapter = api;
    final cfg = TranslationConfig(scripted.base, '', 'fixture-key', 'English',
        service: TranslationService.script, script: networkSource);
    await open(tester, cfg, client: client);
    await tester.tap(find.text('测试翻译'));
    await until(tester, () => api.requests.length == 1);
    expect(jsonDecode(api.requests.single.data as String), {
      'texts': ['Hello.']
    });
    expect(await TranslationConfig.load(), isNull);
    await tester.tap(find.text('取消测试'));
    await until(tester, () => find.text('取消测试').evaluate().isEmpty);
    expect(api.closed, greaterThan(0));
    await enter(tester, 'provider-script', source);
    await tester.tap(find.text('测试翻译'));
    await until(tester, () => find.text('Test:Hello.').evaluate().isNotEmpty);
    api.release.complete();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('Late sentence'), findsNothing);
    expect(find.text('Test:Hello.'), findsOneWidget);
    expect(await TranslationConfig.load(), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'closing the dialog cancels active script work without saving or late setState',
      (tester) async {
    final api = _DelayedApi();
    final client = Dio()..httpClientAdapter = api;
    final cfg = TranslationConfig(scripted.base, '', 'fixture-key', 'English',
        service: TranslationService.script, script: networkSource);
    await open(tester, cfg, client: client);
    await tester.tap(find.text('测试翻译'));
    await until(tester, () => api.requests.length == 1);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await until(tester, () => api.closed > 0);
    api.release.complete();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('Late sentence'), findsNothing);
    expect(await TranslationConfig.load(), isNull);
    expect(tester.takeException(), isNull);
  });
}

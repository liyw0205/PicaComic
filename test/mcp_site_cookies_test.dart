import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/debug/mcp_site_cookies.dart';
import 'package:pica_comic/pages/mcp_webview_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/missav_webview_fixture.dart';

class _FakeStore implements McpCookieStore {
  List<McpCookieRecord> native = [];
  List<McpCookieRecord> jar = [];
  int clearCalls = 0;
  int reads = 0;
  int writes = 0;
  Completer<void>? clearing;
  Completer<void>? writing;
  final written = <McpCookieRecord>[];

  @override
  Future<List<McpCookieRecord>> readAllNativeCookies() async {
    reads++;
    return List.of(native);
  }

  @override
  Future<List<McpCookieRecord>> readJarCookies(List<String> suffixes) async =>
      List.of(jar);

  @override
  Future<void> clearAllWebViewData() async {
    clearCalls++;
    await clearing?.future;
    native = [];
  }

  @override
  Future<void> writeCookies(List<McpCookieRecord> cookies) async {
    writes++;
    await writing?.future;
    written.addAll(cookies);
    native = [...native, ...cookies];
  }

  @override
  Future<void> removeCookies(List<McpCookieRecord> cookies) async {
    final keys = cookies.map((c) => c.identityKey).toSet();
    native = native.where((c) => !keys.contains(c.identityKey)).toList();
  }
}

ComicSource _accountSource(String key, String name, String host) {
  final source = ComicSource.named(
    key: key,
    name: name,
    filePath: 'fixture',
    account: AccountConfig.named(
      loginWebsite: 'https://$host/login',
      logout: () {},
    ),
  );
  source.data['account'] = '42';
  return source;
}

class _McpWvController extends MissAvTestWebViewController {
  @override
  Future<String?> getTitle() async => 'Fixture Title';

  @override
  Future<bool> canGoBack() async => false;

  @override
  Future<bool> canGoForward() async => false;

  @override
  Future<void> reload() async {}
}

class _McpWvPlatform extends MissAvTestWebViewPlatform {
  final _c = _McpWvController();
  @override
  MissAvTestWebViewController get controller => _c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<ComicSource> oldSources;
  late List<String> oldSettings;

  setUpAll(() async {
    AppTranslation.translations = const {};
    final root = await Directory.systemTemp.createTemp('mcp-cookie-tests-');
    App.dataPath = root.path;
    App.cachePath = root.path;
  });

  setUp(() {
    oldSources = ComicSource.sources;
    oldSettings = List.of(appdata.settings);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    ComicSource.sources = oldSources;
    appdata.settings = oldSettings;
    McpSiteCookieController.setInstanceForTest(null);
    await McpDebugServer.instance.stop();
  });

  test('suffix and domain matching ignores lookalike domains', () {
    expect(cookieDomainMatchesSuffix('.hanime1.me', 'hanime1.me'), isTrue);
    expect(cookieDomainMatchesSuffix('cdn.hanime1.me', 'hanime1.me'), isTrue);
    expect(cookieDomainMatchesSuffix('evilhanime1.me', 'hanime1.me'), isFalse);
    final source = _accountSource('hanime', 'Hanime', 'hanime1.me');
    expect(mcpSourceHostSuffixes(source), contains('hanime1.me'));
  });

  test(
      'MCP startup snapshots logged-in cookies, wipes web data, toggles per site',
      () async {
    final hanime = _accountSource('hanime', 'Hanime', 'hanime1.me');
    ComicSource.sources = [hanime];
    final store = _FakeStore()
      ..native = [
        const McpCookieRecord(
            name: 'hanime_session', value: 'tok-1', domain: '.hanime1.me'),
        const McpCookieRecord(
            name: 'cf_clearance', value: 'cf-1', domain: '.hanime1.me'),
        const McpCookieRecord(
            name: 'other_session', value: 'other', domain: '.other.test'),
      ]
      ..jar = [
        const McpCookieRecord(
            name: 'jar_extra', value: 'jarval', domain: '.hanime1.me'),
      ];
    final controller = McpSiteCookieController(store: store);
    McpSiteCookieController.setInstanceForTest(controller);

    await controller.resetForMcpStart();
    expect(store.clearCalls, 1);
    expect(store.native, isEmpty);
    expect(controller.enabledSources, isEmpty);
    // Dio jar and login flags remain untouched by WebView data cleanup.
    expect(hanime.isLogin, isTrue);

    final on = await controller.setSourceEnabled(hanime, true);
    expect(on.error, isFalse, reason: on.errorMessage);
    expect(controller.isEnabled('hanime'), isTrue);
    final names = store.native.map((c) => c.name).toSet();
    expect(names, containsAll(['hanime_session', 'jar_extra']));
    expect(names, isNot(contains('other_session')));

    final off = await controller.setSourceEnabled(hanime, false);
    expect(off.error, isFalse);
    final remaining = store.native.map((c) => c.name).toList();
    expect(remaining, isNot(contains('hanime_session')));
    expect(remaining, contains('cf_clearance'));
    expect(controller.isEnabled('hanime'), isFalse);

    final applied =
        await controller.applyForUrl('https://hanime1.me/watch?v=42', true);
    expect(applied, ['hanime']);
    expect(controller.isEnabled('hanime'), isTrue);
    expect(
        await controller.applyForUrl('https://unrelated.test/', true), isEmpty);

    // A logged-in source with no cookies anywhere cannot report fake success.
    final empty = _accountSource('empty', 'Empty', 'empty.test')
      ..data['account'] = '99';
    ComicSource.sources = [hanime, empty];
    final emptyResult = await controller.setSourceEnabled(empty, true);
    expect(emptyResult.error, isTrue);
    expect(controller.isEnabled('empty'), isFalse);
  });

  test('server starts before cleanup but account changes wait for it',
      () async {
    final source = _accountSource('fixture', 'Fixture', 'fixture.test');
    ComicSource.sources = [source];
    final store = _FakeStore()
      ..clearing = Completer<void>()
      ..native = [
        const McpCookieRecord(name: 'a', value: '1', domain: 'fixture.test')
      ];
    final controller = McpSiteCookieController(store: store);
    McpSiteCookieController.setInstanceForTest(controller);
    try {
      expect(
          await McpDebugManager.setEnabled(true)
              .timeout(const Duration(seconds: 2)),
          isTrue);
      final toggle = controller.setSourceEnabled(source, true);
      await Future<void>.delayed(Duration.zero);
      expect(store.writes, 0);
      store.clearing!.complete();
      expect((await toggle).error, isFalse);
      expect(store.reads, 1);
      expect(store.writes, 1);
    } finally {
      if (!store.clearing!.isCompleted) store.clearing!.complete();
      await McpDebugManager.setEnabled(false);
    }
  });

  test('MCP start clears webview data and tools expose logged-in options',
      () async {
    final hanime = _accountSource('hanime', 'Hanime', 'hanime1.me');
    ComicSource.sources = [hanime];
    final store = _FakeStore()
      ..native = [
        const McpCookieRecord(
            name: 'hanime_session', value: 'tok-1', domain: '.hanime1.me'),
      ];
    final controller = McpSiteCookieController(store: store);
    McpSiteCookieController.setInstanceForTest(controller);

    await testerBindingRunAsync(() async {
      final enabled = await McpDebugManager.setEnabled(true);
      expect(enabled, isTrue);
      await controller.ready;
      expect(store.clearCalls, 1);
      expect(controller.enabledSources, isEmpty);
    });

    final server = McpDebugServer.instance;
    final listed = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/list',
    });
    final tools = (listed?['result']['tools'] as List).cast<Map>();
    final byName = {for (final t in tools) t['name']: t};
    expect(byName, contains('webview_set_logged_in'));
    for (final name in ['webview_open', 'webview_navigate']) {
      final props = byName[name]!['inputSchema']['properties'] as Map;
      expect(props, contains('useLoggedInData'));
    }

    final call = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'webview_set_logged_in',
        'arguments': {'source': 'hanime', 'enabled': true},
      },
    });
    expect(call?['result']['isError'], isFalse);
    final text = (call!['result']['content'] as List).first['text'] as String;
    expect(jsonDecode(text)['ok'], isTrue);
    expect(controller.isEnabled('hanime'), isTrue);

    final missing = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'webview_set_logged_in',
        'arguments': {'source': 'not-a-source', 'enabled': true},
      },
    });
    final missingText =
        (missing!['result']['content'] as List).first['text'] as String;
    expect(jsonDecode(missingText)['ok'], isFalse);

    await testerBindingRunAsync(() async {
      expect(await McpDebugManager.setEnabled(false), isTrue);
    });
    expect(server.running, isFalse);
  });

  testWidgets('debug page chip opens logged-in source switch dialog with hint',
      (tester) async {
    final hanime = _accountSource('hanime', 'Hanime', 'hanime1.me');
    ComicSource.sources = [hanime];
    final store = _FakeStore()
      ..native = [
        const McpCookieRecord(
            name: 'hanime_session', value: 'tok-1', domain: '.hanime1.me'),
      ];
    final controller = McpSiteCookieController(store: store);
    McpSiteCookieController.setInstanceForTest(controller);

    final oldPlatform = InAppWebViewPlatform.instance;
    InAppWebViewPlatform.instance = _McpWvPlatform();
    addTearDown(() {
      if (oldPlatform != null) InAppWebViewPlatform.instance = oldPlatform;
    });

    await tester.pumpWidget(
        MaterialApp(home: const McpWebViewPage(initialUrl: 'about:blank')));
    await tester.pumpAndSettle();

    final chip = find.byKey(const Key('mcp-debug-logged-in-chip'));
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('使用已登录账号数据'), findsOneWidget);
    expect(find.text('Hanime'), findsOneWidget);
    expect(find.textContaining('刷新按钮'), findsOneWidget);

    store.writing = Completer<void>();
    await tester.tap(find.byKey(const Key('mcp-login-switch-hanime')));
    await tester.pump();
    expect(find.byKey(const Key('mcp-login-busy-hanime')), findsOneWidget);
    store.writing!.complete();
    await tester.pumpAndSettle();
    expect(controller.isEnabled('hanime'), isTrue);
    expect(find.text('写入登录 Cookie 失败，请重试'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

Future<void> testerBindingRunAsync(Future<void> Function() body) async {
  // Runs real async sockets/timers in plain tests without TestWidgetsFlutterBinding wrappers.
  await body();
}

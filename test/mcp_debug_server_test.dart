import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/pages/settings/mcp_debug_logs_page.dart';
import 'package:pica_comic/pages/settings/mcp_debug_page.dart';
import 'package:pica_comic/pages/settings/mcp_debug_setting.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('MCP initializes and advertises app and WebView tools', () async {
    final server = McpDebugServer.instance;
    final initialize = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': '2025-06-18'},
    });
    expect(initialize?['result']['protocolVersion'], '2025-06-18');
    expect(initialize?['result']['serverInfo']['name'], 'pica-comic-debug');

    final listed = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final names = (listed?['result']['tools'] as List)
        .map((tool) => (tool as Map)['name'])
        .toSet();
    expect(
        names,
        containsAll([
          'app_status',
          'app_ui_snapshot',
          'app_tap',
          'app_type',
          'webview_open',
          'webview_eval',
          'webview_screenshot',
          'app_swipe',
          'app_screenshot',
          'app_routes',
          'app_webview_eval',
          'mcp_status',
          'mcp_logs',
          'mcp_set_token',
          'mcp_set_lan',
        ]));
  });

  test('MCP calls app_status and reports the current source flags', () async {
    final response = await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {'name': 'app_status', 'arguments': <String, dynamic>{}},
    });
    final result = response?['result'] as Map;
    expect(result['isError'], isFalse);
    final text = (result['content'] as List).single['text'] as String;
    final payload = jsonDecode(text) as Map<String, dynamic>;
    expect(payload['version'], appVersion);
    expect(payload['sources'], contains('jable'));
    expect(payload['sources'], contains('iwara'));
    expect(payload['mcp'], contains('tokenPersisted'));
    // `layout` decides bottom-sheet vs side-bar panels; it must always be
    // reported (null only before the app has a global context).
    expect(payload.containsKey('layout'), isTrue);
    if (payload['layout'] != null) {
      final layout = payload['layout'] as Map<String, dynamic>;
      expect(layout['uiMode'], isIn(['m1', 'm2', 'm3']));
      expect(layout['shortestSide'], greaterThan(0));
    }
  });

  test('MCP setting defaults off and is validated', () {
    final defaults = Appdata().settings;
    expect(defaults[mcpDebugSettingIndex], '0');
    expect(defaults[mcpDebugLanSettingIndex], '0');
    final invalid = List.of(defaults)..[mcpDebugSettingIndex] = 'yes';
    expect(SettingsSchema.decode(invalid, defaults)[mcpDebugSettingIndex], '0');
  });

  test('MCP does not persist enabled state across app launches', () async {
    final root = await Directory.systemTemp.createTemp('mcp-state-');
    addTearDown(() => root.delete(recursive: true));
    App.dataPath = root.path;
    SharedPreferences.setMockInitialValues({'mcp_debug': '1'});
    appdata.settings[mcpDebugSettingIndex] = '1';
    await McpDebugManager.initialize();
    expect(appdata.settings[mcpDebugSettingIndex], '0');
    expect(McpDebugServer.instance.running, isFalse);
  });

  testWidgets('MCP can inspect and tap a real Flutter control', (tester) async {
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => tapped = true,
            child: const Text('调试按钮'),
          ),
        ),
      ),
    ));
    final semantics = tester.ensureSemantics();
    await tester.pumpAndSettle();

    final snapshot =
        await tester.runAsync(() => McpDebugServer.instance.handleRpcForTest({
              'jsonrpc': '2.0',
              'id': 4,
              'method': 'tools/call',
              'params': {
                'name': 'app_ui_snapshot',
                'arguments': {'maxNodes': 100},
              },
            }));
    final snapshotText =
        (snapshot!['result']['content'] as List).single['text'] as String;
    final nodes = (jsonDecode(snapshotText)['nodes'] as List)
        .cast<Map<String, dynamic>>();
    expect(nodes.any((node) => node['label'] == '调试按钮'), isTrue);

    final tap =
        await tester.runAsync(() => McpDebugServer.instance.handleRpcForTest({
              'jsonrpc': '2.0',
              'id': 5,
              'method': 'tools/call',
              'params': {
                'name': 'app_tap',
                'arguments': {'label': '调试按钮'},
              },
            }));
    expect(tap!['result']['isError'], isFalse);
    expect(tapped, isTrue);
    semantics.dispose();
  });

  testWidgets('MCP coordinate tap, swipe and route inspection tools work',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: GestureDetector(
            key: const Key('coord-tap-target'),
            onTap: () => taps++,
            child: Container(width: 120, height: 120, color: Colors.blue),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final server = McpDebugServer.instance;
    final tapResult = await tester.runAsync(() => server.handleRpcForTest({
          'jsonrpc': '2.0',
          'id': 90,
          'method': 'tools/call',
          'params': {
            'name': 'app_tap',
            'arguments': {'x': 50, 'y': 50},
          },
        }));
    await tester.pumpAndSettle();
    expect(tapResult!['result']['isError'], isFalse);
    expect(taps, 1);

    final swipeResult = await tester.runAsync(() => server.handleRpcForTest({
          'jsonrpc': '2.0',
          'id': 91,
          'method': 'tools/call',
          'params': {
            'name': 'app_swipe',
            'arguments': {
              'x1': 20,
              'y1': 200,
              'x2': 180,
              'y2': 200,
              'durationMs': 120
            },
          },
        }));
    expect(swipeResult!['result']['isError'], isFalse);

    final routesResult = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 92,
      'method': 'tools/call',
      'params': {'name': 'app_routes', 'arguments': <String, dynamic>{}},
    });
    expect(routesResult!['result']['isError'], isFalse);
    final routesText =
        (routesResult['result']['content'] as List).single['text'] as String;
    expect(jsonDecode(routesText)['navigators'], isList);

    final evalResult = await server.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 93,
      'method': 'tools/call',
      'params': {
        'name': 'app_webview_eval',
        'arguments': {'source': '1 + 1'},
      },
    });
    expect(evalResult!['result']['isError'], isFalse);
  });

  testWidgets('MCP HTTP endpoint authenticates and answers JSON-RPC',
      (tester) async {
    final server = McpDebugServer.instance;
    final result = await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final client = HttpClient();
      try {
        await server.stop();
        final address = await server.start();
        expect(address, isNotNull);
        final uri = Uri.parse(address!);
        expect(uri.host, '127.0.0.1');
        // Default token is empty: address has no query token and requests are open.
        expect(uri.queryParameters['token'], isNull);
        expect(await McpDebugServer.savedToken(), isEmpty);

        Future<(int, String)> post(Uri target, String body,
            {Map<String, String> headers = const {}}) async {
          final request = await client.postUrl(target);
          request.headers.contentType = ContentType.json;
          headers.forEach(request.headers.set);
          request.write(body);
          final response = await request.close();
          final text = await utf8.decoder.bind(response).join();
          return (response.statusCode, text);
        }

        final openByDefault = await post(uri.replace(queryParameters: const {}),
            '{"jsonrpc":"2.0","id":7,"method":"ping"}');
        final initialize = await post(
          uri,
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': {'protocolVersion': '2025-06-18'},
          }),
        );
        final initialized = await post(
          uri,
          jsonEncode({
            'jsonrpc': '2.0',
            'method': 'notifications/initialized',
          }),
        );
        final listed = await post(
          uri,
          jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'}),
        );
        // Setting a token later enforces bearer/query auth until cleared.
        await server.setToken('secret-token-123');
        final protectedNoToken =
            await post(Uri.parse('http://127.0.0.1:${uri.port}/mcp'), '{}');
        expect(protectedNoToken.$1, HttpStatus.unauthorized);
        final protectedWithToken = await post(Uri.parse(server.address!),
            '{"jsonrpc":"2.0","id":9,"method":"ping"}');
        expect(protectedWithToken.$1, HttpStatus.ok);
        await server.setToken('');
        final openUri = Uri.parse(server.address!);
        expect(openUri.hasQuery, isFalse);
        final noTokenInitialize = await post(
          openUri,
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'initialize',
            'params': {'protocolVersion': '2025-06-18'},
          }),
        );
        final status = await server.handleRpcForTest({
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {'name': 'mcp_status', 'arguments': <String, dynamic>{}},
        });
        final statusPayload = jsonDecode(
            (status!['result']['content'] as List).single['text'] as String);
        expect(statusPayload['bindHost'], '127.0.0.1');
        expect(statusPayload['lanEnabled'], isFalse);
        expect(statusPayload['tokenRequired'], isFalse);
        final logs = await server.handleRpcForTest({
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': {
            'name': 'mcp_logs',
            'arguments': {'limit': 10}
          },
        });
        expect(logs!['result']['isError'], isFalse);
        expect((logs['result']['content'] as List).single['text'],
            contains('initialize'));
        return (
          openByDefault,
          initialize,
          initialized,
          listed,
          noTokenInitialize,
        );
      } finally {
        client.close(force: true);
        await server.stop();
        HttpOverrides.global = previousOverrides;
      }
    });

    expect(result!.$1.$1, HttpStatus.ok);
    expect(result.$2.$1, HttpStatus.ok);
    expect(jsonDecode(result.$2.$2)['result']['serverInfo']['name'],
        'pica-comic-debug');
    expect(result.$3.$1, HttpStatus.accepted);
    expect(result.$3.$2, isEmpty);
    expect(result.$4.$1, HttpStatus.ok);
    final tools = jsonDecode(result.$4.$2)['result']['tools'] as List;
    expect(tools, isNotEmpty);
    expect(result.$5.$1, HttpStatus.ok);
    expect(McpDebugServer.instance.logs, isNotEmpty);
  });

  test('MCP log formatting includes params and results and filters cleanly',
      () {
    final now = DateTime(2026, 12, 25, 18, 0, 0);
    final entries = [
      McpDebugLogEntry(
          time: now,
          client: '127.0.0.1',
          httpMethod: 'POST',
          rpcMethod: 'tools/call',
          tool: 'app_tap',
          status: 200,
          durationMs: 12,
          paramsSummary: '{"nodeId":3}',
          resultSummary: '{"ok":true}'),
      McpDebugLogEntry(
          time: now.add(const Duration(seconds: 1)),
          client: '127.0.0.1',
          httpMethod: 'POST',
          rpcMethod: 'tools/call',
          tool: 'app_open',
          status: 200,
          durationMs: 8,
          paramsSummary: '{"target":"logs"}',
          error: 'unknown target'),
    ];
    final text = formatMcpLogsForExport(entries);
    expect(text, contains('app_tap'));
    expect(text, contains('参数: {"nodeId":3}'));
    expect(text, contains('错误: unknown target'));
    expect(filterMcpDebugLogs(logs: entries, onlyFailed: true), hasLength(1));
    expect(filterMcpDebugLogs(logs: entries, onlyFailed: false), hasLength(1));
    expect(filterMcpDebugLogs(logs: entries, query: 'nodeid'), hasLength(1));
  });

  testWidgets(
      'MCP setting opens page without enabling and page shows inline switch',
      (tester) async {
    AppTranslation.translations = const {'zh_TW': {}, 'en_US': {}};
    SharedPreferences.setMockInitialValues({});
    final server = McpDebugServer.instance;
    await server.stop();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ListView(children: const [McpDebugSetting()])),
    ));
    await tester.pump();
    expect(server.running, isFalse);
    await tester.tap(find.byKey(const Key('mcp-debug-setting')));
    await tester.pumpAndSettle();

    expect(find.byType(McpDebugSettingsPage), findsOneWidget);
    expect(find.byKey(const Key('mcp-debug-page-switch')), findsOneWidget);
    expect(server.running, isFalse);
    expect(
        tester
            .widget<Switch>(find.byKey(const Key('mcp-debug-page-switch')))
            .value,
        isFalse);
  });

  testWidgets('MCP setting switch follows state changed from its own page',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final server = McpDebugServer.instance;
    await tester.runAsync(() async {
      await server.stop();
      await server.start();
    });
    addTearDown(() async {
      await tester.runAsync(() => server.stop());
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ListView(children: const [McpDebugSetting()])),
    ));
    await tester.pump();
    expect(tester.widget<Switch>(find.byKey(const Key('mcp-debug-switch'))).value,
        isTrue);

    // Open the page, stop the server from its inline switch, then return.
    await tester.tap(find.byKey(const Key('mcp-debug-setting')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => server.stop());
    await tester.pump();
    expect(
        tester
            .widget<Switch>(find.byKey(const Key('mcp-debug-page-switch')))
            .value,
        isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(server.running, isFalse);
    expect(tester.widget<Switch>(find.byKey(const Key('mcp-debug-switch'))).value,
        isFalse,
        reason: 'the settings switch must reflect the state changed on the MCP page');
    expect(tester.takeException(), isNull);
  });

  test('MCP advertises the diagnostics, refresh and verification tools', () async {
    final listed = await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 90,
      'method': 'tools/list',
    });
    final tools = (listed?['result']['tools'] as List).cast<Map>();
    final names = tools.map((tool) => tool['name']).toSet();
    expect(names,
        containsAll(['app_diagnostics', 'app_refresh', 'app_cloudflare_verify']));
    final diagnostics = tools.firstWhere(
        (tool) => tool['name'] == 'app_diagnostics');
    expect(diagnostics['inputSchema']['properties'].containsKey('probe'), isTrue);
  });

  test('app_diagnostics returns readCache telemetry without probing', () async {
    SourceNetworkPolicy.instance.recordRequest(
      sourceKey: 'hanime',
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.other,
      outcome: SourceRequestOutcome.success,
      duration: Duration.zero,
    );
    final response = await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 91,
      'method': 'tools/call',
      'params': {'name': 'app_diagnostics', 'arguments': {'probe': false}},
    });
    final payload =
        jsonDecode(response!['result']['content'][0]['text'] as String)
            as Map<String, dynamic>;
    expect(payload['ok'], isTrue);
    expect(payload['probe'], isFalse);
    final hanime =
        (payload['telemetry'] as Map)['hanime'] as Map<String, dynamic>;
    final readCache =
        (hanime['requestTelemetry'] as Map)['readCache'] as Map<String, dynamic>;
    expect(readCache['hits'], greaterThanOrEqualTo(1));
    expect(readCache.containsKey('hitRate'), isTrue);
    expect(payload['report'] as String, contains('请求统计'));
  });

  test('app_refresh drives the registered page controller and reports misses',
      () async {
    var refreshed = 0;
    final controller = StateController.putSimpleController(() {}, 'McpTestTag',
        refresh: () => refreshed++);
    addTearDown(controller.dispose);
    final hit = jsonDecode((await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 92,
      'method': 'tools/call',
      'params': {
        'name': 'app_refresh',
        'arguments': {'tag': 'McpTestTag'}
      },
    }))!['result']['content'][0]['text'] as String) as Map<String, dynamic>;
    expect(hit['ok'], isTrue);
    expect(refreshed, 1);
    final mapped =
        jsonDecode((await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 93,
      'method': 'tools/call',
      'params': {
        'name': 'app_refresh',
        'arguments': {'source': 'hanime'}
      },
    }))!['result']['content'][0]['text'] as String) as Map<String, dynamic>;
    expect(mapped['tag'], 'Hanime');
    final miss = jsonDecode((await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 94,
      'method': 'tools/call',
      'params': {
        'name': 'app_refresh',
        'arguments': {'tag': 'NoSuchPage'}
      },
    }))!['result']['content'][0]['text'] as String) as Map<String, dynamic>;
    expect(miss['ok'], isFalse);
    expect(miss['message'], contains('刷新控制器'));
  });

  test('app_cloudflare_verify validates arguments before opening any page',
      () async {
    final response = await McpDebugServer.instance.handleRpcForTest({
      'jsonrpc': '2.0',
      'id': 95,
      'method': 'tools/call',
      'params': {'name': 'app_cloudflare_verify', 'arguments': {}},
    });
    final payload =
        jsonDecode(response!['result']['content'][0]['text'] as String)
            as Map<String, dynamic>;
    expect(payload['ok'], isFalse);
    expect(payload['message'], contains('source'));
  });
}

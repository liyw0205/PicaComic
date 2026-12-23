import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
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
    expect(names, containsAll([
      'app_status',
      'app_ui_snapshot',
      'app_tap',
      'app_type',
      'webview_open',
      'webview_eval',
      'webview_screenshot',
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

  testWidgets('MCP can inspect and tap a real Flutter control',
      (tester) async {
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

    final snapshot = await tester.runAsync(() =>
        McpDebugServer.instance.handleRpcForTest({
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

    final tap = await tester.runAsync(() =>
        McpDebugServer.instance.handleRpcForTest({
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

  testWidgets('MCP HTTP endpoint authenticates and answers JSON-RPC',
      (tester) async {
    final server = McpDebugServer.instance;
    final result = await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final client = HttpClient();
      try {
        final address = await server.start();
        expect(address, isNotNull);
        final uri = Uri.parse(address!);
        expect(uri.host, '127.0.0.1');
        expect(uri.queryParameters['token'], isNotEmpty);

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

        final unauthorized =
            await post(uri.replace(queryParameters: const {}), '{}');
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
          'params': {'name': 'mcp_logs', 'arguments': {'limit': 10}},
        });
        expect(logs!['result']['isError'], isFalse);
        expect((logs['result']['content'] as List).single['text'],
            contains('initialize'));
        return (
          unauthorized,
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

    expect(result!.$1.$1, HttpStatus.unauthorized);
    expect(result.$2.$1, HttpStatus.ok);
    expect(
        jsonDecode(result.$2.$2)['result']['serverInfo']['name'],
        'pica-comic-debug');
    expect(result.$3.$1, HttpStatus.accepted);
    expect(result.$3.$2, isEmpty);
    expect(result.$4.$1, HttpStatus.ok);
    final tools = jsonDecode(result.$4.$2)['result']['tools'] as List;
    expect(tools, isNotEmpty);
    expect(result.$5.$1, HttpStatus.ok);
    expect(McpDebugServer.instance.logs, isNotEmpty);
  });
}

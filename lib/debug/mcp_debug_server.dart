import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/pages/accounts_page.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/pages/iwara/login.dart' as iwara_login;
import 'package:pica_comic/network/nhentai_network/login.dart' as nh_login;
import 'package:pica_comic/debug/mcp_route_observer.dart';
import 'package:pica_comic/debug/mcp_webview_session.dart';
import 'package:pica_comic/debug/mcp_site_cookies.dart';
import 'package:pica_comic/debug/frame_timing_probe.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/tools/source_health_checker.dart';
import 'package:pica_comic/pages/category_page.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/pages/iwara/browse_page.dart';
import 'package:pica_comic/pages/iwara/video_page.dart';
import 'package:pica_comic/pages/jable/browse_page.dart';
import 'package:pica_comic/pages/jable/video_page.dart';
import 'package:pica_comic/pages/logs_page.dart';
import 'package:pica_comic/pages/mcp_webview_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/tools/mcp_debug_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';

const mcpDebugPreferredPort = 38601;
const _mcpTokenKey = 'mcp_debug_token';
const _mcpPortKey = 'mcp_debug_port';
const _mcpMaxLogs = 300;

class McpDebugLogEntry {
  const McpDebugLogEntry({
    required this.time,
    required this.client,
    required this.httpMethod,
    required this.status,
    required this.durationMs,
    this.rpcMethod,
    this.tool,
    this.error,
    this.paramsSummary,
    this.resultSummary,
  });

  final DateTime time;
  final String client;
  final String httpMethod;
  final String? rpcMethod;
  final String? tool;
  final int status;
  final int durationMs;
  final String? error;
  final String? paramsSummary;
  final String? resultSummary;

  String get actionLabel => tool ?? rpcMethod ?? httpMethod;

  Map<String, dynamic> toJson() => {
        'time': time.toIso8601String(),
        'client': client,
        'httpMethod': httpMethod,
        'rpcMethod': rpcMethod,
        'tool': tool,
        'status': status,
        'durationMs': durationMs,
        if (error != null && error!.isNotEmpty) 'error': error,
        if (paramsSummary != null && paramsSummary!.isNotEmpty)
          'params': paramsSummary,
        if (resultSummary != null && resultSummary!.isNotEmpty)
          'result': resultSummary,
      };

  /// Human-readable line for copy/export, similar to the main app logs.
  String get formattedLine {
    final buffer = StringBuffer()
      ..write('[$time] $actionLabel')
      ..write(
          ' ($httpMethod${rpcMethod != null && tool != null ? ' $rpcMethod' : ''})')
      ..write(' -> $status');
    buffer.write(' · ${durationMs}ms');
    if (client.isNotEmpty) buffer.write(' · 来源 $client');
    if (paramsSummary != null && paramsSummary!.isNotEmpty) {
      buffer.write('\n  参数: $paramsSummary');
    }
    if (error != null && error!.isNotEmpty) {
      buffer.write('\n  错误: $error');
    } else if (resultSummary != null && resultSummary!.isNotEmpty) {
      buffer.write('\n  结果: $resultSummary');
    }
    return buffer.toString();
  }
}

/// Formats MCP request logs for export/copy as readable plain text.
String formatMcpLogsForExport(Iterable<McpDebugLogEntry> entries) {
  final lines = entries
      .toList()
      .reversed
      .map((entry) => entry.formattedLine)
      .join('\n\n');
  return 'PicaComic MCP 请求日志（共 ${entries.length} 条，导出时间 ${DateTime.now().toIso8601String()}）\n\n$lines\n';
}

/// Starts or stops the local MCP server together with its Android notification.
class McpDebugManager {
  McpDebugManager._();

  /// Initializes the native bridge but never restores a previous "enabled"
  /// state. MCP is intentionally session-only: opening the app must not
  /// expose a debug server until the user turns it on again.
  static Future<void> initialize() async {
    if (appdata.settings[mcpDebugSettingIndex] != '0') {
      appdata.settings[mcpDebugSettingIndex] = '0';
      await appdata.updateSettings(false);
    }
    await McpDebugPlatform.init(onStop: () async {
      await McpDebugServer.instance.stop();
      if (App.isAndroid) await McpDebugPlatform.stop();
    });
  }

  static Future<bool> setEnabled(bool enabled) async {
    // Keep the persisted flag off; running state lives in memory only.
    appdata.settings[mcpDebugSettingIndex] = '0';
    await appdata.updateSettings(false);
    if (!enabled) {
      await McpDebugServer.instance.stop();
      if (App.isAndroid) await McpDebugPlatform.stop();
      return true;
    }
    final address = await McpDebugServer.instance.start();
    if (address == null) {
      await McpDebugServer.instance.stop();
      if (App.isAndroid) await McpDebugPlatform.stop();
      return false;
    }
    unawaited(McpSiteCookieController.instance.resetForMcpStart());
    if (App.isAndroid) await McpDebugPlatform.start(address);
    return true;
  }

  static Future<bool> setLanEnabled(bool enabled, {bool restart = true}) async {
    appdata.settings[mcpDebugLanSettingIndex] = enabled ? '1' : '0';
    await appdata.updateSettings(false);
    if (!restart) return true;
    if (!McpDebugServer.instance.running) return true;
    final address = await McpDebugServer.instance.restart();
    if (address == null) return false;
    if (App.isAndroid) await McpDebugPlatform.update(address);
    return true;
  }

  /// Invoked by Android when the notification's close action is tapped.
  static Future<void> stopFromNotification() async {
    await McpDebugServer.instance.stop();
    await McpDebugPlatform.stop();
  }

  static Future<void> restartServer() async {
    final server = McpDebugServer.instance;
    if (!server.running) return;
    final address = await server.restart();
    if (address != null && App.isAndroid) {
      await McpDebugPlatform.update(address);
    }
  }

  static Future<bool> requestNotificationPermission() async {
    if (!App.isAndroid) return true;
    await notifications.init();
    return await notifications.requestPermission() ?? false;
  }
}

/// Local, bearer-token protected MCP endpoint.
///
/// It implements the Streamable HTTP JSON-RPC subset needed by MCP clients:
/// initialize, tools/list, tools/call and ping. Responses are JSON rather than
/// SSE, which is valid for Streamable HTTP servers that have no server-pushed
/// messages.
class McpDebugServer extends ChangeNotifier {
  McpDebugServer._();

  static final instance = McpDebugServer._();

  HttpServer? _server;
  String? _token;
  String? _bindHost;
  int? _port;
  String? _address;
  String? _error;
  Timer? _addressRefresh;
  SemanticsHandle? _semantics;
  Future<String?>? _starting;
  List<String> _lanIps = const [];
  final List<McpDebugLogEntry> _logs = [];

  bool get running => _server != null;
  String? get address => _address;
  String? get host => running ? '127.0.0.1' : null;
  String? get bindHost => _bindHost;
  int? get port => _port;
  String? get error => _error;
  String? get token => _token;
  bool get tokenRequired => (_token ?? '').isNotEmpty;
  bool get lanEnabled => appdata.settings[mcpDebugLanSettingIndex] == '1';
  List<String> get lanAddresses => List.unmodifiable([
        if (running && lanEnabled && _port != null)
          for (final ip in _lanIps) _buildAddress(ip, _port!, _token)!,
      ]);
  List<McpDebugLogEntry> get logs => List.unmodifiable(_logs);

  Future<String?> start() {
    if (running) return Future.value(_address);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<String?> _start() async {
    _error = null;
    notifyListeners();
    try {
      final preferences = await SharedPreferences.getInstance();
      // Token defaults to empty (no auth required) unless the user sets one.
      final token = preferences.getString(_mcpTokenKey) ?? '';
      final savedPort = preferences.getInt(_mcpPortKey);
      final lan = lanEnabled;
      final bindHost = lan ? '0.0.0.0' : '127.0.0.1';
      final server = await _bind(savedPort,
          lan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4);
      _server = server;
      _token = token;
      _port = server.port;
      await preferences.setInt(_mcpPortKey, server.port);
      _bindHost = bindHost;
      _lanIps = lan ? await _findLanAddresses() : const [];
      _address = _buildAddress('127.0.0.1', server.port, token);
      _semantics ??= WidgetsBinding.instance.ensureSemantics();
      _addressRefresh?.cancel();
      _addressRefresh = Timer.periodic(const Duration(seconds: 15), (_) {
        unawaited(_refreshAddress());
      });
      server.listen(_handleHttp, onError: (Object error) {
        if (running) {
          _error = error.toString();
          notifyListeners();
        }
      });
      _appendLog(McpDebugLogEntry(
        time: DateTime.now(),
        client: '',
        httpMethod: 'LIFECYCLE',
        rpcMethod: 'start',
        status: HttpStatus.ok,
        durationMs: 0,
        resultSummary: 'listening on $bindHost:${server.port}',
      ));
      notifyListeners();
      return _address;
    } catch (error) {
      _error = error.toString();
      Log.warning('MCP', 'Could not start debug server: ${error.runtimeType}');
      notifyListeners();
      return null;
    }
  }

  Future<HttpServer> _bind(int? savedPort, InternetAddress bindAddress) async {
    final candidates = <int>{
      if (savedPort != null && savedPort > 0) savedPort,
      mcpDebugPreferredPort,
      0,
    };
    Object? lastError;
    for (final candidate in candidates) {
      try {
        return await HttpServer.bind(bindAddress, candidate, shared: false);
      } catch (error) {
        lastError = error;
      }
    }
    throw StateError('无法绑定 MCP 端口: $lastError');
  }

  Future<void> _refreshAddress() async {
    if (!running) return;
    final next = lanEnabled ? await _findLanAddresses() : const <String>[];
    if (_sameAddresses(next, _lanIps)) return;
    _lanIps = next;
    notifyListeners();
  }

  static bool _sameAddresses(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String? _buildAddress(String host, int port, String? token) {
    return Uri(
      scheme: 'http',
      host: host,
      port: port,
      path: '/mcp',
      queryParameters: token == null || token.isEmpty ? null : {'token': token},
    ).toString();
  }

  Future<String?> setToken(String token) async {
    final normalized = token.trim();
    if (normalized.length > 512 ||
        normalized.contains(RegExp(r'[\s\x00-\x1f]'))) {
      throw const FormatException('Token 不能包含空白或控制字符');
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_mcpTokenKey, normalized);
    _token = normalized;
    if (running && _port != null) {
      _address = _buildAddress('127.0.0.1', _port!, normalized);
      if (App.isAndroid) await McpDebugPlatform.update(_address!);
    }
    notifyListeners();
    return _address;
  }

  Future<String?> restart() async {
    if (!running) return start();
    await stop();
    return start();
  }

  Future<void> stop() async {
    _addressRefresh?.cancel();
    _addressRefresh = null;
    final server = _server;
    final wasRunning = server != null;
    _server = null;
    await server?.close(force: true);
    _semantics?.dispose();
    _semantics = null;
    _address = null;
    _bindHost = null;
    _port = null;
    _token = null;
    _lanIps = const [];
    _error = null;
    if (wasRunning) {
      _appendLog(McpDebugLogEntry(
        time: DateTime.now(),
        client: '',
        httpMethod: 'LIFECYCLE',
        rpcMethod: 'stop',
        status: HttpStatus.ok,
        durationMs: 0,
      ));
    }
    notifyListeners();
  }

  static Future<String> savedToken() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_mcpTokenKey) ?? '';
  }

  void clearLogs() {
    _logs.clear();
    notifyListeners();
  }

  static Future<List<String>> _findLanAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      final candidates = <(int, String)>[];
      final seen = <String>{};
      for (final interface in interfaces) {
        final name = interface.name.toLowerCase();
        var priority = 30;
        if (name.contains('wlan') || name.contains('wifi')) {
          priority = 0;
        } else if (name.contains('eth')) {
          priority = 10;
        } else if (name.contains('rmnet')) {
          priority = 20;
        }
        if (name.contains('tun') ||
            name.contains('tap') ||
            name.contains('ppp')) {
          priority = 40;
        }
        for (final address in interface.addresses) {
          if (address.isLoopback ||
              address.isLinkLocal ||
              address.rawAddress.length != 4) {
            continue;
          }
          if (seen.add(address.address)) {
            candidates.add((priority, address.address));
          }
        }
      }
      candidates.sort((a, b) => a.$1.compareTo(b.$1));
      return candidates.map((entry) => entry.$2).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _handleHttp(HttpRequest request) async {
    final started = DateTime.now();
    final client = request.connectionInfo?.remoteAddress.address ?? '';
    String? rpcMethod;
    String? tool;
    String? logError;
    String? paramsSummary;
    String? resultSummary;
    request.response.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Headers',
          'Content-Type, Authorization, MCP-Protocol-Version')
      ..set('Access-Control-Allow-Methods', 'POST, OPTIONS');
    try {
      if (request.method == 'OPTIONS') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }
      if (!_authorized(request)) {
        logError = 'Unauthorized';
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'jsonrpc': '2.0',
          'error': {'code': -32001, 'message': 'Unauthorized'},
        }));
        await request.response.close();
        return;
      }
      if (request.uri.path != '/mcp') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      if (request.method == 'GET') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        request.response.headers.set('Allow', 'POST, OPTIONS');
        await request.response.close();
        return;
      }
      if (request.method != 'POST') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        request.response.headers.set('Allow', 'POST, OPTIONS');
        await request.response.close();
        return;
      }
      final contentLength = request.contentLength;
      if (contentLength > 2 * 1024 * 1024) {
        request.response.statusCode = HttpStatus.requestEntityTooLarge;
        await request.response.close();
        return;
      }
      final body = await utf8.decoder.bind(request).join();
      Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        logError = 'Parse error';
        request.response.headers.contentType = ContentType.json;
        request.response
            .write(jsonEncode(_rpcError(null, -32700, 'Parse error')));
        await request.response.close();
        return;
      }
      Object? response;
      if (decoded is List) {
        response = [];
        final summaries = <String>[];
        for (final item in decoded) {
          if (item is Map) {
            final requestMap = Map<String, dynamic>.from(item);
            final info = _rpcInfo(requestMap);
            rpcMethod ??= info.$1;
            tool ??= info.$2;
            paramsSummary ??= _summarizeParams(requestMap['params']);
            final result = await _handleRpc(requestMap);
            if (result != null) {
              (response as List).add(result);
              summaries.add(_summarizeResult(result));
            }
          }
        }
        resultSummary = summaries.join(' | ');
      } else if (decoded is Map) {
        final requestMap = Map<String, dynamic>.from(decoded);
        final info = _rpcInfo(requestMap);
        rpcMethod = info.$1;
        tool = info.$2;
        paramsSummary = _summarizeParams(requestMap['params']);
        response = await _handleRpc(requestMap);
        if (response != null) resultSummary = _summarizeResult(response);
      } else {
        response = _rpcError(null, -32600, 'Invalid Request');
      }
      final responseError = _responseError(response);
      if (responseError != null) logError = responseError;
      if (response == null) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.json;
      request.response.headers.set('MCP-Protocol-Version', '2025-06-18');
      request.response.write(jsonEncode(response));
      await request.response.close();
    } catch (error) {
      logError = error.runtimeType.toString();
      Log.warning('MCP', 'Request failed: ${error.runtimeType}');
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(
            _rpcError(null, -32603, 'Internal error: ${error.runtimeType}')));
        await request.response.close();
      } catch (_) {
        // The socket was already closed.
      }
    } finally {
      if (request.method != 'OPTIONS') {
        _appendLog(McpDebugLogEntry(
          time: started,
          client: client,
          httpMethod: request.method,
          rpcMethod: rpcMethod,
          tool: tool,
          status: request.response.statusCode,
          durationMs: DateTime.now().difference(started).inMilliseconds,
          error: logError,
          paramsSummary: paramsSummary,
          resultSummary: resultSummary,
        ));
      }
    }
  }

  static String? _summarizeParams(Object? params) {
    if (params == null) return null;
    if (params is Map) {
      final args = params['arguments'];
      if (args is Map) {
        if (args.isEmpty) return '无参数';
        final text = jsonEncode(args);
        return text.length > 400 ? '${text.substring(0, 400)}…' : text;
      }
      final rest = Map.of(params)..remove('name');
      if (rest.isEmpty && params['name'] != null) return null;
      final text = jsonEncode(rest.isEmpty ? params : rest);
      return text.length > 400 ? '${text.substring(0, 400)}…' : text;
    }
    final text = params.toString();
    return text.length > 400 ? '${text.substring(0, 400)}…' : text;
  }

  static String _summarizeResult(Object? response) {
    if (response is List) {
      return response.map(_summarizeResult).take(4).join(' | ');
    }
    if (response is Map) {
      final error = response['error'];
      if (error is Map) return '错误: ${error['message']}';
      final result = response['result'];
      if (result is Map) {
        if (result.containsKey('tools') && result['tools'] is List) {
          return '返回 ${(result['tools'] as List).length} 个工具';
        }
        if (result['content'] is List) {
          final content = result['content'] as List;
          if (content.isNotEmpty && content.first is Map) {
            final text = content.first['text']?.toString() ?? '';
            final clean = text.replaceAll('\n', ' ');
            final prefix = result['isError'] == true ? '失败: ' : '';
            return '$prefix$clean'.length > 240
                ? '${'$prefix$clean'.substring(0, 240)}…'
                : '$prefix$clean';
          }
        }
        return jsonEncode(result);
      }
      if (result != null) {
        final text = result.toString();
        return text.length > 200 ? '${text.substring(0, 200)}…' : text;
      }
    }
    final text = response?.toString() ?? '';
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }

  static (String?, String?) _rpcInfo(Map<String, dynamic> request) {
    final method = request['method'];
    final rpcMethod = method is String ? method : null;
    String? tool;
    if (rpcMethod == 'tools/call') {
      final params = request['params'];
      if (params is Map) {
        final name = params['name'];
        if (name is String) tool = name;
      }
    }
    return (rpcMethod, tool);
  }

  static String? _responseError(Object? response) {
    if (response is! Map) return null;
    final error = response['error'];
    if (error is Map) return error['message']?.toString();
    final result = response['result'];
    if (result is Map && result['isError'] == true) {
      final content = result['content'];
      if (content is List && content.isNotEmpty && content.first is Map) {
        return content.first['text']?.toString();
      }
      return 'Tool error';
    }
    return null;
  }

  void _appendLog(McpDebugLogEntry entry) {
    _logs.add(entry);
    while (_logs.length > _mcpMaxLogs) {
      _logs.removeAt(0);
    }
    final target = entry.tool ?? entry.rpcMethod ?? entry.httpMethod;
    final suffix = entry.error == null ? '' : ' error=${entry.error}';
    Log.info(
      'MCP',
      '${entry.httpMethod} $target ${entry.status} ${entry.durationMs}ms '
          'client=${entry.client}$suffix',
    );
    notifyListeners();
  }

  bool _authorized(HttpRequest request) {
    final token = _token;
    if (token == null) return false;
    if (token.isEmpty) return true;
    final queryToken = request.uri.queryParameters['token'] ?? '';
    final header = request.headers.value('authorization') ?? '';
    final supplied =
        header.startsWith('Bearer ') ? header.substring(7) : queryToken;
    if (supplied.length != token.length) return false;
    var difference = 0;
    for (var i = 0; i < token.length; i++) {
      difference |= supplied.codeUnitAt(i) ^ token.codeUnitAt(i);
    }
    return difference == 0;
  }

  Map<String, dynamic> _rpcError(Object? id, int code, String message) => {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      };

  Future<Map<String, dynamic>?> _handleRpc(Map<String, dynamic> request) async {
    final method = request['method'];
    final id = request['id'];
    final params = request['params'];
    if (method is! String) {
      return id == null ? null : _rpcError(id, -32600, 'Invalid Request');
    }
    if (id == null) {
      // notifications/initialized and cancelled requests need no response.
      return null;
    }
    try {
      switch (method) {
        case 'initialize':
          final requested = params is Map ? params['protocolVersion'] : null;
          return _rpcResult(id, {
            'protocolVersion': requested is String && requested.isNotEmpty
                ? requested
                : '2025-06-18',
            'capabilities': {
              'tools': {'listChanged': false},
            },
            'serverInfo': {
              'name': 'pica-comic-debug',
              'version': appVersion,
            },
            'instructions':
                '在本地调试 Pica Comic。app_* 工具控制应用，webview_* 工具操作当前 WebView 调试页面。',
          });
        case 'ping':
          return _rpcResult(id, {});
        case 'tools/list':
          return _rpcResult(id, {'tools': _toolDefinitions});
        case 'tools/call':
          final map = params is Map
              ? Map<String, dynamic>.from(params)
              : <String, dynamic>{};
          final name = map['name'];
          final arguments = map['arguments'] is Map
              ? Map<String, dynamic>.from(map['arguments'] as Map)
              : <String, dynamic>{};
          if (name is! String) {
            return _rpcError(id, -32602, 'Missing tool name');
          }
          final result = await _callTool(name, arguments);
          return _rpcResult(id, result);
        case 'resources/list':
          return _rpcResult(id, {'resources': []});
        case 'prompts/list':
          return _rpcResult(id, {'prompts': []});
        default:
          return _rpcError(id, -32601, 'Method not found: $method');
      }
    } catch (error) {
      return _rpcError(id, -32603, error.toString());
    }
  }

  static Map<String, dynamic> _rpcResult(Object? id, Object? result) => {
        'jsonrpc': '2.0',
        'id': id,
        'result': result,
      };

  static Map<String, dynamic> _objectSchema(
          {required Map<String, dynamic> properties,
          List<String> required = const []}) =>
      {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
        'additionalProperties': false,
      };

  static Map<String, dynamic> _stringProperty(String description) =>
      {'type': 'string', 'description': description};

  static Map<String, dynamic> _integerProperty(String description,
          {int? minimum, int? maximum}) =>
      {
        'type': 'integer',
        'description': description,
        if (minimum != null) 'minimum': minimum,
        if (maximum != null) 'maximum': maximum,
      };

  List<Map<String, dynamic>> get _toolDefinitions => [
        {
          'name': 'app_status',
          'description': '查看当前路由、屏幕尺寸、来源开关、日志和 WebView 状态。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'app_ui_snapshot',
          'description': '读取当前 Flutter UI 的可访问性语义节点，用于定位控件。',
          'inputSchema': _objectSchema(properties: {
            'maxNodes': _integerProperty('最多返回节点数', minimum: 1, maximum: 1000),
          }),
        },
        {
          'name': 'app_tap',
          'description': '通过文本、标识或节点 id 触发 UI 点击。',
          'inputSchema': _objectSchema(properties: {
            'label': _stringProperty('节点文本，优先精确匹配'),
            'id': _integerProperty('语义节点 id'),
            'contains': {'type': 'boolean', 'description': '是否按包含文本匹配'},
            'longPress': {'type': 'boolean', 'description': '是否执行长按'},
            'x': {'type': 'number', 'description': '逻辑像素横坐标（传入时按坐标真实点击）'},
            'y': {'type': 'number', 'description': '逻辑像素纵坐标（与 x 一起传入）'},
          }),
        },
        {
          'name': 'app_swipe',
          'description': '按逻辑像素坐标执行真实滑动手势（可拉开/关闭抽屉、滑动页面）。',
          'inputSchema': _objectSchema(
            properties: {
              'x1': {'type': 'number', 'description': '起点横坐标'},
              'y1': {'type': 'number', 'description': '起点纵坐标'},
              'x2': {'type': 'number', 'description': '终点横坐标'},
              'y2': {'type': 'number', 'description': '终点纵坐标'},
              'durationMs':
                  _integerProperty('滑动时长毫秒，默认 300', minimum: 50, maximum: 2000),
            },
            required: ['x1', 'y1', 'x2', 'y2'],
          ),
        },
        {
          'name': 'app_screenshot',
          'description': '截取当前 App Flutter 页面画面并返回 PNG 图片，便于直接查看界面状态。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'app_routes',
          'description': '查看当前根导航器与弹层的路由栈状态，便于排查多层页面叠加问题。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'app_webview_eval',
          'description':
              '在当前 App 页面内嵌的登录 WebView（如 Iwara 登录页内嵌浏览器）执行 JS 并返回结果，不影响页面。',
          'inputSchema': _objectSchema(
            properties: {'source': _stringProperty('JS 表达式或脚本')},
            required: ['source'],
          ),
        },
        {
          'name': 'app_type',
          'description': '在文本输入框中替换输入文字。',
          'inputSchema': _objectSchema(properties: {
            'text': _stringProperty('要输入的文字'),
            'label': _stringProperty('输入框文本或提示'),
            'id': _integerProperty('语义节点 id'),
          }, required: [
            'text'
          ]),
        },
        {
          'name': 'app_scroll',
          'description': '滚动当前页面或指定语义节点。',
          'inputSchema': _objectSchema(properties: {
            'direction': {
              'type': 'string',
              'enum': ['up', 'down', 'left', 'right'],
              'description': '滚动方向',
            },
            'count': _integerProperty('滚动次数', minimum: 1, maximum: 10),
            'label': _stringProperty('目标节点文本'),
            'id': _integerProperty('语义节点 id'),
          }, required: [
            'direction'
          ]),
        },
        {
          'name': 'app_open',
          'description':
              '打开应用页面：home/settings/accounts/login/iwara_favorites/sources/logs/categories/jable/iwara/jable_search/iwara_search/search/source_video/webview。',
          'inputSchema': _objectSchema(properties: {
            'target': _stringProperty('页面名称'),
            'keyword': _stringProperty('搜索关键词，或 source_video 的视频 id'),
            'url': _stringProperty('webview 页面初始 URL'),
            'source': _stringProperty(
                'source_video 的来源 jable/iwara，或 login 的来源 iwara/nhentai'),
          }, required: [
            'target'
          ]),
        },
        {
          'name': 'app_back',
          'description': '返回上一页。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'app_set_source_enabled',
          'description': '启用或关闭指定内置来源。',
          'inputSchema': _objectSchema(properties: {
            'source': {
              'type': 'string',
              'enum': ['jable', 'iwara', 'hanime', 'missav', 'rule34video'],
              'description': '来源 key',
            },
            'enabled': {'type': 'boolean', 'description': '是否启用'},
          }, required: [
            'source',
            'enabled'
          ]),
        },
        {
          'name': 'app_logs',
          'description': '读取最近的应用日志。',
          'inputSchema': _objectSchema(properties: {
            'limit': _integerProperty('最多返回条数', minimum: 1, maximum: 500),
          }),
        },
        {
          'name': 'app_diagnostics',
          'description': '直接返回诊断报告与请求统计（含各源 readCache 命中率、传输/回退链），'
              '等价于「源健康自检 → 复制诊断报告」，无需剪贴板。'
              'probe=true 时会重新探测各源可达性（会发起网络请求）。',
          'inputSchema': _objectSchema(properties: {
            'probe': {
              'type': 'boolean',
              'description': '是否重新执行各源健康探测，默认 false 只读现有统计',
            },
            'resetFrames': {
              'type': 'boolean',
              'description': '先清空帧率采样再返回，便于对一次滑动做干净的 A/B 测量',
            },
          }),
        },
        {
          'name': 'app_refresh',
          'description': '触发指定源浏览页的刷新（与用户下拉刷新走同一条路径，会绕过只读缓存）。'
              'source 取 hanime/jable/iwara/rule34video，或直接给页面注册的 tag。',
          'inputSchema': _objectSchema(properties: {
            'source': _stringProperty('来源 key：hanime/jable/iwara/rule34video'),
            'tag': _stringProperty('直接指定 SimpleController 的 tag'),
          }),
        },
        {
          'name': 'app_cloudflare_verify',
          'description': '对指定来源或 URL 启动 Cloudflare 验证流程并等待结果。'
              '能自动通过时直接返回 verified=true；需要人工点选时返回 needsUser=true，'
              '此时请把界面留给用户完成。',
          'inputSchema': _objectSchema(properties: {
            'source':
                _stringProperty('来源 key：missav/jable/hanime/iwara/rule34video'),
            'url': _stringProperty('直接指定需要验证的 URL'),
            'timeoutSeconds':
                _integerProperty('最长等待秒数', minimum: 5, maximum: 180),
          }),
        },
        {
          'name': 'mcp_status',
          'description': '查看 MCP 服务监听地址、Token 状态和局域网地址。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'mcp_logs',
          'description': '查看最近的 MCP 请求日志。',
          'inputSchema': _objectSchema(properties: {
            'limit': _integerProperty('最多返回条数', minimum: 1, maximum: 300),
          }),
        },
        {
          'name': 'mcp_set_token',
          'description': '设置 MCP Token；设置为空字符串时不使用 Token 校验。',
          'inputSchema': _objectSchema(properties: {
            'token': _stringProperty('Token，留空表示禁用校验'),
          }, required: [
            'token'
          ]),
        },
        {
          'name': 'mcp_set_lan',
          'description': '设置 MCP 局域网访问；关闭时仅监听 127.0.0.1，开启时监听 0.0.0.0。',
          'inputSchema': _objectSchema(properties: {
            'enabled': {'type': 'boolean', 'description': '是否允许局域网访问'},
          }, required: [
            'enabled'
          ]),
        },
        {
          'name': 'webview_open',
          'description': '打开或复用 WebView 调试页，并可选导航到 URL。',
          'inputSchema': _objectSchema(properties: {
            'url': _stringProperty('HTTP/HTTPS URL'),
            'useLoggedInData': {
              'type': 'boolean',
              'description':
                  '可选：是否让目标站点使用已登录账号数据（开启注入登录 Cookie，关闭移除；不传沿用调试页开关）',
            },
          }),
        },
        {
          'name': 'webview_navigate',
          'description': '在当前 WebView 调试页导航到 URL。',
          'inputSchema': _objectSchema(properties: {
            'url': _stringProperty('HTTP/HTTPS URL'),
            'useLoggedInData': {
              'type': 'boolean',
              'description':
                  '可选：是否让目标站点使用已登录账号数据（开启注入登录 Cookie，关闭移除；不传沿用调试页开关）',
            },
          }, required: [
            'url'
          ]),
        },
        {
          'name': 'webview_set_logged_in',
          'description':
              '设置指定已登录来源是否在 WebView 调试页使用已登录数据（等价于调试页弹窗开关；已加载页面需刷新后生效）。',
          'inputSchema': _objectSchema(properties: {
            'source': _stringProperty('来源 key（需已在账号管理页登录）'),
            'enabled': {'type': 'boolean', 'description': '是否使用该站点的已登录数据'},
          }, required: [
            'source',
            'enabled'
          ]),
        },
        {
          'name': 'webview_eval',
          'description': '在当前 WebView 中执行 JavaScript 并返回结果。',
          'inputSchema': _objectSchema(properties: {
            'source': _stringProperty('JavaScript 表达式或脚本'),
          }, required: [
            'source'
          ]),
        },
        {
          'name': 'webview_click',
          'description': '在 WebView 中点击匹配 CSS selector 的元素。',
          'inputSchema': _objectSchema(properties: {
            'selector': _stringProperty('CSS selector'),
          }, required: [
            'selector'
          ]),
        },
        {
          'name': 'webview_text',
          'description': '获取当前网页正文文本。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'webview_html',
          'description': '获取当前网页 HTML。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'webview_cookies',
          'description': '获取当前 WebView 页面 URL 对应的 Cookie。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'webview_screenshot',
          'description': '截取当前 WebView 页面，返回 base64 图片。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'webview_back',
          'description': 'WebView 后退。',
          'inputSchema': _objectSchema(properties: {}),
        },
        {
          'name': 'webview_forward',
          'description': 'WebView 前进。',
          'inputSchema': _objectSchema(properties: {}),
        },
      ];

  Future<Map<String, dynamic>> _callTool(
      String name, Map<String, dynamic> arguments) async {
    try {
      switch (name) {
        case 'app_status':
          return _textTool(await _appStatus());
        case 'app_ui_snapshot':
          return _textTool(await _uiSnapshot(arguments));
        case 'app_tap':
          return _textTool(await _tap(arguments));
        case 'app_swipe':
          return _textTool(await _swipe(arguments));
        case 'app_screenshot':
          return await _appScreenshot();
        case 'app_routes':
          return _textTool(_appRoutes());
        case 'app_webview_eval':
          final controller =
              iwara_login.IwaraEmailLoginPage.debugActiveController;
          if (controller == null) {
            return _textTool(
                {'ok': false, 'message': '当前 App 内没有已注册的登录 WebView'});
          }
          final value = await controller.evaluateJavascript(
              source: _requiredString(arguments, 'source'));
          return _textTool({'ok': true, 'result': _jsonSafe(value)});
        case 'app_type':
          return _textTool(await _type(arguments));
        case 'app_scroll':
          return _textTool(await _scroll(arguments));
        case 'app_open':
          return _textTool(await _open(arguments));
        case 'app_back':
          final navigator = App.navigatorKey.currentState;
          if (navigator == null || !navigator.canPop()) {
            return _textTool({'ok': false, 'message': '当前没有可返回页面'});
          }
          await navigator.maybePop();
          await _settle();
          return _textTool({'ok': true, 'route': 'back'});
        case 'app_set_source_enabled':
          return _textTool(await _setSourceEnabled(arguments));
        case 'app_logs':
          return _textTool(_appLogs(arguments));
        case 'app_diagnostics':
          return _textTool(await _appDiagnostics(arguments));
        case 'app_refresh':
          return _textTool(await _appRefresh(arguments));
        case 'app_cloudflare_verify':
          return _textTool(await _appCloudflareVerify(arguments));
        case 'mcp_status':
          return _textTool(_mcpStatus());
        case 'mcp_logs':
          return _textTool(_mcpLogs(arguments));
        case 'mcp_set_token':
          return _textTool(await _setMcpToken(arguments));
        case 'mcp_set_lan':
          return _textTool(await _setMcpLan(arguments));
        case 'webview_open':
          final openUrl = arguments['url'] as String?;
          final openUseLogged = arguments['useLoggedInData'];
          final applied = <String>[];
          if (openUseLogged is bool &&
              openUrl != null &&
              openUrl.trim().isNotEmpty) {
            applied.addAll(await McpSiteCookieController.instance
                .applyForUrl(openUrl, openUseLogged));
          }
          await McpWebViewPage.open(initialUrl: openUrl);
          await _settle();
          return _textTool({
            ...await McpWebViewSession.instance.status(),
            if (openUseLogged is bool) 'appliedLoggedInSources': applied,
          });
        case 'webview_navigate':
          await McpSiteCookieController.instance.ready;
          final navUrl = _requiredString(arguments, 'url');
          final navUseLogged = arguments['useLoggedInData'];
          final applied = <String>[];
          if (navUseLogged is bool) {
            applied.addAll(await McpSiteCookieController.instance
                .applyForUrl(navUrl, navUseLogged));
          }
          await McpWebViewSession.instance.navigate(navUrl);
          await _settle();
          return _textTool({
            ...await McpWebViewSession.instance.status(),
            if (navUseLogged is bool) 'appliedLoggedInSources': applied,
          });
        case 'webview_set_logged_in':
          final sourceKey = _requiredString(arguments, 'source');
          final enabled = arguments['enabled'];
          if (enabled is! bool) throw ArgumentError('参数 enabled 必须是布尔值');
          final source = ComicSource.find(sourceKey);
          if (source == null || source.account == null || !source.isLogin) {
            return _textTool({'ok': false, 'message': '该来源不存在或尚未在账号管理页登录'});
          }
          final result = await McpSiteCookieController.instance
              .setSourceEnabled(source, enabled);
          return _textTool({
            'ok': !result.error,
            'source': sourceKey,
            'enabled': enabled,
            if (result.error) 'message': result.errorMessageWithoutNull,
            'hint': '若调试页面已加载，需刷新后才会使用新的登录状态',
          });
        case 'webview_eval':
          final value = await McpWebViewSession.instance
              .evaluate(_requiredString(arguments, 'source'));
          return _textTool(_jsonSafe(value));
        case 'webview_click':
          final selector = _requiredString(arguments, 'selector');
          final result = await McpWebViewSession.instance.evaluate('''
(() => {
  const element = document.querySelector(${jsonEncode(selector)});
  if (!element) return {ok: false, message: 'selector not found'};
  element.scrollIntoView({block: 'center', inline: 'center'});
  element.click();
  return {ok: true, tag: element.tagName, text: (element.innerText || element.value || '').slice(0, 200)};
})()
''');
          return _textTool(_jsonSafe(result));
        case 'webview_text':
          final value = await McpWebViewSession.instance
              .evaluate('(document.body && document.body.innerText) || ""');
          return _textTool({'text': _limitString('$value')});
        case 'webview_html':
          return _textTool(
              {'html': _limitString(await McpWebViewSession.instance.html())});
        case 'webview_cookies':
          return _textTool(await McpWebViewSession.instance.cookies());
        case 'webview_screenshot':
          final bytes = await McpWebViewSession.instance.screenshot();
          if (bytes == null) return _textTool({'ok': false, 'message': '截图失败'});
          return {
            'content': [
              {
                'type': 'image',
                'data': base64Encode(bytes),
                'mimeType': 'image/png',
              },
              {
                'type': 'text',
                'text': jsonEncode(await McpWebViewSession.instance.status()),
              },
            ],
            'isError': false,
          };
        case 'webview_back':
          final controller = McpWebViewSession.instance.controller;
          if (controller == null) throw StateError('WebView 调试页面未打开');
          if (await controller.canGoBack()) await controller.goBack();
          await _settle();
          return _textTool(await McpWebViewSession.instance.status());
        case 'webview_forward':
          final controller = McpWebViewSession.instance.controller;
          if (controller == null) throw StateError('WebView 调试页面未打开');
          if (await controller.canGoForward()) await controller.goForward();
          await _settle();
          return _textTool(await McpWebViewSession.instance.status());
        default:
          return _errorTool('未知工具: $name');
      }
    } catch (error) {
      return _errorTool(error.toString());
    }
  }

  static String _requiredString(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is! String || value.trim().isEmpty) {
      throw ArgumentError('缺少参数 $key');
    }
    return value;
  }

  static Object? _jsonSafe(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    try {
      return jsonDecode(jsonEncode(value));
    } catch (_) {
      return value.toString();
    }
  }

  static String _limitString(String value, {int limit = 200000}) =>
      value.length <= limit ? value : '${value.substring(0, limit)}\n…（已截断）';

  static Map<String, dynamic> _textTool(Object? value) {
    final text = value is String ? value : jsonEncode(value);
    return {
      'content': [
        {'type': 'text', 'text': _limitString(text)},
      ],
      'isError': false,
    };
  }

  static Map<String, dynamic> _errorTool(String message) => {
        'content': [
          {'type': 'text', 'text': message},
        ],
        'isError': true,
      };

  Future<void> _settle() =>
      Future<void>.delayed(const Duration(milliseconds: 250));

  static SemanticsOwner? _semanticsOwner() {
    for (final view in RendererBinding.instance.renderViews) {
      final owner = view.owner?.semanticsOwner;
      if (owner != null) return owner;
    }
    return null;
  }

  Future<Map<String, dynamic>> _appStatus() async {
    final media = ui.PlatformDispatcher.instance.implicitView;
    final mcp = _mcpStatus();
    return {
      'version': appVersion,
      'platform': Platform.operatingSystem,
      'mcp': mcp,
      'screen': media == null
          ? null
          : {
              'width': media.physicalSize.width / media.devicePixelRatio,
              'height': media.physicalSize.height / media.devicePixelRatio,
              'dpr': media.devicePixelRatio,
            },
      // Layout mode decides whether panels use a bottom sheet or a side bar, so
      // a "panel did not appear" report needs this to be observable.
      'layout': App.globalContext == null
          ? null
          : {
              'uiMode': App.uiMode(App.globalContext!).name,
              'shortestSide':
                  MediaQuery.sizeOf(App.globalContext!).shortestSide,
            },
      'sources': {
        'jable': appdata.appSettings.isComicSourceEnabled(jableKey),
        'iwara': appdata.appSettings.isComicSourceEnabled(iwaraKey),
        'hanime': appdata.appSettings.isComicSourceEnabled('hanime'),
        'missav': appdata.appSettings.isComicSourceEnabled('missav'),
        'rule34video': appdata.appSettings.isComicSourceEnabled('rule34video'),
      },
      'routes': McpDebugRouteObserver.instance.snapshot,
      'webview': await McpWebViewSession.instance.status(),
      'semanticsEnabled': _semanticsOwner() != null,
    };
  }

  Map<String, dynamic> _mcpStatus() => {
        'running': running,
        'address': _address,
        'host': '127.0.0.1',
        'port': _port,
        'bindHost': _bindHost,
        'lanEnabled': lanEnabled,
        'lanAddresses': lanAddresses,
        'tokenRequired': tokenRequired,
        'tokenPersisted': _token != null,
        'requestLogCount': _logs.length,
      };

  Map<String, dynamic> _mcpLogs(Map<String, dynamic> args) {
    final limit = (args['limit'] as num?)?.toInt().clamp(1, 300) ?? 100;
    final start = _logs.length > limit ? _logs.length - limit : 0;
    return {
      'total': _logs.length,
      'logs': [for (final entry in _logs.sublist(start)) entry.toJson()],
    };
  }

  Future<Map<String, dynamic>> _setMcpToken(Map<String, dynamic> args) async {
    final token = args['token'];
    if (token is! String) throw ArgumentError('缺少参数 token');
    final address = await McpDebugServer.instance.setToken(token);
    return {
      ..._mcpStatus(),
      'address': address,
      'note': token.trim().isEmpty ? 'Token 已清空，MCP 不再校验 Token' : 'Token 已更新',
    };
  }

  Future<Map<String, dynamic>> _setMcpLan(Map<String, dynamic> args) async {
    final enabled = args['enabled'];
    if (enabled is! bool) throw ArgumentError('缺少参数 enabled');
    final ok = await McpDebugManager.setLanEnabled(enabled, restart: false);
    if (!ok) {
      return {
        ..._mcpStatus(),
        'ok': false,
        'message': 'MCP 服务重启失败',
      };
    }
    if (McpDebugServer.instance.running) {
      Timer(const Duration(milliseconds: 300), () {
        unawaited(McpDebugManager.restartServer());
      });
    }
    return {
      ..._mcpStatus(),
      'ok': true,
      'restarting': McpDebugServer.instance.running,
      'note':
          McpDebugServer.instance.running ? '监听地址将在当前请求完成后切换' : '监听地址将在下次启动时生效',
    };
  }

  Future<Map<String, dynamic>> _uiSnapshot(Map<String, dynamic> args) async {
    final maxNodes = (args['maxNodes'] as num?)?.toInt().clamp(1, 1000) ?? 300;
    final owner = _semanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) {
      return {'error': '语义树未启用', 'nodes': const []};
    }
    final nodes = <Map<String, dynamic>>[];
    void walk(SemanticsNode node, Matrix4 parentTransform, int depth) {
      if (nodes.length >= maxNodes || depth > 40) return;
      final data = node.getSemanticsData();
      final flags = data.flagsCollection;
      final transform = node.transform == null
          ? parentTransform
          : (Matrix4.copy(parentTransform)..multiply(node.transform!));
      final rect = MatrixUtils.transformRect(transform, data.rect);
      final visible = !node.isInvisible && !flags.isHidden;
      final label = data.label;
      final value = data.value;
      final hint = data.hint;
      final identifier = data.identifier;
      final actions = SemanticsAction.values
          .where((action) => data.hasAction(action))
          .map((action) => action.name)
          .toList();
      if (visible &&
          (label.isNotEmpty ||
              value.isNotEmpty ||
              hint.isNotEmpty ||
              identifier.isNotEmpty ||
              actions.isNotEmpty)) {
        nodes.add({
          'id': node.id,
          'label': label,
          'value': value,
          'hint': hint,
          'identifier': identifier,
          'role': flags.isButton
              ? 'button'
              : flags.isTextField
                  ? 'textField'
                  : null,
          'flags': {
            'enabled': flags.isEnabled == ui.Tristate.none
                ? null
                : flags.isEnabled == ui.Tristate.isTrue,
            'selected': flags.isSelected == ui.Tristate.isTrue,
            'button': flags.isButton,
            'textField': flags.isTextField,
            'focusable': flags.isFocused != ui.Tristate.none,
          },
          'actions': actions,
          'rect': [rect.left, rect.top, rect.width, rect.height],
        });
      }
      node.visitChildren((child) {
        walk(child, transform, depth + 1);
        return nodes.length < maxNodes;
      });
    }

    walk(root, Matrix4.identity(), 0);
    return {'nodes': nodes, 'truncated': nodes.length >= maxNodes};
  }

  SemanticsNode? _findNode(Map<String, dynamic> args,
      {Set<SemanticsAction> actions = const {}}) {
    final owner = _semanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null || actions.isEmpty) return null;
    final wantedLabel = (args['label'] as String?)?.trim().toLowerCase();
    final contains = args['contains'] == true;
    SemanticsNode? containsMatch;
    var found = false;
    SemanticsNode? exact;
    void walk(SemanticsNode node) {
      if (found) return;
      final data = node.getSemanticsData();
      final flags = data.flagsCollection;
      final usable =
          !node.isInvisible && !flags.isHidden && actions.any(data.hasAction);
      if (usable) {
        final labels = [data.label, data.value, data.hint, data.identifier]
            .map((entry) => entry.trim().toLowerCase())
            .where((entry) => entry.isNotEmpty)
            .toList();
        if (wantedLabel == null) {
          exact ??= node;
        } else if (labels.any((entry) => entry == wantedLabel)) {
          exact = node;
          found = true;
        } else if (contains &&
            labels.any((entry) => entry.contains(wantedLabel))) {
          containsMatch ??= node;
        }
      }
      node.visitChildren((child) {
        walk(child);
        return !found;
      });
    }

    walk(root);
    if (containsMatch != null) return containsMatch;
    return exact;
  }

  SemanticsNode? _nodeById(int id) {
    final owner = _semanticsOwner();
    final root = owner?.rootSemanticsNode;
    if (owner == null || root == null) return null;
    if (root.id == id) return root;
    SemanticsNode? found;
    void walk(SemanticsNode node) {
      if (found != null) return;
      node.visitChildren((child) {
        if (child.id == id) {
          found = child;
          return false;
        }
        walk(child);
        return found == null;
      });
    }

    walk(root);
    return found;
  }

  SemanticsNode? _resolveNode(Map<String, dynamic> args,
      {required Set<SemanticsAction> actions}) {
    final id = (args['id'] as num?)?.toInt();
    if (id != null) {
      final node = _nodeById(id);
      if (node == null) throw StateError('找不到语义节点 id=$id');
      final data = node.getSemanticsData();
      if (!actions.any(data.hasAction)) {
        throw StateError('节点 $id 不支持所需操作');
      }
      return node;
    }
    final node = _findNode(args, actions: actions);
    return node;
  }

  Future<Map<String, dynamic>> _tap(Map<String, dynamic> args) async {
    if (args['x'] is num && args['y'] is num) {
      final point =
          Offset((args['x'] as num).toDouble(), (args['y'] as num).toDouble());
      await _injectTapGesture(point);
      await _settle();
      return {'ok': true, 'mode': 'coordinate', 'x': point.dx, 'y': point.dy};
    }
    final owner = _semanticsOwner();
    if (owner == null) {
      throw StateError('语义树未启用');
    }
    final node = _resolveNode(args, actions: {
      args['longPress'] == true
          ? SemanticsAction.longPress
          : SemanticsAction.tap,
    });
    if (node == null) {
      throw StateError('未找到可点击的节点');
    }
    final action = args['longPress'] == true
        ? SemanticsAction.longPress
        : SemanticsAction.tap;
    owner.performAction(node.id, action);
    await _settle();
    return {'ok': true, 'nodeId': node.id, 'action': action.name};
  }

  Future<Map<String, dynamic>> _type(Map<String, dynamic> args) async {
    final owner = _semanticsOwner();
    if (owner == null) throw StateError('语义树未启用');
    final node = _resolveNode(args, actions: {SemanticsAction.setText});
    if (node == null) throw StateError('未找到可输入的文本框');
    final text = _requiredString(args, 'text');
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) {
      owner.performAction(node.id, SemanticsAction.tap);
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    owner.performAction(node.id, SemanticsAction.setText, text);
    await _settle();
    return {'ok': true, 'nodeId': node.id};
  }

  Future<Map<String, dynamic>> _scroll(Map<String, dynamic> args) async {
    final owner = _semanticsOwner();
    if (owner == null) throw StateError('语义树未启用');
    final direction = _requiredString(args, 'direction').toLowerCase();
    final action = switch (direction) {
      'up' => SemanticsAction.scrollUp,
      'down' => SemanticsAction.scrollDown,
      'left' => SemanticsAction.scrollLeft,
      'right' => SemanticsAction.scrollRight,
      _ => throw ArgumentError('direction 必须是 up/down/left/right'),
    };
    final node = _resolveNode(args, actions: {action});
    if (node == null) throw StateError('未找到可滚动节点');
    final count = (args['count'] as num?)?.toInt().clamp(1, 10) ?? 1;
    for (var i = 0; i < count; i++) {
      owner.performAction(node.id, action);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return {'ok': true, 'nodeId': node.id, 'count': count};
  }

  Future<void> _injectTapGesture(Offset position) async {
    final binding = GestureBinding.instance;
    binding.handlePointerEvent(PointerDownEvent(position: position));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    binding.handlePointerEvent(PointerUpEvent(position: position));
  }

  Future<Map<String, dynamic>> _swipe(Map<String, dynamic> args) async {
    final start = Offset(
      (args['x1'] as num).toDouble(),
      (args['y1'] as num).toDouble(),
    );
    final end = Offset(
      (args['x2'] as num).toDouble(),
      (args['y2'] as num).toDouble(),
    );
    final durationMs = (args['durationMs'] as num?)?.toInt() ?? 300;
    final steps = math.max(4, (durationMs / 16).ceil());
    final binding = GestureBinding.instance;
    binding.handlePointerEvent(PointerDownEvent(position: start));
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(Duration(milliseconds: durationMs ~/ steps));
      binding.handlePointerEvent(
          PointerMoveEvent(position: Offset.lerp(start, end, i / steps)!));
    }
    binding.handlePointerEvent(PointerUpEvent(position: end));
    await _settle();
    return {
      'ok': true,
      'x1': start.dx,
      'y1': start.dy,
      'x2': end.dx,
      'y2': end.dy
    };
  }

  Future<Map<String, dynamic>> _appScreenshot() async {
    try {
      final root = WidgetsBinding.instance.rootElement;
      if (root == null) return _textTool({'ok': false, 'message': '无根渲染树'});
      RenderRepaintBoundary? boundary;
      void search(Element el) {
        if (boundary != null) return;
        final renderObject = el.renderObject;
        if (renderObject is RenderRepaintBoundary &&
            renderObject.size.width > 200 &&
            renderObject.size.height > 200) {
          boundary = renderObject;
          return;
        }
        el.visitChildElements(search);
      }

      search(root);
      if (boundary == null) {
        return _textTool({'ok': false, 'message': '未找到 RepaintBoundary'});
      }
      final image = await boundary!.toImage(pixelRatio: 1.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) {
        return _textTool({'ok': false, 'message': '截图编码失败'});
      }
      return {
        'content': [
          {
            'type': 'image',
            'data': base64Encode(byteData.buffer.asUint8List()),
            'mimeType': 'image/png',
          },
          {
            'type': 'text',
            'text': jsonEncode({
              'ok': true,
              'width': boundary!.size.width,
              'height': boundary!.size.height,
              'routes': McpDebugRouteObserver.instance.snapshot,
            }),
          },
        ],
        'isError': false,
      };
    } catch (e) {
      return _textTool({'ok': false, 'message': '截图失败: $e'});
    }
  }

  Map<String, dynamic> _appRoutes() {
    final nav = App.navigatorKey.currentState;
    final routes = <Map<String, dynamic>>[];
    if (nav != null) {
      final context = nav.context as Element;
      // Inspect widget tree NavigatorState states to expose nested navigators too.
      void visit(Element el, int depth) {
        if (depth > 12) return;
        if (el is StatefulElement && el.state is NavigatorState) {
          final n = el.state as NavigatorState;
          final list = <String>[];
          if (n.mounted) {
            list.add('canPop:${n.canPop()}');
          }
          routes.add({
            'depth': depth,
            'isRootNavigator': identical(n, nav),
            'mountedRoutes': list,
          });
        }
        el.visitChildElements((child) => visit(child, depth + 1));
      }

      visit(context, 0);
    }
    return {
      'ok': true,
      'observedRoutes': McpDebugRouteObserver.instance.snapshot,
      'navigators': routes,
    };
  }

  Future<Map<String, dynamic>> _open(Map<String, dynamic> args) async {
    final target = _requiredString(args, 'target').toLowerCase();
    final navigator = App.navigatorKey.currentState;
    if (navigator == null) throw StateError('应用导航未就绪');
    void push(Widget page) => unawaited(
        navigator.push(MaterialPageRoute<void>(builder: (_) => page)));
    switch (target) {
      case 'home':
        navigator.popUntil((route) => route.isFirst);
        break;
      case 'settings':
        push(const SettingsPage());
        break;
      case 'accounts':
        push(const AccountsPage());
        break;
      case 'iwara_favorites':
        final data = ComicSource.find('iwara')?.favoriteData;
        if (data == null) throw StateError('Iwara favoriteData unavailable');
        push(NetworkFavoritePage(data));
        break;
      case 'login':
        final loginSource =
            (args['source'] as String? ?? 'iwara').toLowerCase();
        if (loginSource == 'nhentai') {
          nh_login.nhLogin(() {});
        } else if (loginSource == 'iwara') {
          unawaited(iwara_login.openIwaraEmailLogin(navigator.context));
        } else {
          throw ArgumentError('login 的 source 仅支持 iwara 或 nhentai');
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
        break;
      case 'sources':
        push(const SettingsPage(initialPage: 1));
        break;
      case 'logs':
        push(const LogsPage());
        break;
      case 'categories':
        push(const AllCategoryPage());
        break;
      case 'jable':
        push(const JableListPage(onOpenVideo: openJableVideoDetail));
        break;
      case 'iwara':
        push(const IwaraListPage(onOpenVideo: openIwaraVideoDetail));
        break;
      case 'jable_search':
        push(JableListPage(
          keyword: _requiredString(args, 'keyword'),
          title: '搜索',
          onOpenVideo: openJableVideoDetail,
        ));
        break;
      case 'iwara_search':
        push(IwaraListPage(
          keyword: _requiredString(args, 'keyword'),
          title: '搜索',
          onOpenVideo: openIwaraVideoDetail,
        ));
        break;
      case 'search':
        push(AggregatedSearchPage(
          keyword: _requiredString(args, 'keyword'),
        ));
        break;
      case 'source_video':
        final source = _requiredString(args, 'source').toLowerCase();
        final id = _requiredString(args, 'keyword');
        if (source == jableKey) {
          push(JableVideoPage(id: id));
        } else if (source == iwaraKey) {
          push(IwaraVideoPage(id: id));
        } else {
          throw ArgumentError('source 必须是 jable 或 iwara');
        }
        break;
      case 'webview':
        await McpWebViewPage.open(initialUrl: args['url'] as String?);
        break;
      default:
        throw ArgumentError('未知页面: $target');
    }
    await _settle();
    return {
      'ok': true,
      'target': target,
      'routes': McpDebugRouteObserver.instance.snapshot
    };
  }

  Future<Map<String, dynamic>> _setSourceEnabled(
      Map<String, dynamic> args) async {
    final source = _requiredString(args, 'source').toLowerCase();
    final enabled = args['enabled'] == true;
    if (!const {'jable', 'iwara', 'hanime', 'missav', 'rule34video'}
        .contains(source)) {
      throw ArgumentError('不支持的来源: $source');
    }
    appdata.appSettings.setComicSourceEnabled(source, enabled);
    await appdata.updateSettings(false);
    return {
      'ok': true,
      'source': source,
      'enabled': enabled,
      'note': '来源状态已保存；重新打开对应设置页即可看到最新状态。',
    };
  }

  Map<String, dynamic> _appLogs(Map<String, dynamic> args) {
    final limit = (args['limit'] as num?)?.toInt().clamp(1, 500) ?? 100;
    final logs = LogManager.logs;
    final start = logs.length > limit ? logs.length - limit : 0;
    return {
      'total': logs.length,
      'logs': [
        for (final entry in logs.sublist(start))
          {
            'time': entry.time.toIso8601String(),
            'level': entry.level.name,
            'title': entry.title,
            'content': entry.content,
          },
      ],
    };
  }

  /// Browse-page refresh controllers registered by `VideoPagedGrid.refreshTag`.
  /// Triggering one is equivalent to the user pulling the list to refresh, so
  /// it also exercises the explicit-refresh path that bypasses the read cache.
  static const _refreshTags = <String, String>{
    'hanime': 'Hanime',
    'jable': 'Jable',
    'iwara': 'Iwara',
    'rule34video': 'Rule34Video',
  };

  Future<Map<String, dynamic>> _appRefresh(Map<String, dynamic> args) async {
    final source = (args['source'] as String?)?.trim().toLowerCase();
    final tag = (args['tag'] as String?)?.trim();
    final resolved = tag?.isNotEmpty == true
        ? tag!
        : source == null
            ? null
            : _refreshTags[source];
    if (resolved == null) {
      return {
        'ok': false,
        'message': '需要 source(${_refreshTags.keys.join('/')}) 或 tag',
      };
    }
    final controller =
        StateController.findOrNull<SimpleController>(tag: resolved);
    if (controller == null) {
      return {
        'ok': false,
        'tag': resolved,
        'message': '当前没有该刷新控制器，请先打开对应源的列表页',
      };
    }
    controller.refresh();
    await _settle();
    return {'ok': true, 'tag': resolved, 'source': source};
  }

  Future<Map<String, dynamic>> _appDiagnostics(
      Map<String, dynamic> args) async {
    final probe = args['probe'] == true;
    if (args['resetFrames'] == true) {
      FrameTimingProbe.instance.reset();
    }
    List<SourceHealthItem>? items;
    if (probe) {
      final enabled = [
        for (final key in SourceHealthChecker.targets.keys)
          if (ComicSource.find(key) != null &&
              appdata.appSettings.isComicSourceEnabled(key))
            key,
      ];
      items = await SourceHealthChecker.runAll(enabledKeys: enabled);
    }
    final summary = SourceNetworkPolicy.instance.diagnosticSummary();
    FrameTimingProbe.instance.start();
    final baseReport = items == null
        ? '请求统计: ${jsonEncode(summary)}'
        : SourceHealthChecker.formatReport(items, appdata.settings[8]);
    return {
      'ok': true,
      'probe': probe,
      'report': '$baseReport\n${FrameTimingProbe.instance.formatReport()}',
      'telemetry': _jsonSafe(summary),
    };
  }

  Future<Map<String, dynamic>> _appCloudflareVerify(
      Map<String, dynamic> args) async {
    final source = (args['source'] as String?)?.trim().toLowerCase();
    final direct = (args['url'] as String?)?.trim();
    final url = direct?.isNotEmpty == true
        ? direct!
        : source == null
            ? null
            : SourceHealthChecker.targets[source];
    if (url == null) {
      return {
        'ok': false,
        'message':
            '需要 source(${SourceHealthChecker.targets.keys.join('/')}) 或 url',
      };
    }
    final timeout =
        ((args['timeoutSeconds'] as num?)?.toInt() ?? 60).clamp(5, 180);
    var finished = false;
    unawaited(passCloudflare(CloudflareException(url), () => finished = true));
    final deadline = DateTime.now().add(Duration(seconds: timeout));
    while (!finished && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final origin = Uri.parse(url).origin;
    final stillPending = CloudflareChallengeCenter.instance.pending
        .any((challenge) => challenge.key == origin);
    return {
      'ok': true,
      'url': url,
      'verified': finished,
      'needsUser': !finished,
      'stillPending': stillPending,
      'hint': finished ? '验证已通过，可重新读取该来源' : '等待 $timeout 秒仍未通过，可能需要用户在界面完成点选',
    };
  }

  /// Protocol-level tests avoid opening a real socket while exercising the
  /// same JSON-RPC and tool dispatch used by clients.
  @visibleForTesting
  Future<Map<String, dynamic>?> handleRpcForTest(
          Map<String, dynamic> request) =>
      _handleRpc(request);
}

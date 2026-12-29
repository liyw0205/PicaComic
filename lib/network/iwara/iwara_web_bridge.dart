import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

/// Full-size WebView placed behind the app's opaque Scaffold (invisible to the
/// user, yet rendered and kept alive by Android WebView). Uses native
/// addJavaScriptHandler push callbacks so large JSON responses return instantly
/// without JS polling races.
class IwaraWebBridge {
  IwaraWebBridge._();

  static final IwaraWebBridge instance = IwaraWebBridge._();

  // Keep the bridge on a normal HTML page. Loading the API URL here renders
  // raw JSON in WebView and can be mistaken for an interactive CF page.
  static const String channelPageUrl = '$iwaraBaseUrl/';
  static const String _handlerName = 'iwaraBridgeDone';

  InAppWebViewController? _controller;
  Completer<void> _readyCompleter = Completer<void>();
  int _seq = 0;
  final Map<String, Completer<String>> _pending = {};

  void attach(InAppWebViewController controller) {
    if (identical(_controller, controller)) return;
    _controller = controller;
    _readyCompleter = Completer<void>();
    controller.addJavaScriptHandler(
      handlerName: _handlerName,
      callback: (args) {
        if (args.isEmpty) return null;
        final payload = args.first.toString();
        try {
          final map = jsonDecode(payload) as Map;
          final id = map['id']?.toString() ?? '';
          final completer = _pending.remove(id);
          completer?.complete(payload);
        } catch (_) {}
        return null;
      },
    );
  }

  void onLoadStop(InAppWebViewController controller) {
    if (!identical(_controller, controller)) return;
    unawaited(() async {
      final u = await controller.getUrl();
      if (u != null &&
          u.host.endsWith('iwara.tv') &&
          !u.host.startsWith('api.') &&
          !_readyCompleter.isCompleted) {
        _readyCompleter.complete();
        Log.info('IwaraBridge', 'Bridge WebView ready on ${u.host}');
      }
    }());
  }

  bool get isReady => _controller != null && _readyCompleter.isCompleted;

  Future<bool> _jsContextAlive(InAppWebViewController controller) async {
    try {
      final value = await controller
          .evaluateJavascript(source: 'location.origin')
          .timeout(const Duration(seconds: 2));
      final origin = (value?.toString() ?? '').replaceAll('"', '').trim();
      return origin == iwaraBaseUrl;
    } catch (_) {
      return false;
    }
  }

  Future<InAppWebViewController?> _ensureController() async {
    final controller = _controller;
    if (controller == null) return null;
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    try {
      final current =
          await controller.getUrl().timeout(const Duration(seconds: 4));
      if (current == null ||
          !current.host.endsWith('iwara.tv') ||
          current.host.startsWith('api.')) {
        if (!_readyCompleter.isCompleted) _readyCompleter.complete();
        await controller
            .loadUrl(urlRequest: URLRequest(url: WebUri(channelPageUrl)))
            .timeout(const Duration(seconds: 6));
      }
    } catch (_) {
      return null;
    }
    // Never depend on a stale Completer: reload once if the JS context is not
    // usable, then poll location.origin directly until the bridge can fetch.
    for (var attempt = 0; attempt < 2; attempt++) {
      if (await _jsContextAlive(controller)) {
        if (!_readyCompleter.isCompleted) _readyCompleter.complete();
        return controller;
      }
      if (DateTime.now().isAfter(deadline)) break;
      try {
        await controller
            .loadUrl(urlRequest: URLRequest(url: WebUri(channelPageUrl)))
            .timeout(const Duration(seconds: 6));
      } catch (_) {
        return null;
      }
      for (var poll = 0; poll < 6; poll++) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (await _jsContextAlive(controller)) {
          if (!_readyCompleter.isCompleted) _readyCompleter.complete();
          return controller;
        }
        if (DateTime.now().isAfter(deadline)) break;
      }
    }
    Log.warning('IwaraBridge', 'bridge readiness timed out');
    return null;
  }

  /// Opens the app's standard Cloudflare verification dialog for Iwara API and
  /// syncs the resulting cf_clearance cookies into the bridge WebView.
  static Future<bool> verifyCloudflareInteractive() async {
    final done = Completer<void>();
    try {
      await passCloudflare(
        const CloudflareException('$iwaraBaseUrl/'),
        () {
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future.timeout(const Duration(seconds: 120));
    } on TimeoutException {
      return false;
    } catch (error) {
      Log.warning('IwaraBridge', 'Cloudflare verification failed: $error');
      return false;
    }
    await IwaraWebBridge.instance.refreshBridgeCookies();
    return true;
  }

  /// Injects freshly obtained cookies (e.g. cf_clearance) into the bridge WebView.
  Future<void> refreshBridgeCookies() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final jar = SingleInstanceCookieJar.instance;
      if (jar == null) return;
      final cookies = jar.loadForRequest(Uri.parse('$iwaraBaseUrl/'));
      final cm = CookieManager.instance();
      for (final c in cookies) {
        for (final target in [iwaraBaseUrl, iwaraApiUrl]) {
          await cm.setCookie(
            url: WebUri('$target/'),
            name: c.name,
            value: c.value,
            domain: '.iwara.tv',
            path: '/',
          );
        }
      }
      // Sync WebView's own cf_clearance / __cf_bm back into the CookieJar so
      // Dio requests share the verified browser fingerprint.
      for (final target in [iwaraBaseUrl, iwaraApiUrl]) {
        final webCookies = await CookieManager.instance()
            .getCookies(url: WebUri(target))
            .timeout(const Duration(seconds: 3));
        final relevant = webCookies
            .where((c) =>
                c.value.trim().isNotEmpty &&
                (c.name == 'cf_clearance' ||
                    c.name == '__cf_bm' ||
                    c.name == '_cfuvid'))
            .toList();
        if (relevant.isNotEmpty) {
          jar.saveVerifiedCookies(
              Uri.parse(target),
              [
                for (final c in relevant)
                  io.Cookie(c.name, c.value.toString())
                    ..domain = '.iwara.tv'
                    ..path = '/',
              ],
              replaceNames: const {'cf_clearance'},
              allowMissingNames: true);
        }
      }
    } catch (_) {}
  }

  Future<(int, Map<String, dynamic>)> fetchJson(
      String method, Uri uri, Map<String, String> headers, Object? body) async {
    final watch = Stopwatch()..start();
    final policy = SourceNetworkPolicy.instance;
    var outcome = SourceRequestOutcome.network;
    try {
      final result = await _fetchJsonOnce(method, uri, headers, body);
      final status = result.$1;
      outcome =
          status > 0 ? policy.outcomeForStatus(status) : SourceRequestOutcome.network;
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      policy.recordRequest(
        sourceKey: iwaraKey,
        category: inferSourceRequestCategory(method, uri.path),
        transport: SourceRequestTransport.bridge,
        fallbackChain: const [SourceRequestTransport.bridge],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  Future<(int, Map<String, dynamic>)> _fetchJsonOnce(
      String method, Uri uri, Map<String, String> headers, Object? body) async {
    final controller = await _ensureController();
    if (controller == null) {
      return (0, <String, dynamic>{});
    }
    final cleanHeaders = <String, String>{
      'Accept': 'application/json, text/plain, */*',
      if (body != null) 'Content-Type': 'application/json',
      'X-Site': iwaraSiteHost,
      if (headers['Authorization'] != null)
        'Authorization': headers['Authorization']!,
    };
    final id = '${DateTime.now().millisecondsSinceEpoch}-${++_seq}';
    final completer = Completer<String>();
    _pending[id] = completer;

    final js = '''
(() => {
  const requestId = ${jsonEncode(id)};
  fetch(${jsonEncode(uri.toString())}, {
    method: ${jsonEncode(method)},
    headers: ${jsonEncode(cleanHeaders)},
    body: ${body == null ? 'null' : jsonEncode(jsonEncode(body))},
  }).then(function (res) {
    return res.text().then(function (text) {
      return {status: res.status, text: text};
    });
  }).then(function (r) {
    var parsed = null;
    try { parsed = JSON.parse(r.text); } catch (_) {}
    window.flutter_inappwebview.callHandler(${jsonEncode(_handlerName)}, JSON.stringify({
      id: requestId,
      status: r.status,
      data: parsed ? JSON.stringify(parsed) : JSON.stringify({raw: r.text.slice(0, 200)})
    }));
  }).catch(function (e) {
    window.flutter_inappwebview.callHandler(${jsonEncode(_handlerName)}, JSON.stringify({
      id: requestId,
      status: 0,
      data: JSON.stringify({message: String(e)})
    }));
  });
})();
true;
''';
    try {
      await controller
          .evaluateJavascript(source: js)
          .timeout(const Duration(seconds: 6));
      final rawResult = await completer.future
          .timeout(const Duration(seconds: 15), onTimeout: () => '');
      if (rawResult.isEmpty) {
        _pending.remove(id);
        Log.warning('IwaraBridge',
            'fetch timed out (no callback): $method ${uri.path}');
        return (0, <String, dynamic>{'message': 'bridge timeout'});
      }
      final outer = Map<String, dynamic>.from(jsonDecode(rawResult) as Map);
      final status = (outer['status'] as num?)?.toInt() ?? 0;
      final inner = Map<String, dynamic>.from(
          jsonDecode(outer['data'] as String? ?? '{}') as Map);
      Log.info('IwaraBridge', 'fetch $method ${uri.path} -> $status');
      return (status, inner);
    } catch (e) {
      _pending.remove(id);
      Log.warning('IwaraBridge', 'fetch exception: $e');
      return (0, <String, dynamic>{});
    }
  }
}

class IwaraWebBridgeHost extends StatefulWidget {
  const IwaraWebBridgeHost({super.key, required this.child});

  final Widget child;

  @override
  State<IwaraWebBridgeHost> createState() => _IwaraWebBridgeHostState();
}

class _IwaraWebBridgeHostState extends State<IwaraWebBridgeHost> {
  late final Future<String> _userAgent;

  @override
  void initState() {
    super.initState();
    _userAgent = IwaraNetwork.userAgent();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _userAgent,
      builder: (context, snapshot) => Stack(
        children: [
          if (snapshot.hasData)
            Positioned(
              left: 0,
              bottom: 0,
              width: 420,
              height: 320,
              child: IgnorePointer(
                child: InAppWebView(
                  initialUrlRequest:
                      URLRequest(url: WebUri(IwaraWebBridge.channelPageUrl)),
                  initialSettings: InAppWebViewSettings(
                    userAgent: snapshot.data,
                    javaScriptEnabled: true,
                    sharedCookiesEnabled: true,
                    thirdPartyCookiesEnabled: true,
                  ),
                  onWebViewCreated: (c) => IwaraWebBridge.instance.attach(c),
                  onLoadStop: (c, url) => IwaraWebBridge.instance.onLoadStop(c),
                ),
              ),
            ),
          widget.child,
        ],
      ),
    );
  }
}

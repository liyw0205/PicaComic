import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/debug/mcp_site_cookies.dart';

/// Holds the WebView currently mounted in the MCP debug page.
///
/// MCP tools operate on this controller directly so a source can be explored
/// in a real browser context (cookies, JS, DOM) while the phone stays on the
/// debug page.
class McpWebViewSession extends ChangeNotifier {
  McpWebViewSession._();

  static final instance = McpWebViewSession._();

  InAppWebViewController? _controller;
  String _url = 'https://go.mintab.cn';
  String _title = '';
  bool _loading = false;

  InAppWebViewController? get controller => _controller;
  bool get attached => _controller != null;
  String get url => _url;
  String get title => _title;
  bool get loading => _loading;

  void attach(InAppWebViewController controller) {
    _controller = controller;
    notifyListeners();
  }

  void detach(InAppWebViewController controller) {
    if (identical(_controller, controller)) {
      _controller = null;
      _loading = false;
      notifyListeners();
    }
  }

  void setPageState({String? url, String? title, bool? loading}) {
    if (url != null && url.isNotEmpty) _url = url;
    if (title != null) _title = title;
    if (loading != null) _loading = loading;
    notifyListeners();
  }

  InAppWebViewController _requireController() {
    final controller = _controller;
    if (controller == null) {
      throw StateError('WebView 调试页面未打开');
    }
    return controller;
  }

  static void validateUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) throw const FormatException('无效的 URL');
    if (uri.toString() == 'about:blank') return;
    if (!const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('仅支持 http/https URL');
    }
  }

  Future<void> navigate(String value) async {
    final text = value.trim();
    validateUrl(text);
    await _requireController()
        .loadUrl(urlRequest: URLRequest(url: WebUri(text)));
    _url = text;
    notifyListeners();
  }

  Future<dynamic> evaluate(String source) =>
      _requireController().evaluateJavascript(source: source);

  Future<String> html() async => await _requireController().getHtml() ?? '';

  Future<Map<String, String>> cookies() async {
    final controller = _requireController();
    final target = Uri.parse(_url);
    if (!const {'http', 'https'}.contains(target.scheme)) return const {};
    return await controller.getCookies(_url) ?? const {};
  }

  Future<Uint8List?> screenshot() async {
    final controller = _requireController();
    return controller.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        compressFormat: CompressFormat.PNG,
        quality: 100,
      ),
    );
  }

  Future<Map<String, dynamic>> status() async {
    final controller = _controller;
    var canGoBack = false;
    var canGoForward = false;
    if (controller != null) {
      try {
        canGoBack = await controller.canGoBack();
        canGoForward = await controller.canGoForward();
      } catch (_) {
        // The controller can race with page disposal.
      }
    }
    return {
      'attached': attached,
      'url': _url,
      'title': _title,
      'loading': _loading,
      'canGoBack': canGoBack,
      'canGoForward': canGoForward,
      'loggedInSources':
          McpSiteCookieController.instance.enabledSources.toList(),
    };
  }
}

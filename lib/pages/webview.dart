import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/webview_cookies.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:url_launcher/url_launcher_string.dart';

export 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show WebUri, URLRequest;

extension WebviewExtension on InAppWebViewController {
  String _normalizeCookieUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme.isEmpty) {
      return "https://$url";
    }
    return uri.toString();
  }

  Future<List<Cookie>> getCookieList(String url) async {
    return [
      for (final cookie in await getHttpCookies(url))
        Cookie(
          name: cookie.name,
          value: cookie.value,
          domain: cookie.domain,
          path: cookie.path,
          expiresDate: cookie.expires?.millisecondsSinceEpoch,
          isSessionOnly: cookie.expires == null,
          isSecure: cookie.secure,
          isHttpOnly: cookie.httpOnly,
        ),
    ];
  }

  Future<Map<String, String>?> getCookies(String url) async {
    final cookies = await getCookieList(url);
    Map<String, String> res = {};
    for (var cookie in cookies) {
      res[cookie.name] = cookie.value.toString();
    }
    return res;
  }

  Future<List<io.Cookie>> getHttpCookies(String url) async {
    final uri = Uri.parse(_normalizeCookieUrl(url));
    Uri? currentUri;
    try {
      currentUri = Uri.tryParse(
          (await getUrl().timeout(const Duration(seconds: 2)))?.toString() ??
              '');
    } catch (_) {
      // The requested URL can still be read while navigation is in progress.
    }
    return collectWebviewCookies(
      uri: uri,
      currentUri: currentUri,
      readCookies: _readHttpCookies,
      onError: (error) => debugPrint(
          '[AppWebview] Cookie read failed: ${safeNetworkError(error)}'),
    );
  }

  Future<List<io.Cookie>> _readHttpCookies(Uri uri) async {
    if (App.isAndroid) {
      try {
        final snapshot = await const MethodChannel('pica_comic/webview_cookies')
            .invokeMapMethod<String, dynamic>('read', {'url': uri.toString()});
        if (snapshot != null) {
          return decodeAndroidWebviewCookies(
            uri: uri,
            header: snapshot['header'] as String? ?? '',
            cookieInfo: (snapshot['cookieInfo'] as List?)?.cast<String>() ?? [],
          );
        }
      } on MissingPluginException {
        // Older hosts and tests can still use the plugin's native reader.
      } on PlatformException catch (error) {
        debugPrint('[AppWebview] Native cookie read failed: ${error.code}');
      }
    }
    return [
      for (final cookie in await CookieManager.instance().getCookies(
        url: WebUri(uri.toString()),
        webViewController: this,
      ))
        io.Cookie(cookie.name, cookie.value.toString())
          ..domain = cookie.domain ?? uri.host
          ..path = cookie.path ?? (uri.path.isEmpty ? '/' : uri.path)
          ..expires = cookie.isSessionOnly == true || cookie.expiresDate == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(cookie.expiresDate!)
          ..secure = cookie.isSecure ?? uri.scheme == 'https'
          ..httpOnly = cookie.isHttpOnly ?? false,
    ];
  }

  Future<String?> getUA() async {
    var res = await evaluateJavascript(source: "navigator.userAgent");
    if (res is String) {
      if (res.isNotEmpty && (res[0] == "'" || res[0] == "\"")) {
        res = res.substring(1, res.length - 1);
      }
    }
    return res is String ? res : null;
  }
}

class AppWebview extends StatefulWidget {
  const AppWebview(
      {required this.initialUrl,
      this.onTitleChange,
      this.onNavigation,
      this.singlePage = false,
      this.onStarted,
      this.onLoadStop,
      this.onCookieLogin,
      this.onExtractCookie,
      this.onClose,
      this.pageTitle,
      this.showBrowserActions = true,
      this.showRefreshButton = false,
      this.cacheEnabled = true,
      this.embedded = false,
      this.enableMediaPlayback = false,
      this.userAgent,
      this.onFullscreenChanged,
      this.mainFrameNavigationOnly = false,
      this.synchronousNavigationPattern,
      super.key});

  final String initialUrl;

  final String? pageTitle;

  final bool showBrowserActions;
  final bool showRefreshButton;
  final bool cacheEnabled;
  final bool embedded;
  final bool enableMediaPlayback;
  final String? userAgent;
  final ValueChanged<bool>? onFullscreenChanged;
  final bool mainFrameNavigationOnly;

  /// Android's asynchronous ALLOW cancels navigation and starts a new loadUrl.
  /// Trusted URLs matching this pattern continue in the native WebView instead.
  final String? synchronousNavigationPattern;

  final void Function(String title, InAppWebViewController controller)?
      onTitleChange;

  final bool Function(String url)? onNavigation;

  final void Function(InAppWebViewController controller)? onStarted;

  final void Function(InAppWebViewController controller)? onLoadStop;

  final void Function(BuildContext context, InAppWebViewController controller)?
      onCookieLogin;

  final void Function(BuildContext context, InAppWebViewController controller)?
      onExtractCookie;

  final void Function()? onClose;

  final bool singlePage;

  bool blocksNavigation(String url, {bool? isMainFrame}) {
    if (mainFrameNavigationOnly && isMainFrame == false) return false;
    return onNavigation?.call(url) ?? false;
  }

  @override
  State<AppWebview> createState() => _AppWebviewState();
}

enum _AppWebviewMenuAction {
  openInBrowser,
  copyLink,
  reload,
  cookieLogin,
  extractCookie,
}

class _AppWebviewState extends State<AppWebview> with WidgetsBindingObserver {
  static int _nextInstance = 0;
  final int _instance = ++_nextInstance;
  InAppWebViewController? controller;

  String title = "Webview";

  double _progress = 0;

  int _webviewKey = 0;

  late Future<void> _proxyFuture;

  String? _proxySignature;

  Timer? _proxyRefreshTimer;

  int _loadCount = 0;

  // Challenge URLs can contain credentials in both the query and the path.
  String _diagnosticUrl(String? value) {
    if (value == 'about:blank') return value!;
    final uri = Uri.tryParse(value ?? '');
    if (uri == null || !uri.hasAuthority) {
      return '<${uri?.scheme ?? "invalid"}>';
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path.startsWith('/cdn-cgi/') ? '/cdn-cgi/<redacted>' : uri.path,
    ).toString();
  }

  void _trace(String event, {String? url, bool warning = false}) {
    final message = 'view=$_instance generation=$_webviewKey $event'
        '${url == null ? "" : " url=${_diagnosticUrl(url)}"}';
    if (warning) {
      Log.warning('WebView', message);
    } else {
      Log.info('WebView', message);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _trace('mount embedded=${widget.embedded}', url: widget.initialUrl);
    _proxyFuture = _applyProxyOverride();
    _proxyRefreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (vpnAutoSwitchEnabled) {
        unawaited(_refreshProxyOverride(rebuildOnChange: true));
      }
    });
  }

  @override
  void didUpdateWidget(covariant AppWebview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final signature = _currentProxySignature();
    if (signature != _proxySignature) {
      _trace('rebuild reason=proxy-widget-update');
      _proxyFuture = _applyProxyOverride();
      controller = null;
      _progress = 0;
      _webviewKey++;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _trace('app-resumed');
      unawaited(_refreshProxyOverride(rebuildOnChange: true));
    }
  }

  @override
  void dispose() {
    _proxyRefreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _trace('dispose loads=$_loadCount');
    widget.onClose?.call();
    super.dispose();
  }

  String? _currentProxySignature() {
    final config = proxyHttpOverrides?.proxyConfig;
    if (config == null) return null;
    return "${config.uriString}|${config.useHostRules}";
  }

  String _webviewProxyUrl(AppProxyConfig config) {
    return "${config.isSocks5 ? "socks" : "http"}://${config.hostPort}";
  }

  Future<void> _applyProxyOverride() async {
    if (!App.isAndroid) return;
    await setNetworkProxy();
    final previousSignature = _proxySignature;
    _proxySignature = _currentProxySignature();
    try {
      final supported = await WebViewFeature.isFeatureSupported(
          WebViewFeature.PROXY_OVERRIDE);
      if (!supported) return;
      final proxyController = ProxyController.instance();
      final config = proxyHttpOverrides?.proxyConfig;
      _trace('proxy-apply mode=${config == null ? "direct" : config.scheme} '
          'changed=${previousSignature != _proxySignature}');
      if (config == null) {
        await proxyController.clearProxyOverride();
        return;
      }
      await proxyController.setProxyOverride(
        settings: ProxySettings(
          proxyRules: [ProxyRule(url: _webviewProxyUrl(config))],
        ),
      );
    } catch (e) {
      _trace('proxy-apply-failed cause=${safeNetworkError(e)}', warning: true);
      debugPrint(
          "[AppWebview] set proxy override failed: ${safeNetworkError(e)}");
    }
  }

  Future<void> _refreshProxyOverride({required bool rebuildOnChange}) async {
    final oldSignature = _proxySignature;
    await _applyProxyOverride();
    if (!mounted || !rebuildOnChange || oldSignature == _proxySignature) {
      return;
    }
    _trace('rebuild reason=proxy-refresh');
    setState(() {
      controller = null;
      _progress = 0;
      _webviewKey++;
    });
  }

  HttpAuthResponse? _handleHttpAuthRequest(
      HttpAuthenticationChallenge challenge) {
    final config = proxyHttpOverrides?.proxyConfig;
    if (config?.hasAuth != true) return null;
    final authHost = challenge.protectionSpace.host.toLowerCase();
    if (authHost != config!.connectionHost.toLowerCase()) return null;
    return HttpAuthResponse(
      action: HttpAuthResponseAction.PROCEED,
      username: config.username,
      password: config.password,
      permanentPersistence: true,
    );
  }

  Widget _buildWebviewBody() {
    final generation = _webviewKey;
    bool isCurrentView() => mounted && generation == _webviewKey;
    Widget body = InAppWebView(
      key: ValueKey(_webviewKey),
      initialUrlRequest: URLRequest(url: WebUri(widget.initialUrl)),
      initialSettings: InAppWebViewSettings(
        useHybridComposition: false,
        useOnRenderProcessGone: true,
        sharedCookiesEnabled: true,
        thirdPartyCookiesEnabled: true,
        cacheEnabled: widget.cacheEnabled,
        cacheMode: widget.cacheEnabled
            ? CacheMode.LOAD_DEFAULT
            : CacheMode.LOAD_NO_CACHE,
        userAgent: widget.userAgent,
        mediaPlaybackRequiresUserGesture: !widget.enableMediaPlayback,
        allowsInlineMediaPlayback: widget.enableMediaPlayback,
        useShouldOverrideUrlLoading: widget.onNavigation != null,
        regexToAllowSyncUrlLoading: widget.synchronousNavigationPattern,
      ),
      onTitleChanged: (c, t) {
        if (!isCurrentView()) return;
        if (mounted) {
          setState(() {
            title = t ?? "Webview";
          });
        }
        final webviewController = controller;
        if (webviewController != null) {
          widget.onTitleChange?.call(title, webviewController);
        }
      },
      shouldOverrideUrlLoading: (c, r) async {
        var res = widget.blocksNavigation(r.request.url?.toString() ?? "",
            isMainFrame: r.isForMainFrame);
        if (r.isForMainFrame != false) {
          _trace('main-frame ${res ? "cancel" : "allow"}',
              url: r.request.url?.toString(), warning: res);
        }
        if (res) {
          return NavigationActionPolicy.CANCEL;
        } else {
          return NavigationActionPolicy.ALLOW;
        }
      },
      onWebViewCreated: (c) {
        if (!isCurrentView()) return;
        controller = c;
        _trace('created', url: widget.initialUrl);
        widget.onStarted?.call(c);
      },
      onLoadStart: (c, url) {
        if (!isCurrentView()) return;
        _loadCount++;
        _trace('load-start count=$_loadCount current=${controller == c}',
            url: url?.toString());
      },
      onLoadStop: (c, url) {
        if (!isCurrentView()) return;
        _trace('load-stop current=${controller == c}', url: url?.toString());
        final current = controller;
        if (current != null) widget.onLoadStop?.call(current);
      },
      onUpdateVisitedHistory: (c, url, isReload) {
        _trace('history reload=$isReload', url: url?.toString());
      },
      onReceivedHttpError: (c, request, response) {
        if (request.isForMainFrame == true) {
          _trace('http-error status=${response.statusCode}',
              url: request.url.toString(), warning: true);
        }
      },
      onReceivedError: (c, request, error) {
        if (request.isForMainFrame == true) {
          _trace('load-error type=${error.type}',
              url: request.url.toString(), warning: true);
        }
      },
      onEnterFullscreen: (_) => widget.onFullscreenChanged?.call(true),
      onExitFullscreen: (_) => widget.onFullscreenChanged?.call(false),
      onReceivedHttpAuthRequest: (c, challenge) async =>
          _handleHttpAuthRequest(challenge),
      onRenderProcessGone: (c, detail) {
        if (!isCurrentView()) return;
        _trace('rebuild reason=renderer-gone crashed=${detail.didCrash}',
            warning: true);
        controller = null;
        showToast(message: "WebView 渲染进程已重启".tl);
        setState(() {
          _progress = 0;
          _webviewKey++;
        });
      },
      onProgressChanged: (c, p) {
        if (mounted) {
          setState(() {
            _progress = p / 100;
          });
        }
      },
    );

    return Stack(
      children: [
        Positioned.fill(child: body),
        if (_progress < 1.0)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child:
                IgnorePointer(child: LinearProgressIndicator(value: _progress)),
          )
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    bool useCustomAppBar = !UiMode.m1(context) && !widget.singlePage;

    final actions = [
      if (widget.showRefreshButton)
        IconButton(
          tooltip: '刷新'.tl,
          icon: const Icon(Icons.refresh),
          onPressed: () => controller?.reload(),
        ),
      if (widget.showBrowserActions)
        Tooltip(
          message: "More",
          child: IconButton(
            icon: const Icon(Icons.more_horiz),
            onPressed: () async {
              final menuContext = context;
              final action = await showMenu<_AppWebviewMenuAction>(
                  context: menuContext,
                  position: RelativeRect.fromLTRB(
                      MediaQuery.of(menuContext).size.width,
                      0,
                      MediaQuery.of(menuContext).size.width,
                      0),
                  items: [
                    PopupMenuItem(
                      value: _AppWebviewMenuAction.openInBrowser,
                      child: Text("在浏览器中打开".tl),
                    ),
                    PopupMenuItem(
                      value: _AppWebviewMenuAction.copyLink,
                      child: Text("复制链接".tl),
                    ),
                    PopupMenuItem(
                      value: _AppWebviewMenuAction.reload,
                      child: Text("重新加载".tl),
                    ),
                    if (widget.onCookieLogin != null)
                      PopupMenuItem(
                        value: _AppWebviewMenuAction.cookieLogin,
                        child: Text("Cookie 登录".tl),
                      ),
                    if (widget.onExtractCookie != null)
                      PopupMenuItem(
                        value: _AppWebviewMenuAction.extractCookie,
                        child: Text("提取 Cookie".tl),
                      ),
                  ]);
              if (!menuContext.mounted || action == null) {
                return;
              }
              final webviewController = controller;
              debugPrint(
                  "[AppWebview] menu action=$action controller=${webviewController != null}");
              if (webviewController == null) {
                showToast(message: "WebView 未就绪".tl);
                return;
              }
              switch (action) {
                case _AppWebviewMenuAction.openInBrowser:
                  final url = (await webviewController.getUrl())?.toString();
                  if (url != null) {
                    await launchUrlString(url);
                  }
                  break;
                case _AppWebviewMenuAction.copyLink:
                  final url = (await webviewController.getUrl())?.toString();
                  if (url != null) {
                    await Clipboard.setData(ClipboardData(text: url));
                  }
                  break;
                case _AppWebviewMenuAction.reload:
                  _trace('reload reason=user-menu');
                  webviewController.reload();
                  break;
                case _AppWebviewMenuAction.cookieLogin:
                  widget.onCookieLogin?.call(menuContext, webviewController);
                  break;
                case _AppWebviewMenuAction.extractCookie:
                  widget.onExtractCookie?.call(menuContext, webviewController);
                  break;
              }
            },
          ),
        )
    ];

    Widget body = FutureBuilder<void>(
      future: _proxyFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        return _buildWebviewBody();
      },
    );

    if (widget.embedded) return body;

    if (useCustomAppBar) {
      body = Column(
        children: [
          Appbar(
            title: Text(
              widget.pageTitle ?? title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: actions,
          ),
          Expanded(child: body)
        ],
      );
    }

    return Scaffold(
        appBar: !useCustomAppBar
            ? AppBar(
                title: Text(
                  widget.pageTitle ?? title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: actions,
              )
            : null,
        body: body);
  }
}

class DesktopWebview {
  static Future<bool> isAvailable() => WebviewWindow.isWebviewAvailable();

  final String initialUrl;

  final void Function(String title, DesktopWebview controller)? onTitleChange;

  final void Function(String url, DesktopWebview webview)? onNavigation;

  final void Function(DesktopWebview controller)? onStarted;

  final void Function()? onClose;

  DesktopWebview(
      {required this.initialUrl,
      this.onTitleChange,
      this.onNavigation,
      this.onStarted,
      this.onClose});

  Webview? _webview;

  String? _ua;

  String? title;

  void onMessage(String message) {
    if (message.trim().isEmpty) return;
    var json = jsonDecode(message);
    if (json is Map) {
      if (json["id"] == "document_created") {
        title = json["data"]["title"];
        _ua = json["data"]["ua"];
        onTitleChange?.call(title!, this);
      }
    }
  }

  String? get userAgent => _ua;

  Timer? timer;
  int _openGeneration = 0;

  void _runTimer() {
    timer ??= Timer.periodic(const Duration(seconds: 2), (t) async {
      const js = '''
        function collect() {
          if(document.readyState === 'loading') {
            return '';
          }
          let data = {
            id: "document_created",
            data: {
              title: document.title,
              url: location.href,
              ua: navigator.userAgent
            }
          };
          return data;
        }
        collect();
      ''';
      final webview = _webview;
      if (webview != null) {
        final message = await webview.evaluateJavaScript(js);
        if (identical(_webview, webview)) onMessage(message ?? '');
      }
    });
  }

  Future<void> open() async {
    if (_webview != null) return;
    final generation = ++_openGeneration;
    final webview = await WebviewWindow.create(
        configuration: CreateConfiguration(
      useWindowPositionAndSize: true,
      userDataFolderWindows: "${App.dataPath}\\webview",
      title: "webview",
      proxy: proxyHttpOverrides?.proxyStr,
    ));
    if (generation != _openGeneration) {
      webview.close();
      return;
    }
    _webview = webview;
    webview.addOnWebMessageReceivedCallback(onMessage);
    webview.setOnNavigation((s) => onNavigation?.call(s, this));
    webview.launch(initialUrl, triggerOnUrlRequestEvent: false);
    _runTimer();
    webview.onClose.then((value) {
      if (generation != _openGeneration) return;
      _webview = null;
      timer?.cancel();
      timer = null;
      onClose?.call();
    });
    Future.delayed(const Duration(milliseconds: 200), () {
      if (generation != _openGeneration || _webview == null) return;
      onStarted?.call(this);
    });
  }

  Future<String?> evaluateJavascript(String source) {
    return _webview!.evaluateJavaScript(source);
  }

  Future<Map<String, String>> getCookies(String url) async {
    var res = <String, String>{};
    for (final cookie in await getCookieList(url)) {
      res[cookie.name] = cookie.value;
    }
    return res;
  }

  Future<List<io.Cookie>> getCookieList(String url) async {
    final webview = _webview;
    if (webview == null) return const [];
    final cookies = await webview.getAllCookies();
    if (!identical(_webview, webview)) return const [];
    return [
      for (final cookie in cookies)
        if (_cookieMatch(url, cookie.domain))
          io.Cookie(_removeCode0(cookie.name), _removeCode0(cookie.value))
            ..domain = _removeCode0(cookie.domain)
            ..path = _removeCode0(cookie.path)
            ..expires = cookie.sessionOnly ? null : cookie.expires
            ..secure = cookie.secure
            ..httpOnly = cookie.httpOnly,
    ];
  }

  String _removeCode0(String s) {
    var codeUints = List<int>.from(s.codeUnits);
    codeUints.removeWhere((e) => e == 0);
    return String.fromCharCodes(codeUints);
  }

  bool _cookieMatch(String url, String domain) {
    domain = _removeCode0(domain);
    var host = Uri.parse(url).host;
    var acceptedHost = _getAcceptedDomains(host);
    return acceptedHost.contains(domain.removeAllBlank);
  }

  List<String> _getAcceptedDomains(String host) {
    var acceptedDomains = <String>[host];
    var hostParts = host.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      acceptedDomains.add(".${hostParts.sublist(i).join(".")}");
    }
    return acceptedDomains;
  }

  void close() {
    _openGeneration++;
    timer?.cancel();
    timer = null;
    _webview?.close();
    _webview = null;
  }
}

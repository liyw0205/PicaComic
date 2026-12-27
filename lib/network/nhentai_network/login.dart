import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/pages/nhentai/login_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'login_flow.dart';
import 'login_api.dart';
import 'login_cookies.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController, CookieManager, WebUri;

const _nhLoginLogTag = "[nhLogin]";

bool _isHttpUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && (uri.scheme == "http" || uri.scheme == "https");
}

Future<Map<String, String>> _readMobileNhCookies(
  InAppWebViewController controller,
) async {
  final baseUrl = NhentaiNetwork().baseUrl;
  final urls = <String>{
    "$baseUrl/",
    baseUrl,
  };
  final currentUrl = await controller.getUrl();
  final currentUrlString = currentUrl?.toString();
  if (currentUrlString != null && _isHttpUrl(currentUrlString)) {
    urls.add(currentUrlString);
  }

  final res = <String, String>{};
  for (final url in urls) {
    try {
      final cookies = await controller.getCookieList(url);
      debugPrint(
          "$_nhLoginLogTag manual url=${safeNetworkUrl(url)} cookieNames=${cookies.map((e) => e.name).join(",")}");
      for (final cookie in cookies) {
        res[cookie.name] = cookie.value.toString();
      }
    } catch (e) {
      debugPrint("$_nhLoginLogTag manual getCookies failed "
          "url=${safeNetworkUrl(url)} error=${safeNetworkError(e)}");
    }
  }
  debugPrint("$_nhLoginLogTag manual mergedCookieNames=${res.keys.join(",")}");
  return res;
}

List<io.Cookie> _buildNhCookieList(Map<String, String> cookies) {
  final cookiesList = <io.Cookie>[];
  for (final entry in cookies.entries) {
    final cookie = io.Cookie(entry.key, entry.value)
      ..domain = ".nhentai.net"
      ..path = "/";
    cookiesList.add(cookie);
  }
  return cookiesList;
}

String _formatNhCookieHeader(Map<String, String> cookies) {
  return cookies.entries
      .where((e) => e.key.isNotEmpty)
      .map((e) => "${e.key}=${e.value}")
      .join("; ");
}

Future<bool> _validateNhCookies(Map<String, String> cookies) async {
  if (NhentaiNetwork().cookieJar == null) {
    await NhentaiNetwork().init();
  }
  final uri = Uri.parse(NhentaiNetwork().baseUrl);
  final cookieJar = NhentaiNetwork().cookieJar!;
  final oldCookies = cookieJar.loadForRequest(uri);
  final oldLogged = NhentaiNetwork().logged;
  try {
    cookieJar.deleteUri(uri);
    cookieJar.saveFromResponse(uri, _buildNhCookieList(cookies));
    NhentaiNetwork().logged = true;
    final res = await NhentaiNetwork().validateLogin();
    debugPrint("$_nhLoginLogTag validate success=${res.success} "
        "error=${res.errorMessage == null ? "" : safeNetworkError(res.errorMessage)}");
    return res.success;
  } catch (e, s) {
    debugPrint("$_nhLoginLogTag validate failed: ${safeNetworkError(e)}\n$s");
    return false;
  } finally {
    cookieJar.deleteUri(uri);
    if (oldCookies.isNotEmpty) {
      cookieJar.saveFromResponse(uri, oldCookies);
    }
    NhentaiNetwork().logged = oldLogged;
  }
}

Future<void> _saveNhCookies(Map<String, String> cookies) async {
  if (NhentaiNetwork().cookieJar == null) {
    await NhentaiNetwork().init();
  }
  NhentaiNetwork().cookieJar!.deleteUri(Uri.parse(NhentaiNetwork().baseUrl));
  NhentaiNetwork().logged = true;
  NhentaiNetwork().cookieJar!.saveFromResponse(
      Uri.parse(NhentaiNetwork().baseUrl), _buildNhCookieList(cookies));
}

Future<bool> _showManualNhCookieLoginDialog(BuildContext context) async {
  final controller = TextEditingController();
  var validating = false;
  var success = false;
  await showDialog(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: Text("Cookie 登录".tl),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: controller,
            maxLines: 8,
            minLines: 5,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: "refresh_token=...; access_token=...\napi_key=...".tl,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed:
                validating ? null : () => Navigator.of(dialogContext).pop(),
            child: Text("取消".tl),
          ),
          TextButton(
            onPressed: validating
                ? null
                : () async {
                    final cookies = parseNhCookieInput(controller.text);
                    debugPrint("$_nhLoginLogTag manual input cookieNames="
                        "${cookies.keys.join(",")} count=${cookies.length}");
                    if (cookies.isEmpty) {
                      showToast(message: "未读取到登录 Cookie".tl);
                      return;
                    }
                    setState(() {
                      validating = true;
                    });
                    final valid = await _validateNhCookies(cookies);
                    if (!dialogContext.mounted) {
                      return;
                    }
                    if (!valid) {
                      setState(() {
                        validating = false;
                      });
                      showToast(message: "Cookie 验证失败".tl);
                      return;
                    }
                    await _saveNhCookies(cookies);
                    if (!dialogContext.mounted) {
                      return;
                    }
                    Navigator.of(dialogContext).pop();
                    debugPrint("$_nhLoginLogTag manual input saved");
                    showToast(message: "Cookie 登录成功".tl);
                    success = true;
                  },
            child: Text(validating ? "验证中".tl : "保存".tl),
          ),
        ],
      ),
    ),
  );
  controller.dispose();
  return success;
}

Future<void> _showExtractNhCookieDialog(
  BuildContext context,
  InAppWebViewController controller,
) async {
  final cookies = await _readMobileNhCookies(controller);
  if (!context.mounted) {
    return;
  }
  final cookieText = _formatNhCookieHeader(cookies);
  if (cookieText.isEmpty) {
    showToast(message: "cookie 为空".tl);
    return;
  }
  await showDialog(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text("提取 Cookie".tl),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: SelectableText(cookieText),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text("关闭".tl),
        ),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: cookieText));
            showToast(message: "已复制".tl, icon: const Icon(Icons.check));
          },
          child: Text("复制".tl),
        ),
      ],
    ),
  );
}

Future<void> nhLogin(void Function() onFinished) async {
  try {
    final network = NhentaiNetwork();
    if (network.cookieJar == null) await network.init();
    await App.globalTo(() => NhentaiLoginPage(
          login: (username, password, captcha, cancelToken) =>
              network.loginWithPassword(
            username: username,
            password: password,
            captchaResponse: captcha,
            cancelToken: cancelToken,
          ),
          verify: (cancelToken) => _verifyNhentaiCaptcha(network, cancelToken),
          cookieLogin: _showManualNhCookieLoginDialog,
          webLogin: _nhLoginWebview,
          webAutoLogin: _nhPasswordWebViewLogin,
        ));
  } catch (error) {
    debugPrint('nhentai login failed: ${safeNetworkError(error)}');
  } finally {
    onFinished();
  }
}

Future<bool> _nhLoginWebview(
    {String? prefillUsername, String? prefillPassword}) async {
  final network = NhentaiNetwork();
  if (network.cookieJar == null) {
    await network.init();
  }
  final flow = NhentaiLoginFlow();
  Timer? timer;
  var manualLogin = false;

  void stop() {
    timer?.cancel();
    flow.cancel();
  }

  const storageScript = '''(() => {
    try {
      const entries = {};
      for (const cookie of document.cookie.split(';')) {
        const i = cookie.indexOf('=');
        if (i > 0) entries[cookie.substring(0, i).trim()] = cookie.substring(i + 1).trim();
      }
      for (const storage of [localStorage, sessionStorage]) {
        for (let i = 0; i < storage.length; i++) {
          const key = storage.key(i);
          if (key) entries[key] = storage.getItem(key) || '';
        }
      }
      return JSON.stringify(entries);
    } catch (_) {
      return '{}';
    }
  })();''';

  Future<void> tryComplete({
    required Future<Map<String, String>> Function() getCookies,
    required Future<dynamic> Function() evaluateJavascript,
    required Future<String?> Function() getUA,
    required void Function() close,
  }) async {
    try {
      await flow.probe(
        readCookies: getCookies,
        readStorage: () async {
          try {
            return decodeNhentaiStorage(await evaluateJavascript());
          } catch (_) {
            return <String, String>{};
          }
        },
        readUserAgent: getUA,
        persist: (cookies, ua) {
          if (ua != null && ua.isNotEmpty) {
            appdata.implicitData[3] = ua;
            appdata.writeImplicitData();
          }
          final persistable = <io.Cookie>[
            for (final entry in cookies.entries)
              if (entry.value.isNotEmpty &&
                  (entry.key != 'cf_clearance' || (ua?.isNotEmpty ?? false)))
                io.Cookie(entry.key, entry.value)
                  ..domain = '.nhentai.net'
                  ..path = '/',
          ];
          network.cookieJar!
              .saveFromResponse(Uri.parse(network.baseUrl), persistable);
          network.logged = true;
          final source = ComicSource.find('nhentai');
          if (source != null) {
            source.data['account'] = 'ok';
            unawaited(source.saveData().catchError((_) {}));
          }
          timer?.cancel();
        },
        close: close,
      );
    } catch (e) {
      // WebView lifecycle failures are transient; the next poll may succeed.
      debugPrint('nhentai login probe failed: ${e.runtimeType}');
    }
  }

  void poll(Future<void> Function() check) {
    timer = Timer.periodic(const Duration(milliseconds: 800), (current) {
      if (!flow.active) {
        current.cancel();
      } else {
        unawaited(check());
      }
    });
  }

  var prefillDone = false;
  InAppWebViewController? activeMobileController;
  Future<void> tryPrefill(InAppWebViewController controller) async {
    if (prefillDone || prefillUsername == null || prefillPassword == null)
      return;
    try {
      final res = await controller.evaluateJavascript(source: '''
(() => {
  const u = document.querySelector('input[name="username_or_email"]');
  const p = document.querySelector('input[name="password"]');
  if (!u || !p) return 'no-fields';
  const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
  setter.call(u, ${jsonEncode(prefillUsername)});
  u.dispatchEvent(new Event('input', {bubbles: true}));
  u.dispatchEvent(new Event('change', {bubbles: true}));
  setter.call(p, ${jsonEncode(prefillPassword)});
  p.dispatchEvent(new Event('input', {bubbles: true}));
  p.dispatchEvent(new Event('change', {bubbles: true}));
  return 'filled';
})()
''');
      if (res?.toString().contains('filled') == true) {
        prefillDone = true;
        showToast(message: '已填入邮箱和密码，请在页面中完成验证并点击登录');
      }
    } catch (_) {}
  }

  try {
    if (App.isDesktop && await DesktopWebview.isAvailable()) {
      late DesktopWebview webview;
      Future<void> check() => tryComplete(
            getCookies: () => webview.getCookies('${network.baseUrl}/'),
            evaluateJavascript: () => webview.evaluateJavascript(storageScript),
            getUA: () async => webview.userAgent,
            close: webview.close,
          );
      webview = DesktopWebview(
        initialUrl: '${network.baseUrl}/login/?next=/',
        onNavigation: (url, _) {
          if (!url.contains('/login')) unawaited(check());
        },
        onTitleChange: (_, __) => unawaited(check()),
        onClose: stop,
      );
      poll(check);
      unawaited(webview.open());
    } else if (App.isMobile) {
      Future<void> Function()? check;
      final route = App.globalTo(() => AppWebview(
            initialUrl: '${network.baseUrl}/login/?next=/',
            singlePage: true,
            onStarted: (controller) {
              activeMobileController = controller;
              check = () => tryComplete(
                    getCookies: () async =>
                        await controller.getCookies('${network.baseUrl}/') ??
                        {},
                    evaluateJavascript: () =>
                        controller.evaluateJavascript(source: storageScript),
                    getUA: controller.getUA,
                    close: App.globalBack,
                  );
            },
            onTitleChange: (_, controller) =>
                unawaited(check?.call() ?? Future.value()),
            onClose: stop,
            onCookieLogin: (context, controller) {
              unawaited(() async {
                if (await _showManualNhCookieLoginDialog(context)) {
                  manualLogin = true;
                  stop();
                  if (context.mounted) App.globalBack();
                }
              }());
            },
            onExtractCookie: (context, controller) {
              _showExtractNhCookieDialog(context, controller);
            },
          ));
      unawaited(route.whenComplete(stop));
      poll(() async {
        final c = activeMobileController;
        if (c != null) await tryPrefill(c);
        await check?.call();
      });
    } else {
      stop();
      showToast(message: '当前设备不支持'.tl);
    }
  } catch (e) {
    stop();
    debugPrint('nhentai login window failed: ${e.runtimeType}');
  }
  final success = await flow.result;
  return success || manualLogin;
}

typedef _NhentaiCaptchaResult = ({
  String token,
  Map<String, String> cookies,
  String? userAgent,
});

const _nhentaiCaptchaScript = '''(() => {
  const input = document.querySelector('[name="cf-turnstile-response"]') ||
      document.querySelector('[name="captcha_response"]');
  return input?.value || '';
})();''';

String? _captchaToken(dynamic value) {
  if (value is! String) return null;
  if (value.startsWith('"')) {
    try {
      value = jsonDecode(value);
    } on FormatException {
      return null;
    }
    if (value is! String) return null;
  }
  final token = value.trim();
  return token.isEmpty || token == 'null' || token == 'undefined'
      ? null
      : token;
}

Future<String?> _verifyNhentaiCaptcha(
    NhentaiNetwork network, CancelToken cancelToken) async {
  final config =
      await NhentaiLoginApi(dio: network.dio, baseUrl: network.baseUrl)
          .getCaptchaConfig(cancelToken);
  if (config.provider != 'turnstile') {
    throw const FormatException('Unsupported CAPTCHA provider');
  }
  if (cancelToken.isCancelled) return null;
  // Use the official page's widget so its site key and action stay in sync.
  final result = App.isDesktop
      ? await _desktopNhentaiCaptcha(network.baseUrl, cancelToken)
      : await App.globalTo<_NhentaiCaptchaResult>(
          () => _NhentaiCaptchaPage(baseUrl: network.baseUrl));
  if (result == null || cancelToken.isCancelled) return null;
  final ua = result.userAgent;
  if (ua != null && ua.isNotEmpty) {
    appdata.implicitData[3] = ua;
    appdata.writeImplicitData();
    final clearance = result.cookies['cf_clearance'];
    if (clearance != null && clearance.isNotEmpty) {
      network.cookieJar!.saveFromResponse(Uri.parse(network.baseUrl), [
        io.Cookie('cf_clearance', clearance)
          ..domain = '.nhentai.net'
          ..path = '/',
      ]);
    }
  }
  return result.token;
}

Future<_NhentaiCaptchaResult?> _desktopNhentaiCaptcha(
    String baseUrl, CancelToken cancelToken) async {
  if (!await DesktopWebview.isAvailable()) {
    throw const FormatException('Unsupported webview');
  }
  final result = Completer<_NhentaiCaptchaResult?>();
  Timer? timer;
  var probing = false;
  late DesktopWebview webview;

  Future<void> probe() async {
    if (result.isCompleted || probing) return;
    probing = true;
    try {
      final url =
          _captchaToken(await webview.evaluateJavascript('location.href'));
      if (Uri.tryParse(url ?? '')?.origin != Uri.parse(baseUrl).origin) return;
      final token = _captchaToken(
          await webview.evaluateJavascript(_nhentaiCaptchaScript));
      if (token == null || result.isCompleted) return;
      final cookies = await webview.getCookies('$baseUrl/');
      if (result.isCompleted) return;
      result.complete((
        token: token,
        cookies: cookies,
        userAgent: webview.userAgent,
      ));
      timer?.cancel();
      webview.close();
    } catch (error) {
      debugPrint('nhentai CAPTCHA probe failed: ${safeNetworkError(error)}');
    } finally {
      probing = false;
    }
  }

  webview = DesktopWebview(
    initialUrl: '$baseUrl/login/?next=/',
    onTitleChange: (_, __) => unawaited(probe()),
    onClose: () {
      timer?.cancel();
      if (!result.isCompleted) result.complete(null);
    },
  );
  unawaited(cancelToken.whenCancel.then((_) {
    if (result.isCompleted) return;
    result.complete(null);
    timer?.cancel();
    webview.close();
  }));
  try {
    await webview.open();
    if (!result.isCompleted) {
      timer = Timer.periodic(
          const Duration(milliseconds: 800), (_) => unawaited(probe()));
    }
    return await result.future;
  } finally {
    timer?.cancel();
    webview.close();
  }
}

class _NhentaiCaptchaPage extends StatefulWidget {
  const _NhentaiCaptchaPage({required this.baseUrl});

  final String baseUrl;

  @override
  State<_NhentaiCaptchaPage> createState() => _NhentaiCaptchaPageState();
}

class _NhentaiCaptchaPageState extends State<_NhentaiCaptchaPage> {
  InAppWebViewController? _controller;
  Timer? _timer;
  bool _probing = false;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
        const Duration(milliseconds: 800), (_) => unawaited(_probe()));
  }

  @override
  void dispose() {
    _completed = true;
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _probe() async {
    final controller = _controller;
    if (controller == null || _probing || _completed || !mounted) return;
    _probing = true;
    try {
      final url = await controller.getUrl();
      if (url == null || url.origin != Uri.parse(widget.baseUrl).origin) return;
      final token = _captchaToken(
          await controller.evaluateJavascript(source: _nhentaiCaptchaScript));
      if (token == null) return;
      final cookies = await controller.getCookies('${widget.baseUrl}/');
      final ua = await controller.getUA();
      if (!mounted || _completed || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _completed = true;
      _timer?.cancel();
      Navigator.of(context).pop<_NhentaiCaptchaResult>(
          (token: token, cookies: cookies ?? {}, userAgent: ua));
    } catch (error) {
      debugPrint('nhentai CAPTCHA probe failed: ${safeNetworkError(error)}');
    } finally {
      _probing = false;
    }
  }

  @override
  Widget build(BuildContext context) => AppWebview(
        initialUrl: '${widget.baseUrl}/login/?next=/',
        singlePage: true,
        onStarted: (controller) => _controller = controller,
        onLoadStop: (_) => unawaited(_probe()),
        onTitleChange: (_, __) => unawaited(_probe()),
      );
}

/// Clears WebView session cookies for nhentai so a previous web login does not
/// silently bypass the next login flow.
Future<void> clearNhentaiWebViewSessionCookies() async {
  try {
    final jar = NhentaiNetwork().cookieJar;
    if (jar != null) {
      jar.deleteUri(Uri.parse('${NhentaiNetwork().baseUrl}/'));
    }
    // Import flutter_inappwebview dynamically via platform interface already imported above.
    await CookieManager.instance().deleteCookies(
        url: WebUri('https://nhentai.net/'), domain: '.nhentai.net');
    await CookieManager.instance().deleteCookies(
        url: WebUri('https://nhentai.net/'), domain: 'nhentai.net');
  } catch (_) {}
}

Future<bool> _nhPasswordWebViewLogin(String username, String password) async {
  return _nhLoginWebview(prefillUsername: username, prefillPassword: password);
}

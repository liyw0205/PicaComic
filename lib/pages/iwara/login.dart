import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/iwara/iwara_auth.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/tools/translations.dart';

/// Read-only hook installed at document start to observe tokens returned to
/// Iwara's own login/token endpoints (without interfering with page requests).
const _iwaraCaptureHookScript = r'''
(function () {
  if (window.__iwaraSessionHooked) return;
  window.__iwaraSessionHooked = true;
  window.__iwaraAuth = { refresh: '', access: '', lastError: '' };
  function store(url, body) {
    try {
      if (!body) return;
      var d = JSON.parse(body);
      if (url.indexOf('/user/login') !== -1) {
        if (d.token) window.__iwaraAuth.refresh = d.token;
        else if (d.message) window.__iwaraAuth.lastError = String(d.message);
      }
      if (url.indexOf('/user/token') !== -1) {
        if (d.accessToken) window.__iwaraAuth.access = d.accessToken;
        else if (d.message) window.__iwaraAuth.lastError = String(d.message);
      }
    } catch (_) {}
  }
  var origFetch = window.fetch;
  window.fetch = function () {
    var u = '';
    try { u = typeof arguments[0] === 'string' ? arguments[0] : (arguments[0] && arguments[0].url) || ''; } catch (_) {}
    return origFetch.apply(this, arguments).then(function (res) {
      try {
        if (u.indexOf('/user/login') !== -1 || u.indexOf('/user/token') !== -1) {
          res.clone().text().then(function (t) { store(u, t); }).catch(function () {});
        }
      } catch (_) {}
      return res;
    });
  };
  var origOpen = XMLHttpRequest.prototype.open;
  var origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) {
    this.__iwaraReqUrl = String(u || '');
    return origOpen.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function () {
    var xhr = this;
    if (xhr.__iwaraReqUrl.indexOf('/user/login') !== -1 || xhr.__iwaraReqUrl.indexOf('/user/token') !== -1) {
      xhr.addEventListener('load', function () {
        try { store(xhr.__iwaraReqUrl, xhr.responseText); } catch (_) {}
      });
    }
    return origSend.apply(this, arguments);
  };
})();
''';

/// Opens a single full-screen Iwara login page on the root Navigator so it
/// never gets trapped inside nested PopUpWidget navigators.
Future<void> openIwaraEmailLogin(BuildContext context) async {
  await App.navigatorKey.currentState?.push<bool>(
    MaterialPageRoute<bool>(builder: (_) => const IwaraEmailLoginPage()),
  );
}

/// Web login shares the exact same full-screen page with no email prefill so
/// the user can type or use saved autofill on the official page directly.
Future<void> openIwaraWebLogin(BuildContext context) async {
  await App.navigatorKey.currentState?.push<bool>(
    MaterialPageRoute<bool>(
        builder: (_) => const IwaraEmailLoginPage(webOnly: true)),
  );
}

class IwaraEmailLoginPage extends StatefulWidget {
  const IwaraEmailLoginPage({super.key, this.webOnly = false});

  final bool webOnly;

  /// Currently mounted Iwara login WebView controller (for MCP diagnostics).
  static InAppWebViewController? debugActiveController;

  @override
  State<IwaraEmailLoginPage> createState() => _IwaraEmailLoginPageState();
}

class _IwaraEmailLoginPageState extends State<IwaraEmailLoginPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  InAppWebViewController? _controller;
  Timer? _poll;
  bool _obscure = true;
  bool _busy = false;
  bool _clearedStorage = false;
  bool _finishing = false;
  bool _done = false;
  String _hint = '正在准备官方登录页…';

  @override
  void dispose() {
    if (identical(IwaraEmailLoginPage.debugActiveController, _controller)) {
      IwaraEmailLoginPage.debugActiveController = null;
    }
    _poll?.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _startEmailLogin() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      showToast(message: '请输入邮箱和密码'.tl);
      return;
    }
    if (_busy) return;
    setState(() {
      _busy = true;
      _hint = '正在填入官方登录表单…';
    });
    _fillAndSubmit(email, password);
  }

  Future<void> _fillAndSubmit(String email, String password) async {
    final controller = _controller;
    if (controller == null) return;
    for (var i = 0; i < 30 && mounted; i++) {
      final res = await controller.evaluateJavascript(source: '''
(() => {
  if (location.origin !== 'https://www.iwara.tv') return 'not-origin';
  const u = document.querySelector('input[name="email"]');
  const p = document.querySelector('input[name="password"]');
  if (!u || !p) return 'no-fields';
  const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
  setter.call(u, ${jsonEncode(email)});
  u.dispatchEvent(new Event('input', {bubbles: true}));
  u.dispatchEvent(new Event('change', {bubbles: true}));
  setter.call(p, ${jsonEncode(password)});
  p.dispatchEvent(new Event('input', {bubbles: true}));
  p.dispatchEvent(new Event('change', {bubbles: true}));
  const btn = Array.from(document.querySelectorAll('button')).find(b => /submit|sign in|log in/i.test(b.innerText || ''));
  if (btn) btn.click();
  return btn ? 'submitted' : 'filled-no-btn';
})()
''').timeout(const Duration(seconds: 3)).catchError((_) => 'err');
      final code = (res?.toString() ?? '').replaceAll('"', '');
      if (code == 'submitted') {
        if (mounted) {
          setState(() => _hint = '已提交登录，正在获取凭证…（如有人机验证请点一下）');
        }
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _hint = '官方页面表单尚未加载好，可直接在下方页面手动输入并点 Submit';
      });
    }
  }

  Future<void> _probe(InAppWebViewController controller) async {
    if (_done || _finishing || !mounted) return;
    try {
      // 1. Clear stale localStorage token once on first load (webOnly only
      // clears localStorage; email login also clears old cookies so /login
      // cannot auto-redirect to an old profile).
      if (!_clearedStorage) {
        _clearedStorage = true;
        await controller.evaluateJavascript(
            source:
                'localStorage.removeItem("token"); localStorage.removeItem("accessToken"); "ok";');
        if (!widget.webOnly) {
          try {
            await CookieManager.instance().deleteAllCookies();
          } catch (_) {}
          try {
            await controller.clearCache();
            await controller.reload();
          } catch (_) {}
          if (mounted) setState(() => _hint = '会话已就绪，可点击「开始登录」');
        } else if (mounted) {
          setState(() => _hint = '请在下方官方页面输入账号密码并点击 Submit');
        }
        return;
      }

      // 2. Read captured tokens and storage token.
      final raw = await controller.evaluateJavascript(source: r'''
JSON.stringify({
  refresh: (window.__iwaraAuth && window.__iwaraAuth.refresh) || localStorage.getItem('token') || '',
  access: (window.__iwaraAuth && window.__iwaraAuth.access) || '',
  lastError: (window.__iwaraAuth && window.__iwaraAuth.lastError) || '',
  href: location.href,
})
''').timeout(const Duration(seconds: 3));
      var text = raw?.toString() ?? '';
      if (text.startsWith('"')) {
        try {
          text = jsonDecode(text) as String;
        } catch (_) {}
      }
      if (text.isEmpty) return;
      final map = Map<String, dynamic>.from(jsonDecode(text) as Map);
      final refresh = (map['refresh'] as String? ?? '').trim();
      final access = (map['access'] as String? ?? '').trim();
      final lastError = (map['lastError'] as String? ?? '').trim();

      if (access.isEmpty && refresh.isEmpty) {
        if (lastError.isNotEmpty && mounted) {
          setState(() {
            _busy = false;
            _hint = '登录未成功：$lastError';
          });
        }
        return;
      }

      _finishing = true;
      if (mounted) setState(() => _hint = '已获取登录凭证，正在完成登录…');

      // Exchange refresh -> access if we only have refresh token (with bounded retry).
      var finalAccess = access;
      var finalRefresh = refresh;
      var userName = '';
      String errMsg = '';

      if (finalAccess.isEmpty) {
        for (var attempt = 0; attempt < 3 && mounted; attempt++) {
          final exRaw = await controller.evaluateJavascript(source: '''
(async () => {
  try {
    const t = localStorage.getItem('token') || '${refresh.replaceAll("'", '')}';
    const r = await fetch('https://api.iwara.tv/user/token', {
      method: 'POST',
      headers: {
        'Authorization': 'Bearer ' + t,
        'X-Site': location.hostname,
        'Accept': 'application/json, text/plain, */*',
      },
    });
    const bodyText = await r.text();
    let d = null; try { d = JSON.parse(bodyText); } catch (_) {}
    if (r.status !== 200 || !d || !d.accessToken) {
      return JSON.stringify({error: 'HTTP ' + r.status, msg: (d && d.message) || bodyText.slice(0, 60)});
    }
    let name = '';
    try {
      const u = await fetch('https://api.iwara.tv/user', {
        headers: {'Authorization': 'Bearer ' + d.accessToken, 'X-Site': location.hostname, 'Accept': 'application/json'},
      });
      const ud = await u.json().catch(() => ({}));
      if (u.status === 200 && ud.user) name = ud.user.name || ud.user.username || '';
    } catch (_) {}
    return JSON.stringify({access: d.accessToken, name: name});
  } catch (e) {
    return JSON.stringify({error: String(e)});
  }
})()
''').timeout(const Duration(seconds: 15));
          var t2 = exRaw?.toString() ?? '';
          if (t2.startsWith('"')) {
            try {
              t2 = jsonDecode(t2) as String;
            } catch (_) {}
          }
          final m2 = t2.isEmpty
              ? <String, dynamic>{'error': 'empty'}
              : Map<String, dynamic>.from(jsonDecode(t2) as Map);
          if ((m2['access'] as String? ?? '').isNotEmpty) {
            finalAccess = m2['access'] as String;
            userName = m2['name'] as String? ?? '';
            break;
          }
          errMsg =
              '${m2['error']}${(m2['msg'] as String? ?? '').isNotEmpty ? ' ${m2['msg']}' : ''}';
          if (attempt < 2 && mounted) {
            setState(() => _hint = '凭证请求返回 $errMsg，重试中 (${attempt + 2}/3)…');
          }
          await Future<void>.delayed(
              Duration(milliseconds: 1200 * (attempt + 1)));
        }
      }

      if (finalAccess.isEmpty) {
        _finishing = false;
        if (mounted) {
          setState(() {
            _busy = false;
            _hint = '获取访问凭证失败：$errMsg';
          });
        }
        return;
      }

      if (finalRefresh.isEmpty) {
        final rRaw = await controller.evaluateJavascript(
            source: 'localStorage.getItem("token") || "";');
        finalRefresh = (rRaw?.toString() ?? '').replaceAll('"', '').trim();
      }
      if (finalRefresh.isEmpty) {
        finalRefresh = IwaraAuth.instance.currentRefreshToken ?? '';
      }
      if (finalRefresh.isEmpty) {
        _finishing = false;
        if (mounted) {
          setState(() {
            _busy = false;
            _hint = '未获取到刷新凭证，请重新在下方页面登录';
          });
        }
        return;
      }

      if (userName.isEmpty) {
        userName = await _readName(controller, finalAccess) ?? '';
      }

      await _syncCookies(controller);
      final ok = await IwaraAuth.instance.completeSession(
        refreshToken: finalRefresh,
        accessToken: finalAccess,
        username: (userName.isNotEmpty && !userName.contains('{}'))
            ? userName
            : 'Iwara',
      );
      _done = ok;
      if (!mounted) return;
      if (ok) {
        showToast(message: '登录成功'.tl);
        Navigator.of(context).pop(true);
      } else {
        _finishing = false;
        setState(() {
          _busy = false;
          _hint = '登录状态保存失败，请重试';
        });
      }
    } catch (_) {
      _finishing = false;
    }
  }

  Future<String?> _readName(
      InAppWebViewController controller, String access) async {
    try {
      await controller.evaluateJavascript(source: '''
window.__iwaraNameResult = null;
(async () => {
  try {
    const u = await fetch('https://api.iwara.tv/user', {
      headers: {'Authorization': 'Bearer $access', 'X-Site': location.hostname, 'Accept': 'application/json'},
    });
    const ud = await u.json().catch(() => ({}));
    window.__iwaraNameResult = (u.status === 200 && ud.user) ? (ud.user.name || ud.user.username || '') : '';
  } catch (_) { window.__iwaraNameResult = ''; }
})();
"started";
''');
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final r = await controller.evaluateJavascript(
            source: 'window.__iwaraNameResult');
        final raw = r?.toString() ?? '';
        if (raw.isNotEmpty && raw != 'null') {
          var clean = raw;
          if (clean.startsWith('"') &&
              clean.endsWith('"') &&
              clean.length >= 2) {
            clean = clean.substring(1, clean.length - 1);
          }
          return clean.trim();
        }
      }
      return '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _syncCookies(InAppWebViewController controller) async {
    try {
      final webCookies = await CookieManager.instance()
          .getCookies(url: WebUri('$iwaraBaseUrl/'));
      final jar = SingleInstanceCookieJar.instance;
      if (jar != null && webCookies.isNotEmpty) {
        jar.saveFromResponse(Uri.parse('$iwaraBaseUrl/'), [
          for (final c in webCookies)
            io.Cookie(c.name, c.value?.toString() ?? '')
              ..domain = c.domain ?? '.iwara.tv'
              ..path = c.path ?? '/',
        ]);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.webOnly ? 'Iwara 网页登录' : 'Iwara 登录'),
        actions: [
          IconButton(
            tooltip: '刷新页面',
            onPressed: () {
              _busy = false;
              setState(() => _hint = '正在重新加载官方登录页…');
              unawaited(_controller?.reload());
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!widget.webOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Column(children: [
                TextField(
                  key: const Key('iwara-login-email'),
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '邮箱（注册邮箱，非昵称）',
                    hintText: 'name@example.com',
                    prefixIcon: Icon(Icons.alternate_email, size: 20),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: TextField(
                      key: const Key('iwara-login-password'),
                      controller: _password,
                      obscureText: _obscure,
                      enabled: !_busy,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: '密码'.tl,
                        prefixIcon: const Icon(Icons.lock_outline, size: 20),
                        border: const OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _startEmailLogin(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: _obscure ? '显示密码' : '隐藏密码',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(_obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                  ),
                  FilledButton.icon(
                    key: const Key('iwara-login-submit'),
                    onPressed: _busy ? null : _startEmailLogin,
                    icon: const Icon(Icons.login, size: 18),
                    label: Text(_busy ? '登录中' : '登录'),
                  ),
                ]),
              ]),
            ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            color: colors.primaryContainer,
            child: Text(_hint,
                key: const Key('iwara-login-hint'),
                style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri('$iwaraBaseUrl/login')),
              initialUserScripts: UnmodifiableListView<UserScript>([
                UserScript(
                  source: _iwaraCaptureHookScript,
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  forMainFrameOnly: true,
                ),
              ]),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                thirdPartyCookiesEnabled: true,
              ),
              onWebViewCreated: (controller) {
                _controller = controller;
                IwaraEmailLoginPage.debugActiveController = controller;
                _poll = Timer.periodic(const Duration(milliseconds: 1000),
                    (_) => unawaited(_probe(controller)));
              },
              onLoadStop: (controller, url) => unawaited(_probe(controller)),
            ),
          ),
        ],
      ),
    );
  }
}

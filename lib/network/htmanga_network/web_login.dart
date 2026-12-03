import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as mobile;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

import 'account_session.dart';
import 'htmanga_main_network.dart';

HtAccountSession? _session;

HtAccountSession htAccountSession() {
  final source = ComicSource.find('htmanga')!;
  final jar = SingleInstanceCookieJar.instance!;
  final site = Uri.parse(HtmangaNetwork.baseUrl);
  final previous = _session;
  if (previous != null &&
      identical(previous.source, source) &&
      identical(previous.cookieJar, jar) &&
      previous.site == site) {
    return previous;
  }
  previous?.invalidate();
  return _session = HtAccountSession(
    source: source,
    cookieJar: jar,
    site: site,
    isCurrent: () =>
        identical(ComicSource.find('htmanga'), source) &&
        identical(SingleInstanceCookieJar.instance, jar) &&
        Uri.tryParse(HtmangaNetwork.baseUrl) == site,
  );
}

Future<Res<bool>> htPasswordLogin(String account, String password,
    {HtAccountSession? session, HtmangaNetwork? network}) async {
  final target = session ?? htAccountSession();
  final attempt = target.begin();
  final candidate = CookieJarSql(':memory:');
  try {
    final result = await (network ?? HtmangaNetwork()).loginWithCookies(
      account,
      password,
      cookieJar: candidate,
      site: target.site,
      cancelToken: attempt.cancelToken,
      isCurrent: () => attempt.isCurrent,
    );
    if (!attempt.isCurrent) return const Res.error('登录已取消');
    if (result.error || result.data != true) return result;
    return await target.commit(
      attempt,
      candidate.loadCookiesForDomains(target.domains),
      account: [account, password],
      name: account,
    );
  } finally {
    attempt.cancel();
    candidate.dispose();
  }
}

io.Cookie mobileLoginCookie(mobile.Cookie cookie, Uri site) =>
    io.Cookie(cookie.name, cookie.value.toString())
      ..domain = cookie.domain ?? site.host
      ..path = cookie.path ?? '/'
      ..expires = cookie.isSessionOnly == true || cookie.expiresDate == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(cookie.expiresDate!)
      ..secure = cookie.isSecure ?? false
      ..httpOnly = cookie.isHttpOnly ?? false;

class HtWebLoginFlow {
  HtWebLoginFlow({required this.session, required this.network})
      : attempt = session.begin();

  final HtAccountSession session;
  final HtmangaNetwork network;
  final HtLoginAttempt attempt;
  bool _busy = false;
  bool _done = false;
  String? _checked;
  DateTime? _retryAfter;
  Completer<void>? _probeDone;

  bool get done => _done;
  bool get active => !_done && attempt.isCurrent;
  Future<void> get settled => _probeDone?.future ?? Future<void>.value();

  void cancel() => attempt.cancel();

  Future<Res<bool>> probe(Iterable<io.Cookie> cookies,
      {bool force = false}) async {
    if (_done) return const Res(true);
    if (_busy || !active) return const Res(false);
    final pending = session.scopedCookies(cookies);
    if (pending.isEmpty) return const Res(false);
    final signature = (pending.map((cookie) => cookie.toString()).toList()
          ..sort())
        .join('\n');
    if (!force &&
        signature == _checked &&
        (_retryAfter == null || DateTime.now().isBefore(_retryAfter!))) {
      return const Res(false);
    }
    _busy = true;
    _probeDone = Completer<void>();
    final candidate = CookieJarSql(':memory:');
    try {
      candidate.saveCookies(pending);
      final result = await network.verifyWebSession(
        site: session.site,
        cookieJar: candidate,
        cancelToken: attempt.cancelToken,
        isCurrent: () => attempt.isCurrent,
      );
      if (!active) return const Res(false);
      if (result.error) {
        _checked = signature;
        _retryAfter = DateTime.now().add(const Duration(seconds: 10));
        return result;
      }
      _checked = signature;
      _retryAfter = DateTime.now().add(const Duration(seconds: 10));
      if (result.data != true) return const Res(false);
      final saved = await session.commit(
        attempt,
        candidate.loadCookiesForDomains(session.domains),
        account: 'web',
        name: '网页会话',
      );
      _done = !saved.error && saved.data == true;
      if (!_done) _checked = null;
      return saved;
    } finally {
      candidate.dispose();
      _busy = false;
      _probeDone!.complete();
    }
  }
}

Future<void> htWebLogin(BuildContext context,
    {HtAccountSession? session, HtmangaNetwork? network}) async {
  final flow = HtWebLoginFlow(
    session: session ?? htAccountSession(),
    network: network ?? HtmangaNetwork(),
  );
  final finished = Completer<void>();
  Timer? timer;
  void finish() {
    flow.cancel();
    timer?.cancel();
    unawaited(flow.settled.then((_) {
      if (!finished.isCompleted) finished.complete();
    }));
  }

  Future<void> check(Future<List<io.Cookie>> Function() readCookies,
      void Function() close, bool force) async {
    if (!flow.active) {
      if (!flow.done) {
        finish();
        close();
      }
      return;
    }
    try {
      final cookies = await readCookies();
      if (!flow.active) return;
      final result = await flow.probe(cookies, force: force);
      if (result.error && force && flow.active && context.mounted) {
        showToast(message: result.errorMessageWithoutNull.tl);
      }
      if (flow.done && !finished.isCompleted) {
        finish();
        close();
      }
    } catch (error) {
      LogManager.addLog(LogLevel.warning, 'HT login',
          'Browser check failed: ${error.runtimeType}');
      if (force && flow.active && context.mounted) {
        showToast(message: '登录验证失败'.tl);
      }
    }
  }

  final loginUrl = flow.session.site.resolve('/users-login.html').toString();
  final cookieUrls = {
    for (final host
        in flow.session.domains.where((host) => !host.startsWith('.')))
      for (final path in const ['/', '/users-addfav-id-210814.html'])
        flow.session.site.replace(host: host, path: path).toString(),
  };
  try {
    if (App.isDesktop && await DesktopWebview.isAvailable()) {
      if (!context.mounted || !flow.active) return;
      late DesktopWebview webview;
      String? lastTitle;
      Future<void> run(bool force) => check(
            () async => [
              for (final url in cookieUrls) ...await webview.getCookieList(url),
            ],
            webview.close,
            force,
          );
      webview = DesktopWebview(
        initialUrl: loginUrl,
        onStarted: (_) => unawaited(run(true)),
        onNavigation: (_, __) => unawaited(run(true)),
        onTitleChange: (title, _) {
          final changed = lastTitle != title;
          lastTitle = title;
          unawaited(run(changed));
        },
        onClose: finish,
      );
      await webview.open();
      if (!flow.active) {
        webview.close();
        return;
      }
      timer = Timer.periodic(
          const Duration(seconds: 2), (_) => unawaited(run(false)));
    } else if (App.isMobile) {
      if (App.isAndroid &&
          !await mobile.WebViewFeature.isFeatureSupported(
              mobile.WebViewFeature.GET_COOKIE_INFO)) {
        if (context.mounted) showToast(message: '当前 WebView 不支持读取完整 Cookie'.tl);
        return;
      }
      if (!context.mounted || !flow.active) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      mobile.InAppWebViewController? controller;
      late AppPageRoute<void> route;
      void close() {
        if (!navigator.mounted || !route.isActive) return;
        if (route.isCurrent) {
          navigator.pop();
        } else {
          navigator.removeRoute(route);
        }
      }

      Future<void> run(bool force) async {
        final currentController = controller;
        if (currentController == null) return;
        await check(
          () async => [
            for (final url in cookieUrls)
              for (final cookie in await currentController.getCookieList(url))
                mobileLoginCookie(cookie, Uri.parse(url)),
          ],
          close,
          force,
        );
      }

      route = AppPageRoute<void>(
        builder: (_) => PopScope(
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) finish();
          },
          child: AppWebview(
            initialUrl: loginUrl,
            singlePage: true,
            onStarted: (current) => controller = current,
            onLoadStop: (_) => unawaited(run(true)),
            onTitleChange: (_, __) => unawaited(run(true)),
            onCookieLogin: (_, __) => unawaited(run(true)),
            onClose: finish,
          ),
        ),
      );
      unawaited(navigator.push(route).then((_) => finish()));
      timer = Timer.periodic(
          const Duration(seconds: 2), (_) => unawaited(run(false)));
    } else {
      if (context.mounted) showToast(message: '当前设备不支持'.tl);
      return;
    }
    await finished.future;
  } catch (error) {
    LogManager.addLog(LogLevel.warning, 'HT login',
        'Unable to open browser: ${error.runtimeType}');
    if (context.mounted) showToast(message: '无法打开网页登录'.tl);
  } finally {
    finish();
  }
}

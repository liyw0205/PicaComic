import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as web;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/webview_cookies.dart';
import 'package:pica_comic/network/site_account_session.dart';
import 'site.dart';

const missAvCookieDomains = ['missav.ai', '.missav.ai'];

bool isMissAvCookie(Cookie cookie) =>
    cookie.domain == null ||
    missAvCookieDomains.contains(cookie.domain?.toLowerCase());

bool keepMissAvCookie(Cookie cookie, {bool resetSession = false}) =>
    !resetSession &&
    isMissAvCookie(cookie) &&
    const {'cf_clearance', '__cf_bm', '_cfuvid'}.contains(cookie.name) &&
    cookie.value.isNotEmpty &&
    (cookie.expires == null || cookie.expires!.isAfter(DateTime.now()));

Future<List<Cookie>> readMissAvNativeCookies(Uri uri) async {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      final snapshot = await const MethodChannel('pica_comic/webview_cookies')
          .invokeMapMethod<String, dynamic>('read', {'url': uri.toString()});
      if (snapshot != null) {
        return decodeAndroidWebviewCookies(
            uri: uri,
            header: snapshot['header'] as String? ?? '',
            cookieInfo:
                (snapshot['cookieInfo'] as List?)?.cast<String>() ?? []);
      }
    } on MissingPluginException {
      // Older hosts still have the WebView plugin's native CookieManager.
    } on PlatformException {
      // Continue with the plugin reader if the app bridge is unavailable.
    }
  }
  return [
    for (final cookie in await web.CookieManager.instance()
        .getCookies(url: web.WebUri(uri.toString())))
      Cookie(cookie.name, cookie.value?.toString() ?? '')
        ..domain = cookie.domain ?? uri.host
        ..path = cookie.path ?? '/'
        ..expires = cookie.isSessionOnly == true || cookie.expiresDate == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(cookie.expiresDate!)
        ..secure = cookie.isSecure ?? true
        ..httpOnly = cookie.isHttpOnly ?? false
  ];
}

/// Remove unknown account cookies too, retaining only known CF cookies.
Future<List<Cookie>> clearMissAvNativeSession({
  required Iterable<Cookie> storedCookies,
  bool resetSession = false,
  Future<List<Cookie>> Function(Uri)? readCookies,
  Future<void> Function(Uri, Cookie)? deleteCookie,
  bool strict = true,
}) async {
  final cookies = <(String, String?, String?), Cookie>{};
  void collect(Iterable<Cookie> values) {
    for (final cookie in values.where(isMissAvCookie)) {
      cookie.domain ??= 'missav.ai';
      cookie.path ??= '/';
      cookies[(cookie.name, cookie.domain, cookie.path)] = cookie;
    }
  }

  collect(storedCookies);
  final paths = <String>{
    '/',
    for (final cookie in cookies.values) cookie.path ?? '/',
    if (strict) ...{
      '/api/',
      for (final language in MissAvSite.languages.keys) '/$language/',
    },
  };
  Object? failure;
  StackTrace? failureStack;
  for (final path in paths) {
    try {
      collect(await (readCookies ??
              readMissAvNativeCookies)(Uri.https('missav.ai', path))
          .timeout(const Duration(seconds: 3)));
    } catch (error, stack) {
      failure ??= error;
      failureStack ??= stack;
    }
  }
  for (final cookie in cookies.values) {
    if (keepMissAvCookie(cookie, resetSession: resetSession)) continue;
    try {
      await (deleteCookie ?? expireNativeAccountCookie)(
              Uri.https('missav.ai', cookie.path ?? '/'), cookie)
          .timeout(const Duration(seconds: 3));
    } catch (error, stack) {
      failure ??= error;
      failureStack ??= stack;
    }
  }
  // The pinned Android plugin flushes inside deleteCookie and setCookie. Its
  // standalone flush never replies on success. Verify the live store directly.
  if (strict) {
    for (final path in paths) {
      try {
        final remaining = await (readCookies ??
                readMissAvNativeCookies)(Uri.https('missav.ai', path))
            .timeout(const Duration(seconds: 3));
        if (remaining.where(isMissAvCookie).any((cookie) =>
            !keepMissAvCookie(cookie, resetSession: resetSession))) {
          failure ??= StateError('MissAV native cookie cleanup incomplete');
          failureStack ??= StackTrace.current;
        }
      } catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
      }
    }
  }
  if (failure != null) {
    Log.warning(
        'MissAV', 'Native cookie cleanup failed: ${safeNetworkError(failure)}');
    if (strict) Error.throwWithStackTrace(failure, failureStack!);
  }
  return cookies.values
      .where((cookie) => keepMissAvCookie(cookie, resetSession: resetSession))
      .toList();
}

Future<void> replaceMissAvNativeCookies(List<Cookie> cookies) async {
  // Keep cf_clearance and the other Cloudflare session cookies in the WebView
  // store. Wiping them forced a brand-new challenge after every login. Old
  // account cookies are best-effort to clear because inferred host/path pairs
  // cannot always be deleted cleanly; the new cookies are verified strictly.
  await clearMissAvNativeSession(
      storedCookies: cookies, resetSession: false, strict: false);
  final manager = web.CookieManager.instance();
  for (final cookie in cookies.where(isMissAvCookie)) {
    final saved = await manager
        .setCookie(
            url: web.WebUri(
                Uri.https('missav.ai', cookie.path ?? '/').toString()),
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain ?? '.missav.ai',
            path: cookie.path ?? '/',
            expiresDate: cookie.expires?.millisecondsSinceEpoch,
            isSecure: cookie.secure,
            isHttpOnly: cookie.httpOnly)
        .timeout(const Duration(seconds: 3));
    if (!saved) throw StateError('MissAV native cookie save failed');
  }
  final remaining = await readMissAvNativeCookies(Uri.https('missav.ai', '/'))
      .timeout(const Duration(seconds: 3));
  if (cookies.any((cookie) => !remaining.any(
      (saved) => saved.name == cookie.name && saved.value == cookie.value))) {
    throw StateError('MissAV native cookies could not be verified');
  }
}

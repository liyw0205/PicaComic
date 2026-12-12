import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as web;
import 'package:pica_comic/network/webview_cookies.dart';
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

Future<List<Cookie>> _readNativeCookies(Uri uri) async {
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

Future<void> _deleteNativeCookie(Uri uri, Cookie cookie) async {
  final deleted = await web.CookieManager.instance().deleteCookie(
      url: web.WebUri(uri.toString()),
      name: cookie.name,
      domain: cookie.domain,
      path: cookie.path ?? '/');
  if (!deleted) throw StateError('MissAV native cookie deletion failed');
}

/// Remove unknown account cookies too, retaining only known CF cookies.
Future<List<Cookie>> clearMissAvNativeSession({
  required Iterable<Cookie> storedCookies,
  bool resetSession = false,
  Future<List<Cookie>> Function(Uri)? readCookies,
  Future<void> Function(Uri, Cookie)? deleteCookie,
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
  final paths = {
    '/',
    '/api/',
    for (final language in MissAvSite.languages.keys) '/$language/',
    for (final cookie in cookies.values) cookie.path ?? '/',
  };
  for (final path in paths) {
    collect(
        await (readCookies ?? _readNativeCookies)(Uri.https('missav.ai', path))
            .timeout(const Duration(seconds: 3)));
  }
  for (final cookie in cookies.values) {
    if (keepMissAvCookie(cookie, resetSession: resetSession)) continue;
    await (deleteCookie ?? _deleteNativeCookie)(
            Uri.https('missav.ai', cookie.path ?? '/'), cookie)
        .timeout(const Duration(seconds: 3));
  }
  if (deleteCookie == null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android) {
    await web.CookieManager.instance()
        .flush()
        .timeout(const Duration(seconds: 3));
  }
  for (final path in {
    ...paths,
    for (final cookie in cookies.values) cookie.path ?? '/'
  }) {
    final remaining =
        await (readCookies ?? _readNativeCookies)(Uri.https('missav.ai', path))
            .timeout(const Duration(seconds: 3));
    if (remaining.where(isMissAvCookie).any(
        (cookie) => !keepMissAvCookie(cookie, resetSession: resetSession))) {
      throw StateError('MissAV native cookie cleanup incomplete');
    }
  }
  return cookies.values
      .where((cookie) => keepMissAvCookie(cookie, resetSession: resetSession))
      .toList();
}

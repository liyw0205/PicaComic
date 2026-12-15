import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as web;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/webview_cookies.dart';

Future<List<Cookie>> _readNativeCookies(Uri uri) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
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
      // Older hosts still expose the WebView plugin's cookie manager.
    } on PlatformException {
      // A bridge read failure must not prevent the plugin fallback from trying.
    }
  }
  return [
    for (final native in await web.CookieManager.instance()
        .getCookies(url: web.WebUri(uri.toString())))
      Cookie(native.name, native.value?.toString() ?? '')
        ..domain = native.domain?.toLowerCase() ?? uri.host
        ..path = native.path ?? '/'
        ..expires = native.isSessionOnly == true || native.expiresDate == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(native.expiresDate!)
        ..secure = native.isSecure ?? true
        ..httpOnly = native.isHttpOnly ?? false
  ];
}

/// Expire both possible scopes when Android cannot report host-only metadata.
/// The caller verifies the store after the whole batch; an acknowledgement for
/// a redundant scope is not evidence that an account cookie remains.
typedef NativeCookieWriter = Future<bool> Function({
  required Uri uri,
  required String name,
  required String value,
  required String path,
  required String? domain,
  required int expiresDate,
  required int maxAge,
  required bool isSecure,
  required bool isHttpOnly,
});

Future<void> expireNativeAccountCookie(Uri uri, Cookie cookie,
    {NativeCookieWriter? setCookie}) async {
  final host = cookie.domain?.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  if (host != null && host != uri.host) {
    throw ArgumentError('Cookie does not belong to this account origin');
  }
  final hostPrefix = cookie.name.startsWith('__Host-');
  final path = hostPrefix ? '/' : cookie.path ?? '/';
  for (final domain in <String?>{null, if (!hostPrefix) '.${uri.host}'}) {
    if (setCookie != null) {
      await setCookie(
              uri: uri.replace(path: path),
              name: cookie.name,
              value: '',
              path: path,
              domain: domain,
              maxAge: -1,
              expiresDate: 0,
              isSecure: uri.scheme == 'https',
              isHttpOnly: cookie.httpOnly ||
                  cookie.name.startsWith('__Http-') ||
                  cookie.name.startsWith('__Host-Http-'))
          .timeout(const Duration(seconds: 3));
    } else {
      await _deleteNativeCookie(
              uri: uri.replace(path: path),
              name: cookie.name,
              path: path,
              domain: domain)
          .timeout(const Duration(seconds: 3));
    }
  }
}

/// Native WebView deletion is more reliable than writing an expired cookie on
/// Android. Keep the expired-cookie writer above injectable for protocol tests
/// and older hosts, but use the platform delete operation in production.
Future<bool> _deleteNativeCookie({
  required Uri uri,
  required String name,
  required String path,
  required String? domain,
}) =>
    web.CookieManager.instance()
        .deleteCookie(
          url: web.WebUri(uri.toString()),
          name: name,
          path: path,
          domain: domain,
        )
        .timeout(const Duration(seconds: 3));

Future<void> clearSiteAccountCookies(CookieJarSql jar, Uri origin,
    {bool strict = true}) async {
  final domains = <String>{origin.host, '.${origin.host}'};
  const cfCookieNames = {'cf_clearance', '__cf_bm', '_cfuvid'};
  const timeout = Duration(seconds: 3);
  final retained = <(String, String, String), Cookie>{};
  final stored = jar.loadCookiesForDomains(domains);
  final resumeCookies = jar.pauseResponseCookiesForDomains(domains);

  void keepCloudflareCookie(Cookie cookie) {
    final domain = cookie.domain;
    if (domain == null ||
        !domains.contains(domain) ||
        !cfCookieNames.contains(cookie.name) ||
        cookie.value.isEmpty ||
        cookie.expires?.isBefore(DateTime.now()) == true) {
      return;
    }
    cookie.path ??= '/';
    retained[(cookie.name, domain, cookie.path!)] = cookie;
  }

  for (final cookie in stored) {
    keepCloudflareCookie(cookie);
  }

  Object? failure;
  StackTrace? failureStack;
  void recordFailure(Object error, StackTrace stack) {
    failure ??= error;
    failureStack ??= stack;
  }

  try {
    if (!kIsWeb &&
        const {TargetPlatform.android, TargetPlatform.iOS}
            .contains(defaultTargetPlatform)) {
      final manager = web.CookieManager.instance();
      final paths = <String>{
        '/',
        for (final cookie in stored) cookie.path ?? '/',
        if (strict) ...{
          '/login',
          '/my/',
          '/user/',
          '/members/',
          '/watch',
        },
      };
      final nativeCookies = <(String, String?, String?), Cookie>{
        for (final cookie in stored)
          (cookie.name, cookie.domain, cookie.path): cookie,
      };
      for (final path in paths.toList()) {
        final uri = origin.replace(path: path, query: null, fragment: null);
        try {
          for (final cookie in await _readNativeCookies(uri).timeout(timeout)) {
            nativeCookies[(cookie.name, cookie.domain, cookie.path)] = cookie;
          }
        } catch (error, stack) {
          recordFailure(error, stack);
        }
      }
      paths.addAll(nativeCookies.values.map((cookie) => cookie.path ?? '/'));
      for (final cookie in nativeCookies.values) {
        final domain = cookie.domain?.toLowerCase();
        if (domain != null && !domains.contains(domain)) continue;
        final path = cookie.path?.startsWith('/') == true ? cookie.path! : '/';
        if (cfCookieNames.contains(cookie.name) &&
            cookie.value.isNotEmpty &&
            cookie.expires?.isAfter(DateTime.now()) != false) {
          keepCloudflareCookie(cookie);
          continue;
        }
        try {
          await expireNativeAccountCookie(origin.replace(path: path), cookie);
        } catch (error, stack) {
          recordFailure(error, stack);
        }
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          await manager.flush().timeout(timeout);
        } catch (error, stack) {
          recordFailure(error, stack);
        }
      }
      if (strict) {
        for (final path in paths) {
          try {
            final remaining =
                await _readNativeCookies(origin.replace(path: path))
                    .timeout(timeout);
            if (remaining.any((cookie) =>
                (cookie.domain == null ||
                    domains.contains(cookie.domain!.toLowerCase())) &&
                !cfCookieNames.contains(cookie.name))) {
              recordFailure(
                  StateError('Native WebView cookie cleanup incomplete'),
                  StackTrace.current);
            }
          } catch (error, stack) {
            recordFailure(error, stack);
          }
        }
      }
    }
  } catch (error, stack) {
    recordFailure(error, stack);
  } finally {
    try {
      // The native store is best effort. The app's request jar must still be
      // cleared so a failed WebView read cannot immediately restore login.
      jar.replaceCookiesForDomains(domains, retained.values);
    } catch (error, stack) {
      recordFailure(error, stack);
    } finally {
      resumeCookies();
    }
  }
  if (failure != null) {
    Log.warning('Account',
        'Native cookie cleanup failed for ${origin.host}: ${safeNetworkError(failure)}');
    if (strict) Error.throwWithStackTrace(failure!, failureStack!);
  }
}

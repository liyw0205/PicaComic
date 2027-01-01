import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists Cloudflare clearance cookies + matching User-Agent across app
/// restarts.
///
/// Stored under `cf.session.<origin>` in SharedPreferences. SharedPreferences
/// backup/restore uses an explicit key allowlist (`recoverablePreferenceKeys`)
/// and does not include `cf.session.*`, so backups never export CF state and
/// restoring a backup never overwrites/clears it.
const _keyPrefix = 'cf.session.';
const _cfNames = {'cf_clearance', '__cf_bm', '_cfuvid'};

/// Fallback lifetime when the server issues a session-only cf_clearance.
const _defaultLifetime = Duration(hours: 20);

Future<void> savePersistedCloudflareSession(
    Uri origin, Iterable<io.Cookie> cookies, String? userAgent) async {
  final clearance = cookies
      .where((c) => c.name == 'cf_clearance' && c.value.trim().isNotEmpty)
      .firstOrNull;
  if (clearance == null) return;
  final now = DateTime.now();
  final expires = clearance.expires != null &&
          clearance.expires!.isAfter(now.add(const Duration(minutes: 5)))
      ? clearance.expires!
      : now.add(_defaultLifetime);
  final entries = <Map<String, Object?>>[];
  for (final c in cookies) {
    if (!_cfNames.contains(c.name) || c.value.trim().isEmpty) continue;
    entries.add({
      'name': c.name,
      'value': c.value,
      'domain': (c.domain?.isNotEmpty == true ? c.domain : '.${origin.host}'),
      'path': c.path ?? '/',
      'secure': c.secure,
      'httpOnly': c.httpOnly,
    });
  }
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
      '$_keyPrefix${origin.origin}',
      jsonEncode({
        'origin': origin.origin,
        'host': origin.host,
        'ua': userAgent?.trim(),
        'expiresAt': expires.millisecondsSinceEpoch,
        'cookies': entries,
      }));
}

typedef PersistedCloudflareNativeSync = Future<void> Function(
    Uri origin, List<io.Cookie> cookies, int expiresMs);

/// Restores persisted CF cookies into [jar] (Dio) and into the native WebView
/// CookieManager (as persistent cookies with future expiry, so Android's
/// WebView process restart does not wipe them).
///
/// Set [syncWebView] to false when the caller must not be blocked by native
/// WebView cookie writes (startup restores the Dio jar only and schedules the
/// WebView sync as deferred work).
Future<int> restorePersistedCloudflareSessions({
  CookieJarSql? jar,
  bool syncWebView = true,
  PersistedCloudflareNativeSync? nativeSync,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final targetJar = jar ?? SingleInstanceCookieJar.instance;
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  var restored = 0;
  for (final key in prefs.getKeys().where((k) => k.startsWith(_keyPrefix))) {
    try {
      final raw = prefs.getString(key);
      if (raw == null) continue;
      final data = jsonDecode(raw);
      if (data is! Map || data['expiresAt'] is! int) continue;
      final expiresMs = data['expiresAt'] as int;
      if (expiresMs <= nowMs + const Duration(minutes: 5).inMilliseconds) {
        await prefs.remove(key);
        continue;
      }
      final host = data['host'] as String? ?? '';
      final origin = Uri.parse(data['origin'] as String? ?? 'https://$host');
      if (origin.host.isEmpty) continue;
      final list =
          (data['cookies'] as List? ?? const []).whereType<Map>().toList();
      final ioCookies = <io.Cookie>[];
      for (final item in list) {
        final name = item['name'] as String?, value = item['value'] as String?;
        if (name == null || value == null || value.isEmpty) continue;
        final cookie = io.Cookie(name, value)
          ..domain = (item['domain'] as String?) ?? '.${origin.host}'
          ..path = (item['path'] as String?) ?? '/'
          ..expires = DateTime.fromMillisecondsSinceEpoch(expiresMs)
          ..secure = item['secure'] as bool? ?? true
          ..httpOnly = item['httpOnly'] as bool? ?? true;
        ioCookies.add(cookie);
        targetJar?.saveCookies([cookie]);
      }
      if (ioCookies.isEmpty) continue;
      restored++;
      if (!syncWebView) continue;
      if (nativeSync != null) {
        await nativeSync(origin, ioCookies, expiresMs);
        continue;
      }
      if (kIsWeb ||
          !(defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)) {
        continue;
      }
      // Write into the WebView native store with an explicit expiresDate so
      // the OS/browser treats cf_clearance as a persistent cookie, not a
      // session cookie that vanishes when the app process restarts.
      //
      // The native cookie store stalls on some devices. Each write is isolated
      // so one stalled cookie cannot drop the rest of this origin's session,
      // and the flush still runs for the cookies that did land. The Dio jar is
      // already restored at this point, so a failed mirror only affects
      // WebView-based requests and is reported once per origin.
      final cm = CookieManager.instance();
      var failed = 0;
      for (final cookie in ioCookies) {
        final domain = cookie.domain ?? '.${origin.host}';
        try {
          await cm.setCookie(
            url: WebUri('${origin.scheme}://${origin.host}/'),
            name: cookie.name,
            value: cookie.value,
            domain: domain.startsWith('.') ? domain : '.$domain',
            path: cookie.path ?? '/',
            expiresDate: expiresMs,
            isSecure: cookie.secure,
            isHttpOnly: cookie.httpOnly,
          ).timeout(const Duration(seconds: 3));
        } catch (error) {
          failed++;
        }
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          await cm.flush().timeout(const Duration(seconds: 3));
        } catch (error) {
          failed++;
        }
      }
      if (failed > 0) {
        Log.warning('Cloudflare',
            'WebView cookie mirror incomplete for ${origin.host} '
            '($failed/${ioCookies.length + 1}); HTTP requests keep the '
            'restored session');
      }
    } catch (error) {
      Log.warning('Cloudflare',
          'Restore persisted CF session skipped: ${safeNetworkError(error)}');
    }
  }
  return restored;
}

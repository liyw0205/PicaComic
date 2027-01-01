import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cloudflare_session_persistence.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'persisted CF sessions survive restart into a fresh cookie jar and never back up via prefs allowlist',
      () async {
    final dir = await Directory.systemTemp.createTemp('cf-persist-test-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final jar1 = CookieJarSql('${dir.path}/cookies1.db');
    final cookie = io.Cookie('cf_clearance', 'token-abc')
      ..domain = '.hanime1.me'
      ..path = '/'
      ..secure = true
      ..httpOnly = true;
    jar1.saveCookies([cookie]);
    await savePersistedCloudflareSession(
        Uri.parse('https://hanime1.me'), [cookie], 'TestUA/1.0');
    jar1.dispose();

    // Simulate process restart: SharedPreferences persists, session cookies
    // (expires == null) are gone from a fresh store, and restore brings them back.
    final jar2 = CookieJarSql('${dir.path}/cookies2.db');
    final count = await restorePersistedCloudflareSessions(jar: jar2);
    expect(count, 1);
    final loaded = jar2.loadForRequest(Uri.parse('https://hanime1.me/search'));
    expect(
        loaded.any((c) => c.name == 'cf_clearance' && c.value == 'token-abc'),
        isTrue);
    expect(jar2.loadForRequestCookieHeader(Uri.parse('https://hanime1.me/')),
        contains('cf_clearance=token-abc'));
    jar2.dispose();

    // Keys used must NOT be in data_backup.dart's recoverablePreferenceKeys.
    final backupSource = File('lib/tools/data_backup.dart').readAsStringSync();
    final cfKey =
        prefs.getKeys().singleWhere((k) => k.startsWith('cf.session.'));
    expect(backupSource.contains("'\$cfKey'"), isFalse);

    // Expired entry gets cleaned up instead of restored.
    final raw = prefs.getString(cfKey)!;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    map['expiresAt'] = DateTime.now()
        .subtract(const Duration(hours: 2))
        .millisecondsSinceEpoch;
    await prefs.setString(cfKey, jsonEncode(map));
    final jar3 = CookieJarSql('${dir.path}/cookies3.db');
    expect(await restorePersistedCloudflareSessions(jar: jar3), 0);
    expect(jar3.loadForRequest(Uri.parse('https://hanime1.me/')), isEmpty);
    jar3.dispose();
  });

  test('startup restore skips native WebView cookie writes unless requested',
      () async {
    final dir = await Directory.systemTemp.createTemp('cf-persist-native-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});

    final cookie = io.Cookie('cf_clearance', 'token-native')
      ..domain = '.hanime1.me'
      ..path = '/';
    await savePersistedCloudflareSession(
        Uri.parse('https://hanime1.me'), [cookie], 'TestUA/1.0');

    var nativeSyncs = 0;

    final jar = CookieJarSql('${dir.path}/cookies.db');
    final count = await restorePersistedCloudflareSessions(
        jar: jar, syncWebView: false, nativeSync: (_, __, ___) async {
      nativeSyncs++;
    });
    expect(count, 1);
    expect(nativeSyncs, 0);
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://hanime1.me/')),
        contains('cf_clearance=token-native'));

    await restorePersistedCloudflareSessions(
        jar: jar, nativeSync: (_, __, ___) async {
      nativeSyncs++;
    });
    expect(nativeSyncs, 1);
    jar.dispose();
  });

  test('one stalled WebView mirror cannot lose the restored HTTP session',
      () async {
    final dir = await Directory.systemTemp.createTemp('cf-persist-partial-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});

    io.Cookie clearance(String host) => io.Cookie('cf_clearance', 'tok-$host')
      ..domain = '.$host'
      ..path = '/'
      ..secure = true
      ..httpOnly = true;

    final slowHost = 'slow.example.com';
    final goodHost = 'good.example.com';
    await savePersistedCloudflareSession(
        Uri.parse('https://$slowHost'), [clearance(slowHost)], 'TestUA/1.0');
    await savePersistedCloudflareSession(
        Uri.parse('https://$goodHost'), [clearance(goodHost)], 'TestUA/1.0');

    final jar = CookieJarSql('${dir.path}/cookies.db');
    addTearDown(jar.dispose);
    final attempted = <String>[];
    final count = await restorePersistedCloudflareSessions(
      jar: jar,
      nativeSync: (origin, cookies, _) async {
        attempted.add(origin.host);
        if (origin.host == slowHost) {
          throw TimeoutException('native cookie store stalled');
        }
      },
    );

    // The failure is contained to that origin: every persisted session still
    // reaches the Dio jar, so HTTP requests keep working without re-passing
    // the browser check.
    expect(attempted, hasLength(2));
    expect(count, 2);
    for (final host in [slowHost, goodHost]) {
      expect(
        jar
            .loadForRequest(Uri.parse('https://$host/'))
            .any((c) => c.name == 'cf_clearance' && c.value == 'tok-$host'),
        isTrue,
        reason: host,
      );
    }
  });
}

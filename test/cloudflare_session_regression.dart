import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:pica_comic/network/cloudflare_session.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:sqlite3/open.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> main() async {
  final prefix = Platform.environment['PREFIX'];
  if (Platform.isAndroid &&
      prefix != null &&
      File('$prefix/lib/libsqlite3.so').existsSync()) {
    open.overrideFor(OperatingSystem.android,
        () => DynamicLibrary.open('$prefix/lib/libsqlite3.so'));
  }
  const challenge = '<script>window._cf_chl_opt = {};</script>';
  check(isCloudflareChallengePage(challenge, 403), '403 challenge was missed');
  check(isCloudflareChallengePage(challenge, 503), '503 challenge was missed');
  check(
      isCloudflareChallengePage(
          '<title>Just a moment...</title>$challenge', 200),
      '200 challenge was missed');
  check(!isCloudflareChallengePage('<title>MissAV</title>$challenge', 200),
      'Successful page was mistaken for a challenge');
  check(
      isCloudflareChallengePage(
          '<title>\u8bf7\u7a0d\u5019\u2026</title>$challenge', 200),
      'Localized challenge was missed');
  check(!isCloudflareChallengePage('<h1>Access denied</h1>', 403),
      'Ordinary 403 was mistaken for a challenge');
  final uri = Uri.parse('https://missav.ai/ja/new-releases');
  final coordinator = CloudflareVerificationCoordinator();
  final completion = Completer<bool>();
  var starts = 0;
  var retries = 0;
  void retry() => retries++;
  final first = coordinator.run(uri, () {
    starts++;
    return completion.future;
  }, onVerified: retry);
  final second = coordinator.run(uri, () async {
    starts++;
    return false;
  }, onVerified: retry);
  check(starts == 1, 'Concurrent prompts were not merged');
  completion.complete(true);
  check(await first && await second && retries == 1,
      'Verified retry was not delivered exactly once');
  check(!await coordinator.run(uri, () async => false),
      'Cancellation should not be successful');
  try {
    await coordinator.run(uri, () => throw StateError('fixture failure'));
    throw Exception('Verification failure was swallowed');
  } on StateError {
    check(await coordinator.run(uri, () async => true),
        'Failed verification did not release its slot');
  }
  final gate = CloudflareCompletionGate();
  check(gate.tryComplete() && !gate.tryComplete(), 'Completion was duplicated');

  final clearance = Cookie('cf_clearance', 'verified')
    ..domain = '.missav.ai'
    ..path = '/'
    ..expires = DateTime.now().add(const Duration(hours: 2))
    ..secure = true
    ..httpOnly = true;
  final cookies = await verifiedCloudflareCookies(
    uri: uri,
    readCookies: () async => [clearance],
    isVerifiedPage: () async => true,
  );
  check(cookies?.single == clearance, 'Verified cookie metadata was lost');
  check(
      await verifiedCloudflareCookies(
              uri: uri,
              readCookies: () async => [clearance],
              previousClearanceValues: {'old-clearance'},
              isVerifiedPage: () async =>
                  throw StateError('Business page must not be awaited')) !=
          null,
      'Renewed clearance did not close verification immediately');
  check(
      await verifiedCloudflareCookies(
              uri: uri,
              readCookies: () async => [clearance],
              previousClearanceValues: {'verified'},
              isVerifiedPage: () async => false) ==
          null,
      'An unchanged old clearance falsely completed verification');
  check(
      await verifiedCloudflareCookies(
            uri: uri,
            readCookies: () async => [clearance],
            isVerifiedPage: () async => false,
          ) ==
          null,
      'A cookie alone completed an active or foreign challenge');
  for (final invalid in [
    Cookie('cf_clearance', 'expired')
      ..expires = DateTime.now().subtract(const Duration(seconds: 1)),
    Cookie('cf_clearance', 'foreign')..domain = '.other.test',
    Cookie('cf_clearance', 'wrong-path')..path = '/account',
    Cookie('cf_clearance', ''),
  ]) {
    check(
        await verifiedCloudflareCookies(
              uri: uri,
              readCookies: () async => [invalid],
              isVerifiedPage: () async =>
                  throw StateError('Invalid cookie was checked'),
            ) ==
            null,
        'Invalid clearance was accepted');
  }
  check(
      await verifiedCloudflareCookies(
            uri: uri,
            readCookies: () async => [clearance],
            isVerifiedPage: () async => false,
          ) ==
          null,
      'Active challenge was accepted');
  final refreshedClearance = Cookie('cf_clearance', 'refreshed')
    ..domain = '.missav.ai'
    ..path = '/'
    ..secure = true;
  check(
      await verifiedCloudflareCookies(
            uri: uri,
            readCookies: () async => [refreshedClearance],
            isVerifiedPage: () async => false,
          ) ==
          null,
      'Fresh clearance bypassed an active challenge');

  final root = await Directory.systemTemp.createTemp('cf-regression-');
  try {
    final path = '${root.path}/cookies.db';
    final jar = CookieJarSql(path);
    try {
      jar.saveCookies([
        Cookie('login', 'kept'),
        Cookie('cf_clearance', 'stale'),
      ], defaultDomain: uri.host);
      final responseGuard = jar.responseCookieGuard(uri);
      for (final invalid in [
        <Cookie>[],
        [Cookie('cf_clearance', 'foreign')..domain = '.other.test'],
      ]) {
        var rejected = false;
        try {
          jar.saveVerifiedCookies(uri, invalid,
              replaceNames: const {'cf_clearance'});
        } on ArgumentError {
          rejected = true;
        }
        check(rejected && responseGuard(),
            'Invalid replacement modified the published session');
        check(
            jar.loadForRequestCookieHeader(uri).contains('cf_clearance=stale'),
            'Invalid replacement discarded the old cookie');
      }
      jar.saveVerifiedCookies(uri, cookies!,
          replaceNames: const {'cf_clearance'});
      check(!responseGuard(), 'Stale response can overwrite verified cookies');
    } finally {
      jar.dispose();
    }
    final reopened = CookieJarSql(path);
    try {
      check(reopened.containsCookie(clearance), 'Metadata did not persist');
      final saved = reopened.loadForRequest(uri);
      check(saved.where((c) => c.name == 'cf_clearance').length == 1,
          'Old clearance partitions survived');
      check(saved.any((c) => c.name == 'login' && c.value == 'kept'),
          'Verification discarded the existing login');
    } finally {
      reopened.dispose();
    }
  } finally {
    await root.delete(recursive: true);
  }
  stdout.writeln(
      'Cloudflare session regression passed: detection, coordination, cancellation, '
      'cookie validation, metadata persistence and stale-response protection.');
}

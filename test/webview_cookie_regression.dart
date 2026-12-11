import 'dart:async';
import 'dart:io';

import 'package:pica_comic/network/webview_cookies.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> main() async {
  final uri = Uri.parse('https://missav.ai/ja/login');
  final now = DateTime.utc(2026, 12, 11);
  final native = decodeAndroidWebviewCookies(
    uri: uri,
    header: 'cf_clearance=verified==; session=account',
    now: now,
    cookieInfo: [
      'cf_clearance=verified==; Domain=.missav.ai; Path=/; Max-Age=3600; Secure; HttpOnly',
      'session=account; Domain=missav.ai; Path=/ja; HttpOnly; Secure',
    ],
  );
  check(native.length == 2, 'HttpOnly cookies or equals signs were lost');
  check(native.first.expires == now.add(const Duration(hours: 1)),
      'Max-Age seconds were interpreted as milliseconds');
  check(
      native.first.domain == '.missav.ai' &&
          native.first.httpOnly &&
          native.first.secure &&
          native.first.path == '/',
      'CF scope was lost');
  check(native.last.domain == 'missav.ai' && native.last.path == '/ja',
      'Host-only domain or cookie path was broadened');

  final fallback = decodeAndroidWebviewCookies(
    uri: uri,
    header: 'session=value=with=equals; broken; empty=',
  );
  check(fallback.first.value == 'value=with=equals' && fallback.length == 2,
      'Malformed pair discarded an otherwise valid native header');
  check(
      fallback.first.domain == 'missav.ai' &&
          fallback.first.path == '/ja/login' &&
          fallback.first.httpOnly,
      'Metadata-free native cookie was broadened or lost');
  final live = decodeAndroidWebviewCookies(
    uri: uri,
    header: 'session=live',
    now: now,
    cookieInfo: [
      'session=live; Path=/; Expires=Wed, 09 Dec 2026 00:00:00 GMT',
    ],
  );
  check(live.single.expires == null,
      'Stale expiry metadata overruled the live native store');
  check(
      decodeAndroidWebviewCookies(uri: uri, header: '', cookieInfo: [
        'session=stale; Path=/',
      ]).isEmpty,
      'Empty native store resurrected a stale metadata cookie');

  final paths = <String>[];
  final cookies = await collectWebviewCookies(
    uri: uri,
    currentUri: Uri.parse('https://missav.ai/ja/favorites'),
    readCookies: (url) async {
      paths.add(url.path);
      return [
        Cookie('session', url.path)
          ..domain = url.host
          ..path = url.path
      ];
    },
  );
  check(paths.join(',') == '/,/ja/login,/ja/favorites' && cookies.length == 3,
      'Collector missed the root, requested path or asynchronous current page');
  paths.clear();
  await collectWebviewCookies(
    uri: uri,
    currentUri: Uri.parse('https://foreign.test/private'),
    readCookies: (url) async {
      check(url.host == uri.host, 'Foreign account cookie store was read');
      paths.add(url.path);
      return [];
    },
  );
  check(paths.length == 2, 'Cross-origin redirect was included');
  final inherited = await collectWebviewCookies(
    uri: uri,
    readCookies: (url) async =>
        decodeAndroidWebviewCookies(uri: url, header: 'cf_clearance=inherited'),
  );
  check(inherited.length == 1 && inherited.single.path == '/',
      'Raw inherited clearance was duplicated at each observed path');
  final errors = <Object>[];
  final recovered = await collectWebviewCookies(
    uri: uri,
    timeout: const Duration(milliseconds: 10),
    onError: errors.add,
    readCookies: (url) => url.path == '/'
        ? Completer<List<Cookie>>().future
        : Future.value([Cookie('session', 'recovered')..domain = url.host]),
  );
  check(
      errors.single is TimeoutException &&
          recovered.single.value == 'recovered',
      'One stalled native read blocked all subsequent paths');
  stdout.writeln('WebView native cookie regression passed: HttpOnly, Max-Age, '
      'scope, raw fallback, live-store authority, paths, redirects and timeout.');
}

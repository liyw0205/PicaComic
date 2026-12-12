import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/native_session.dart';

void main() {
  test('logout deletes native account cookies by exact domain and path',
      () async {
    final session = Cookie('session', 'private')
      ..domain = '.missav.ai'
      ..path = '/cn';
    final cookies = [
      session,
      Cookie('unknown_account_cookie', 'private')
        ..domain = 'missav.ai'
        ..path = '/',
      Cookie('cf_clearance', 'valid')
        ..domain = '.missav.ai'
        ..path = '/',
      Cookie('other', 'untouched')
        ..domain = 'other.test'
        ..path = '/',
    ];
    final reads = <Uri>[];
    final deleted = <(String, String?, String?)>[];
    final retained = await clearMissAvNativeSession(
        storedCookies: [session],
        readCookies: (uri) async {
          reads.add(uri);
          return cookies;
        },
        deleteCookie: (uri, cookie) async {
          expect(uri.host, 'missav.ai');
          deleted.add((cookie.name, cookie.domain, cookie.path));
          cookies.removeWhere((value) =>
              value.name == cookie.name &&
              value.domain == cookie.domain &&
              value.path == cookie.path);
        });
    expect(
        reads.every((uri) => uri.scheme == 'https' && uri.host == 'missav.ai'),
        isTrue);
    expect(reads.map((uri) => uri.path), contains('/cn'));
    expect(deleted, contains(('session', '.missav.ai', '/cn')));
    expect(deleted, contains(('unknown_account_cookie', 'missav.ai', '/')));
    expect(
        deleted.any(
            (cookie) => cookie.$1 == 'other' || cookie.$1 == 'cf_clearance'),
        isFalse);
    expect(retained.map((cookie) => cookie.name), ['cf_clearance']);
  });

  test('explicit reset also clears CF but never touches another source',
      () async {
    final deleted = <String>[];
    final cookies = [
      Cookie('cf_clearance', 'valid')..domain = 'missav.ai',
      Cookie('session', 'other')..domain = 'other.test',
    ];
    final retained = await clearMissAvNativeSession(
        storedCookies: [],
        resetSession: true,
        readCookies: (_) async => cookies,
        deleteCookie: (_, cookie) async {
          deleted.add(cookie.name);
          cookies.removeWhere((value) => value.name == cookie.name);
        });
    expect(deleted, ['cf_clearance']);
    expect(retained, isEmpty);
  });

  test('native read and delete failures do not silently succeed', () async {
    await expectLater(
        clearMissAvNativeSession(
            storedCookies: [],
            readCookies: (_) async => throw StateError('native read'),
            deleteCookie: (_, __) async {}),
        throwsStateError);
    await expectLater(
        clearMissAvNativeSession(
            storedCookies: [],
            readCookies: (_) async =>
                [Cookie('session', 'private')..domain = 'missav.ai'],
            deleteCookie: (_, __) async => throw StateError('native delete')),
        throwsStateError);
  });

  test('a native deletion acknowledgement still requires a clean readback',
      () async {
    await expectLater(
        clearMissAvNativeSession(
            storedCookies: [],
            readCookies: (_) async =>
                [Cookie('session', 'private')..domain = 'missav.ai'],
            deleteCookie: (_, __) async {}),
        throwsStateError);
  });
}

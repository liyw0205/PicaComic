import 'dart:async';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController, ContentWorld, CallAsyncJavaScriptResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/web_session.dart';

import 'support/missav_webview_fixture.dart';
import 'package:pica_comic/network/missav/native_session.dart';

class _AuthenticationController extends MissAvTestWebViewController {
  Object? authenticated;
  Object? userState;
  int probes = 0;

  @override
  Future<dynamic> evaluateJavascript(
          {required String source, ContentWorld? contentWorld}) async =>
      authenticated;

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript(
      {required String functionBody,
      Map<String, dynamic> arguments = const {},
      ContentWorld? contentWorld}) async {
    probes++;
    return CallAsyncJavaScriptResult(value: {'authenticated': userState});
  }
}

void main() {
  test('public browsing does not add an account or favorite API probe',
      () async {
    final platform = _AuthenticationController()..authenticated = false;
    final controller = InAppWebViewController.fromPlatform(platform: platform);
    expect(await readMissAvBrowserAuthentication(controller, probe: false),
        isNull);
    platform.authenticated = true;
    expect(
        await readMissAvBrowserAuthentication(controller, probe: false), true);
    expect(platform.probes, 0);
  });

  test('account probes preserve unknown state and detect explicit expiry',
      () async {
    final platform = _AuthenticationController()..authenticated = false;
    final controller = InAppWebViewController.fromPlatform(platform: platform);
    expect(await readMissAvBrowserAuthentication(controller), isNull);
    platform.userState = false;
    expect(await readMissAvBrowserAuthentication(controller), false);
    platform.userState = true;
    expect(await readMissAvBrowserAuthentication(controller), true);
    expect(platform.probes, 3);
  });

  test('recognizes native and string-valued JavaScript booleans', () {
    expect(isMissAvAuthenticatedResult(true), isTrue);
    expect(isMissAvAuthenticatedResult('true'), isTrue);
    expect(isMissAvAuthenticatedResult('"true"'), isTrue);
    expect(isMissAvAuthenticatedResult(false), isFalse);
    expect(isMissAvAuthenticatedResult('false'), isFalse);
  });

  test('keeps polling until an authenticated page has usable cookies',
      () async {
    var authenticated = false;
    var cookies = <Cookie>[];
    var published = 0;
    var closed = 0;
    final flow = MissAvWebLoginFlow();

    Future<bool> probe() => flow.probe(
          readAuthentication: () async => authenticated,
          readCookies: () async => cookies,
          readUserAgent: () async => 'browser-agent',
          publish: (saved, userAgent) async {
            published++;
            expect(saved.single.name, 'session');
            expect(userAgent, 'browser-agent');
            return true;
          },
          close: () => closed++,
        );

    expect(await probe(), isFalse);
    authenticated = true;
    expect(await probe(), isFalse);
    expect(closed, 0);
    cookies = [Cookie('session', 'valid')..domain = '.missav.ai'];
    expect(await probe(), isTrue);
    expect(flow.completed, isTrue);
    expect(await probe(), isFalse);
    expect(published, 1);
    expect(closed, 1);
  });

  test('rejects expired, empty and foreign session cookies', () {
    expect(
        hasMissAvSessionCookies([
          Cookie('session', 'expired')
            ..domain = '.missav.ai'
            ..expires = DateTime.now().subtract(const Duration(seconds: 1)),
          Cookie('session', '')..domain = '.missav.ai',
          Cookie('session', 'foreign')..domain = '.example.org',
        ]),
        isFalse);
    expect(
        hasMissAvSessionCookies(
            [Cookie('session', 'ok')..domain = 'missav.ai']),
        isTrue);
  });

  test('user_uuid is a candidate only with a verified user document', () async {
    final cookies = [Cookie('user_uuid', 'account-id')..domain = '.missav.ai'];
    expect(hasMissAvSessionCookies(cookies), isTrue);
    var authenticated = false;
    var closes = 0;
    final flow = MissAvWebLoginFlow();
    Future<bool> probe() => flow.probe(
        readAuthentication: () async => authenticated,
        readCookies: () async => cookies,
        readUserAgent: () async => 'WebView UA',
        publish: (_, __) async => true,
        close: () => closes++);
    expect(await probe(), isFalse);
    authenticated = true;
    expect(await probe(), isTrue);
    expect(closes, 1);
  });

  test('serializes concurrent probes and releases a failed publisher',
      () async {
    final flow = MissAvWebLoginFlow();
    final authentication = Completer<Object?>();
    final cookie = Cookie('session', 'valid')..domain = '.missav.ai';
    var published = 0;
    var closed = 0;
    Future<bool> probe() => flow.probe(
          readAuthentication: () => authentication.future,
          readCookies: () async => [cookie],
          readUserAgent: () async => 'browser-agent',
          publish: (_, __) async {
            published++;
            return published > 1;
          },
          close: () => closed++,
        );

    final first = probe();
    expect(await probe(), isFalse);
    authentication.complete('true');
    expect(await first, isFalse);
    expect(flow.completed, isFalse);
    expect(await probe(), isTrue);
    expect(published, 2);
    expect(closed, 1);
  });

  test('manual close invalidates an in-flight cookie read', () async {
    final flow = MissAvWebLoginFlow();
    final started = Completer<void>();
    final cookies = Completer<List<Cookie>>();
    final pending = flow.probe(
      readAuthentication: () async => true,
      readCookies: () {
        started.complete();
        return cookies.future;
      },
      readUserAgent: () async => 'browser-agent',
      publish: (_, __) async => throw StateError('Published a cancelled login'),
      close: () => throw StateError('Closed another page'),
    );
    await started.future;
    flow.cancel();
    cookies.complete([Cookie('session', 'valid')..domain = 'missav.ai']);
    expect(await pending, isFalse);
    expect(flow.completed, isFalse);
  });

  test('new browser generation and lost authentication cannot publish',
      () async {
    final flow = MissAvWebLoginFlow();
    var authenticated = true;
    var reads = 0;
    Future<bool> probe() => flow.probe(
          readAuthentication: () async => authenticated,
          readCookies: () async =>
              [Cookie('session', 'valid')..domain = 'missav.ai'],
          readUserAgent: () async {
            if (reads++ == 0) {
              flow.invalidate();
            } else {
              authenticated = false;
            }
            return 'browser-agent';
          },
          publish: (_, __) async =>
              throw StateError('Published stale browser state'),
          close: () => throw StateError('Closed stale browser route'),
        );
    expect(await probe(), isFalse);
    expect(await probe(), isFalse);
    expect(flow.completed, isFalse);
  });

  test('CF-only cookies and missing UA are not a captured account', () async {
    expect(
        hasMissAvSessionCookies([
          Cookie('cf_clearance', 'valid')..domain = '.missav.ai',
          Cookie('XSRF-TOKEN', 'valid')..domain = '.missav.ai',
        ]),
        isFalse);
    expect(
        await MissAvWebLoginFlow().probe(
          readAuthentication: () async => true,
          readCookies: () async =>
              [Cookie('session', 'valid')..domain = 'missav.ai'],
          readUserAgent: () async => null,
          publish: (_, __) async =>
              throw StateError('Published without browser UA'),
          close: () => throw StateError('Closed without browser UA'),
        ),
        isFalse);
  });

  group('native session cleanup', () {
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
          reads
              .every((uri) => uri.scheme == 'https' && uri.host == 'missav.ai'),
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
  });
}

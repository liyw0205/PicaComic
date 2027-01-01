import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/missav_network.dart';

/// A redirect alone cannot establish whether the account was authenticated.
class _FakeSite {
  _FakeSite({required this.loginStatus, required this.authenticated});

  final int loginStatus;
  bool authenticated;
  final requests = <String>[];
  final loginHeaders = <String, String>{};
  Object? loginBody;
  bool? followsRedirects;

  Dio build(BaseOptions options) {
    final dio = Dio(options);
    dio.interceptors.clear();
    dio.httpClientAdapter = _FakeAdapter(this);
    return dio;
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.site);
  final _FakeSite site;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<List<int>>? requestStream, Future<void>? cancelFuture) async {
    final uri = options.uri;
    site.requests.add('${options.method} ${uri.path}');
    if (RegExp(r'^/[a-z]{2}/api/login$').hasMatch(uri.path)) {
      site.loginHeaders
        ..clear()
        ..addAll(options.headers.map((k, v) => MapEntry(k, '$v')));
      site.loginBody = options.data;
      site.followsRedirects = options.followRedirects;
      if (site.loginStatus == 302) {
        return ResponseBody.fromString('', 302, headers: {
          'set-cookie': [
            'missav_session=new; Path=/; Secure; HttpOnly',
            'remember_web_fixture=remember; Path=/; Secure; HttpOnly; Max-Age=3600',
          ],
          'location': ['https://missav.ai'],
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        });
      }
      if (site.loginStatus == 422 || !site.authenticated) {
        return ResponseBody.fromString(
            jsonEncode({
              'message': '登入失敗',
              'errors': {
                'email': ['登入失敗']
              }
            }),
            422,
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8']
            });
      }
      return ResponseBody.fromString(
          jsonEncode({
            'user': {'name': 'fixture'}
          }),
          200,
          headers: {
            'set-cookie': [
              'missav_session=new; Path=/; Secure; HttpOnly',
              'remember_web_fixture=remember; Path=/; Secure; HttpOnly; Max-Age=3600',
            ],
            Headers.contentTypeHeader: ['application/json; charset=utf-8']
          });
    }
    if (uri.path.contains('/view')) {
      final signedIn = site.authenticated &&
          options.headers['cookie'].toString().contains('missav_session=new');
      return ResponseBody.fromString(
          jsonEncode({
            'result': 'success',
            'user': signedIn ? {'name': 'fixture'} : null,
            'saved': false
          }),
          200,
          headers: {
            if (!signedIn) 'set-cookie': ['XSRF-TOKEN=test%3D; Path=/; Secure'],
            Headers.contentTypeHeader: ['application/json; charset=utf-8']
          });
    }
    return ResponseBody.fromString('', 200);
  }

  @override
  void close({bool force = false}) {}
}

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: missavKey, filePath: 'test');
  Object? saved;
  @override
  Future<void> saveData() async => saved = data['account'];
}

_Source _source() {
  final source = _Source();
  ComicSource.sources = [source];
  return source;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Appdata previousData;
  late List<ComicSource> previousSources;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    SingleInstanceCookieJar.instance = null;
    SingleInstanceCookieJar(':memory:');
  });

  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    SingleInstanceCookieJar.instance?.dispose();
    SingleInstanceCookieJar.instance = null;
  });

  test(
      'a 302 from the login endpoint counts as success once the probe '
      'confirms the session', () async {
    final site = _FakeSite(loginStatus: 302, authenticated: true);
    final source = _source();
    final network =
        MissAvNetwork.forTesting(source: source, dioFactory: site.build);
    var replacements = 0;
    final result = await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (cookies) async {
      replacements++;
    });
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(source.saved, 'password');
    expect(source.isLogin, isTrue);
    expect(replacements, 1);
    expect(site.requests.where((r) => r == 'POST /cn/api/login'), hasLength(1),
        reason: 'login POST must be sent exactly once');
  });

  test('login POST goes to the localized /cn/api/login endpoint', () async {
    final site = _FakeSite(loginStatus: 200, authenticated: true);
    final network =
        MissAvNetwork.forTesting(source: _source(), dioFactory: site.build);
    final result = await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (_) async {});
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(site.requests, contains('POST /cn/api/login'));
  });

  test('Android password login saves and reads back without an extra flush',
      () async {
    AndroidInAppWebViewPlatform.registerWith();
    const bridge = MethodChannel('pica_comic/webview_cookies');
    const plugin =
        MethodChannel('com.pichillilorenzo/flutter_inappwebview_cookiemanager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final store = {'previous': 'old'};
    messenger.setMockMethodCallHandler(
        bridge,
        (call) async => {
              'header':
                  store.entries.map((e) => '${e.key}=${e.value}').join('; '),
            });
    messenger.setMockMethodCallHandler(plugin, (call) async {
      // The pinned Android plugin does not complete this method channel call.
      if (call.method == 'flush') return Completer<bool>().future;
      final name = call.arguments['name'] as String;
      if (call.method == 'deleteCookie') {
        store.remove(name);
      } else if (call.method == 'setCookie') {
        store[name] = call.arguments['value'] as String;
      } else {
        throw UnsupportedError(call.method);
      }
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(bridge, null);
      messenger.setMockMethodCallHandler(plugin, null);
    });
    final site = _FakeSite(loginStatus: 302, authenticated: true);
    final source = _source();
    final network =
        MissAvNetwork.forTesting(source: source, dioFactory: site.build);
    final result =
        await network.loginWithPassword('user@example.com', 'secret');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(source.saved, 'password');
    expect(store.containsKey('previous'), isFalse);
    expect(store['remember_web_fixture'], 'remember');
    expect(store['missav_session'], 'new');
  });

  test('the login POST carries the XSRF token and never follows the redirect',
      () async {
    final site = _FakeSite(loginStatus: 302, authenticated: true);
    final network =
        MissAvNetwork.forTesting(source: _source(), dioFactory: site.build);

    await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (_) async {});

    expect(site.followsRedirects, isFalse);
    expect(site.loginHeaders['X-XSRF-TOKEN'], 'test=');
    expect(site.loginBody, isA<Map>());
    expect((site.loginBody as Map)['email'], 'user@example.com');
    expect((site.loginBody as Map)['remember'], isTrue);
  });

  test('a redirect followed by a guest probe never switches the account',
      () async {
    final site = _FakeSite(loginStatus: 302, authenticated: false);
    final source = _source();
    final network =
        MissAvNetwork.forTesting(source: source, dioFactory: site.build);
    final result = await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (_) async => fail('Unexpected native write'));
    expect(result.error, isTrue);
    expect(source.isLogin, isFalse);
    expect(
        SingleInstanceCookieJar.instance!
            .loadForRequest(Uri.parse(MissAvNetwork.baseUrl)),
        isEmpty);
  });

  test('failed native sync keeps the previous account and permits retry',
      () async {
    final site = _FakeSite(loginStatus: 302, authenticated: true);
    final source = _source()..data['account'] = 'web';
    final jar = SingleInstanceCookieJar.instance!;
    jar.saveCookies(
        [Cookie('missav_session', 'previous')..domain = 'missav.ai']);
    final network =
        MissAvNetwork.forTesting(source: source, dioFactory: site.build);
    var writes = 0;
    List<Cookie>? restored;
    final result = await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (cookies) async {
      if (++writes == 1) throw TimeoutException('write');
      restored = cookies;
    });
    expect(result.error, isTrue);
    expect(source.data['account'], 'web');
    expect(jar.loadForRequest(Uri.parse(MissAvNetwork.baseUrl)).single.value,
        'previous');
    expect(restored!.single.value, 'previous');
    final retry = await network.loginWithPassword('user@example.com', 'secret',
        replaceNativeCookies: (_) async {});
    expect(retry.error, isFalse, reason: retry.errorMessage);
    expect(source.saved, 'password');
  });

  test('a rejected login surfaces the credential error, not a status code',
      () async {
    final site = _FakeSite(loginStatus: 422, authenticated: false);
    final network =
        MissAvNetwork.forTesting(source: _source(), dioFactory: site.build);

    final result = await network.loginWithPassword('user@example.com', 'nope');

    expect(result.error, isTrue);
    expect(result.errorMessage, '邮箱或密码错误');
  });

  test('an empty password is rejected before any request', () async {
    final site = _FakeSite(loginStatus: 200, authenticated: false);
    final network =
        MissAvNetwork.forTesting(source: _source(), dioFactory: site.build);

    final result = await network.loginWithPassword('user@example.com', '');

    expect(result.error, isTrue);
    expect(site.requests, isEmpty);
  });
}

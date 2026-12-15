import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/catalog_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _listFixture = '''
<main><a href="/ja/ssis-001/">
<img src="https://cdn.example/cover.jpg"><h2>Fixture</h2>
</a></main>
''';

const _detailFixture = '''
<meta property="og:title" content="Fixture title">
<meta property="og:image" content="https://cdn.example/cover.jpg">
<div x-data="{ url: '/api/items/item-123/view' }"></div>
''';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  final ResponseBody Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      respond(options);

  @override
  void close({bool force = false}) {}
}

class _WebSessionSource extends ComicSource {
  _WebSessionSource()
      : super.named(name: 'MissAV', key: missavKey, filePath: 'built-in');

  Future<void> Function()? onSave;
  int saves = 0;

  @override
  Future<void> saveData() async {
    saves++;
    await onSave?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ComicSource source;
  late Directory root;
  late SingleInstanceCookieJar jar;
  late List<RequestOptions> requests;

  setUp(() async {
    final previousData = appdata;
    final previousSources = ComicSource.sources;
    final previousJar = SingleInstanceCookieJar.instance;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
    root = await Directory.systemTemp.createTemp('missav-network-');
    SingleInstanceCookieJar.instance = null;
    jar = SingleInstanceCookieJar('${root.path}/cookies.db');
    SingleInstanceCookieJar.instance = jar;
    requests = [];
    SharedPreferences.setMockInitialValues({});
    addTearDown(() async {
      jar.dispose();
      SingleInstanceCookieJar.instance = previousJar;
      ComicSource.sources = previousSources;
      appdata = previousData;
      await root.delete(recursive: true);
    });
  });

  MissAvNetwork network(ResponseBody Function(RequestOptions) respond) =>
      MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _Adapter((request) {
            requests.add(request);
            return respond(request);
          }),
      );

  const cookieInput = 'missav_session=fixture-session; '
      'remember_web_fixture=fixture-remember; 123opaque=fixture-companion';

  test('cookie login preserves opaque fields and commits only verified users',
      () async {
    source = _WebSessionSource()..data['account'] = 'web';
    ComicSource.sources = [source];
    jar.saveCookies([
      Cookie('old_auth', 'old')..domain = '.missav.ai',
      Cookie('cf_clearance', 'clearance')..domain = '.missav.ai',
      Cookie('other_auth', 'other')..domain = 'other.test',
    ]);
    var nativeWrites = 0;
    final client = network((request) {
      expect(request.uri.path, '/api/actresses/1016525/view');
      expect(
          request.headers['Cookie'], contains('123opaque=fixture-companion'));
      expect(request.headers['Cookie'], contains('cf_clearance=clearance'));
      expect(request.headers['Cookie'], isNot(contains('old_auth=old')));
      return ResponseBody.fromString('{"user":{"name":null}}', 200, headers: {
        'set-cookie': ['missav_session=rotated; Path=/; Secure; HttpOnly']
      });
    });
    final result = await client.loginWithCookies(cookieInput,
        replaceNativeCookies: (cookies) async {
      nativeWrites++;
      expect(cookies.firstWhere((c) => c.name == 'missav_session').value,
          'rotated');
    });
    expect(result.error, false);
    expect(nativeWrites, 1);
    expect(source.data['account'], 'cookie');
    expect(source.data['missavAccountRevision'], 1);
    final saved = jar.loadForRequest(Uri.parse(MissAvNetwork.baseUrl));
    expect(saved.map((c) => c.name), contains('123opaque'));
    expect(saved.map((c) => c.name), isNot(contains('old_auth')));
    expect(jar.loadForRequest(Uri.parse('https://other.test')).single.value,
        'other');
    expect(client.available, false);
  });

  test('opaque account cookies require verification and detect later expiry',
      () async {
    source = _WebSessionSource();
    ComicSource.sources = [source];
    var authenticated = true;
    final client = network((request) {
      expect(request.headers['Cookie'], '123opaque=fixture-account');
      return ResponseBody.fromString(
          authenticated ? '{"user":{"name":null}}' : '{"user":null}', 200);
    });
    final result = await client.loginWithCookies('123opaque=fixture-account',
        replaceNativeCookies: (_) async {});
    expect(result.error, false);
    expect(source.data['account'], 'cookie');
    authenticated = false;
    await client.renewedSession().refreshAccount();
    expect(source.isLogin, false);
  });

  test('CF clearance alone is not proof of account login', () async {
    source = _WebSessionSource();
    ComicSource.sources = [source];
    final client =
        network((_) => ResponseBody.fromString('{"user":null}', 200));
    final result = await client.loginWithCookies('cf_clearance=fixture',
        replaceNativeCookies: (_) async => fail('Anonymous native write'));
    expect(result.error, true);
    expect(source.isLogin, false);
  });

  for (final response in [
    ResponseBody.fromString('{"user":null}', 200),
    ResponseBody.fromString('{"success":true}', 200),
    ResponseBody.fromString('<title>Just a moment...</title>', 403),
    ResponseBody.fromString('Bad gateway', 502),
  ]) {
    test(
        'unverified cookie import preserves the previous session ${response.statusCode}',
        () async {
      source = _WebSessionSource()..data['account'] = 'web';
      ComicSource.sources = [source];
      jar.saveCookies([Cookie('missav_session', 'old')..domain = '.missav.ai']);
      final result = await network((_) => response).loginWithCookies(
          cookieInput,
          replaceNativeCookies: (_) async => fail('Unverified native write'));
      expect(result.error, true);
      expect(source.data['account'], 'web');
      expect(jar.loadForRequest(Uri.parse(MissAvNetwork.baseUrl)).single.value,
          'old');
    });
  }

  test('failed native import rolls back and remains retryable', () async {
    source = _WebSessionSource()..data['account'] = 'web';
    ComicSource.sources = [source];
    jar.saveCookies([Cookie('missav_session', 'old')..domain = '.missav.ai']);
    final client =
        network((_) => ResponseBody.fromString('{"user":{"name":null}}', 200));
    var calls = 0;
    final failed = await client.loginWithCookies(cookieInput,
        replaceNativeCookies: (cookies) async {
      if (++calls == 1) throw StateError('native write failed');
      expect(cookies.single.value, 'old');
    });
    expect(failed.error, true);
    expect(calls, 2);
    expect(source.data['account'], 'web');
    expect(jar.loadForRequest(Uri.parse(MissAvNetwork.baseUrl)).single.value,
        'old');
    expect(
        (await client.loginWithCookies(cookieInput,
                replaceNativeCookies: (_) async {}))
            .error,
        false);
  });

  test('a cancelled cookie check cannot publish or replace native cookies',
      () async {
    source = _WebSessionSource()..data['account'] = 'web';
    ComicSource.sources = [source];
    var current = true;
    final client = network((_) {
      current = false;
      return ResponseBody.fromString('{"user":{"name":null}}', 200);
    });
    expect(
        (await client.loginWithCookies(cookieInput,
                isCurrent: () => current,
                replaceNativeCookies: (_) async =>
                    fail('Cancelled native write')))
            .error,
        true);
    expect(source.data['account'], 'web');
    expect(jar.loadForRequest(Uri.parse(MissAvNetwork.baseUrl)), isEmpty);
  });

  test('valid cookie state restores a missing local account marker', () async {
    source = _WebSessionSource();
    ComicSource.sources = [source];
    jar.saveCookies([Cookie('missav_session', 'valid')..domain = '.missav.ai']);
    await network((_) => ResponseBody.fromString('{"user":{"name":null}}', 200))
        .refreshAccount();
    expect(source.isLogin, true);
  });

  for (final status in [200, 401, 403, 419, 502]) {
    test(
        'account check distinguishes confirmed expiry from transient HTTP $status',
        () async {
      source = _WebSessionSource()
        ..data['account'] = 'cookie'
        ..data['missavPrivateLists'] = {'saved': 'cached'};
      ComicSource.sources = [source];
      jar.saveCookies([
        Cookie('missav_session', 'valid')..domain = '.missav.ai',
        Cookie('cf_clearance', 'clearance')..domain = '.missav.ai',
      ]);
      await network((_) => ResponseBody.fromString('{"user":null}', status))
          .refreshAccount();
      final expired = status == 200 || status == 401;
      expect(source.isLogin, !expired);
      expect(source.data.containsKey('missavPrivateLists'), !expired);
      expect(
          jar
              .loadForRequest(Uri.parse(MissAvNetwork.baseUrl))
              .firstWhere((c) => c.name == 'cf_clearance')
              .value,
          'clearance');
    });
  }

  test('anonymous rendered page publishes cookies with its real browser UA',
      () async {
    final browserSource = _WebSessionSource();
    ComicSource.sources = [browserSource];
    final published = await MissAvNetwork.publishWebSession(
        source: browserSource,
        cookies: [Cookie('cf_clearance', 'verified')..domain = 'missav.ai'],
        userAgent: 'Actual WebView UA',
        authenticated: false,
        isCurrent: () => true);
    expect(published, isTrue);
    expect(browserSource.data['account'], isNull);
    expect(browserSource.data['userAgent'], 'Actual WebView UA');
    final client = MissAvNetwork.forTesting(
        source: browserSource,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _Adapter((request) {
            expect(request.headers['User-Agent'], 'Actual WebView UA');
            expect(
                request.headers['Cookie'], contains('cf_clearance=verified'));
            return ResponseBody.fromString(_listFixture, 200);
          }));
    expect((await client.getList('/cn/new', 1)).error, isFalse);
  });

  test(
      'normal authenticated pages recover login without evicting private cache',
      () async {
    final browserSource = _WebSessionSource();
    ComicSource.sources = [browserSource];
    Future<bool> publish() => MissAvNetwork.publishWebSession(
        source: browserSource,
        cookies: [Cookie('session', 'logged-in')..domain = 'missav.ai'],
        userAgent: 'Actual WebView UA',
        authenticated: true,
        preserveAccount: true,
        isCurrent: () => true);
    expect(await publish(), isTrue);
    expect(browserSource.isLogin, isTrue);
    final revision = browserSource.data['missavAccountRevision'];
    final privateCache = {'saved': 'private snapshot'};
    browserSource.data['missavPrivateLists'] = privateCache;
    expect(await publish(), isTrue);
    expect(browserSource.data['missavAccountRevision'], revision);
    expect(browserSource.data['missavPrivateLists'], same(privateCache));
  });

  test('logout invalidates browsers and responses, keeps CF and other sources',
      () async {
    final current = _WebSessionSource()
      ..data['account'] = 'web'
      ..data['missavPrivateLists'] = {'old': 'private'};
    ComicSource.sources = [current];
    final sessions = MissAvBrowserSessions();
    var invalidated = false;
    sessions.attach(MissAvBrowserConnection(
        owner: Object(),
        source: current,
        isCurrent: () => true,
        fetch: (_) => throw StateError('stale browser used'),
        invalidate: () async => invalidated = true));
    final client = MissAvNetwork.forTesting(
        source: current,
        browserSessions: sessions,
        dioFactory: (_) => throw StateError('no request during logout'));
    jar.saveCookies([
      Cookie('session', 'private')
        ..domain = 'missav.ai'
        ..path = '/',
      Cookie('cf_clearance', 'verified')
        ..domain = '.missav.ai'
        ..path = '/',
      Cookie('session', 'other')
        ..domain = 'other.test'
        ..path = '/',
    ]);
    final guard = jar.responseCookieGuard(Uri.parse(MissAvNetwork.baseUrl));
    final native = Completer<List<Cookie>>();
    final pending = client.logout(clearNativeCookies: (stored, reset) {
      expect(reset, isFalse);
      expect(invalidated, isTrue);
      expect(stored.map((cookie) => cookie.name), contains('session'));
      return native.future;
    });
    expect(identical(client.logout(), pending), isTrue);
    expect(client.available, isFalse);
    expect(guard(), isFalse);
    expect(sessions.forSource(current), isNull);
    native.complete([
      Cookie('cf_clearance', 'verified')
        ..domain = '.missav.ai'
        ..path = '/'
    ]);
    await pending;
    expect(current.isLogin, isFalse);
    expect(current.data.containsKey('missavPrivateLists'), isFalse);
    expect(client.available, isFalse);
    expect(client.renewedSession().available, isTrue);
    expect(guard(), isFalse);
    expect(jar.loadForRequestCookieHeader(Uri.parse(MissAvNetwork.baseUrl)),
        'cf_clearance=verified');
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://other.test/')),
        'session=other');
    expect(current.saves, 1);
  });

  test('native cleanup failure still clears the account and request jar',
      () async {
    final current = _WebSessionSource()..data['account'] = 'web';
    ComicSource.sources = [current];
    jar.saveCookies([
      Cookie('missav_session', 'private')..domain = '.missav.ai',
      Cookie('cf_clearance', 'verified')..domain = '.missav.ai',
    ]);
    final client = MissAvNetwork.forTesting(
        source: current, dioFactory: (_) => throw StateError('not requested'));
    await client.logout(clearNativeCookies: (stored, _) async {
      expect(stored.map((cookie) => cookie.name), contains('missav_session'));
      expect(jar.loadForRequestCookieHeader(Uri.parse(MissAvNetwork.baseUrl)),
          contains('missav_session=private'));
      throw StateError('native failed');
    });
    expect(current.isLogin, isFalse);
    expect(current.data.containsKey('missavAccountRevision'), isTrue);
    expect(client.sessionResetting, isFalse);
    expect(jar.loadForRequestCookieHeader(Uri.parse(MissAvNetwork.baseUrl)),
        isNot(contains('missav_session=private')));
    expect(jar.loadForRequestCookieHeader(Uri.parse(MissAvNetwork.baseUrl)),
        contains('cf_clearance=verified'));
  });

  test('a late login publisher cannot resurrect an account after logout',
      () async {
    final current = _WebSessionSource()..data['account'] = 'web';
    ComicSource.sources = [current];
    final saveStarted = Completer<void>();
    final oldSave = Completer<void>();
    current.onSave = () async {
      if (current.saves == 1) {
        saveStarted.complete();
        await oldSave.future;
      }
    };
    final publisher = MissAvNetwork.publishWebSession(
        source: current,
        cookies: [Cookie('user_uuid', 'old-account')..domain = 'missav.ai'],
        userAgent: 'WebView UA',
        isCurrent: () => true);
    await saveStarted.future;
    final client = MissAvNetwork.forTesting(
        source: current,
        dioFactory: (_) => throw StateError('no request expected'));
    await client.logout(clearNativeCookies: (_, __) async => []);
    oldSave.complete();
    expect(await publisher, isFalse);
    expect(current.isLogin, isFalse);
    expect(jar.loadForRequestCookieHeader(Uri.parse(MissAvNetwork.baseUrl)),
        isEmpty);
  });

  test('list challenge exposes verification and retry reuses cookies and UA',
      () async {
    final client = network((request) => requests.length == 1
        ? ResponseBody.fromString(
            '<script>window._cf_chl_opt = {};</script>', 403)
        : ResponseBody.fromString(_listFixture, 200));
    final blocked = await client.getList('/dm26/en/new', 1);
    final challenge = CloudflareException.fromString(blocked.errorMessage!);
    expect(challenge?.url, 'https://missav.ai/dm26/cn/new?page=1');

    final uri = Uri.parse(MissAvNetwork.baseUrl);
    jar.saveVerifiedCookies(uri, [
      Cookie('cf_clearance', 'verified-clearance')
        ..domain = '.missav.ai'
        ..path = '/',
    ], replaceNames: const {
      'cf_clearance'
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
        'cloudflare.userAgent.https://missav.ai', 'verified-agent');

    final recovered = await client.getList('/dm26/en/new', 1);
    expect(recovered.error, isFalse);
    expect(recovered.data.single.id, 'ssis-001');
    expect(requests.last.headers['cookie'],
        contains('cf_clearance=verified-clearance'));
    expect(requests.last.headers['User-Agent'], 'verified-agent');
    expect(requests, hasLength(2));
  });

  test('ordinary access denial does not request Cloudflare verification',
      () async {
    final result = await network(
            (_) => ResponseBody.fromString('<h1>Access denied</h1>', 403))
        .getLatest(1);
    expect(result.error, isTrue);
    expect(CloudflareException.fromString(result.errorMessage!), isNull);
  });

  test('browser and HTTP requests reuse the same verified UA', () async {
    source.data['userAgent'] = 'old-login-agent';
    final uri = Uri.parse(MissAvNetwork.baseUrl);
    jar.saveVerifiedCookies(uri, [
      Cookie('cf_clearance', 'valid')
        ..domain = '.missav.ai'
        ..path = '/'
    ], replaceNames: const {
      'cf_clearance'
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
        'cloudflare.userAgent.https://missav.ai', 'verified-agent');
    final client = network((_) => ResponseBody.fromString(_listFixture, 200));
    expect(await client.browserUserAgent(), 'verified-agent');
    await client.getFavorites(1);
    expect(requests.single.headers['User-Agent'], 'verified-agent');
    expect(requests.single.uri.path, '/cn/saved');
    jar.deleteUri(uri);
    expect(await client.browserUserAgent(), 'old-login-agent');
  });

  test('selected language applies to pages but not shared item APIs', () async {
    source.data['siteLanguage'] = 'en';
    final client = network((_) => ResponseBody.fromString(_listFixture, 200));
    await client.getFavorites(1);
    await client.search('test', 1);
    expect(requests.map((r) => r.uri.path), ['/en/saved', '/en/legacy']);
    await client.getFavoriteState('item-123');
    expect(requests.last.uri.path, '/api/items/item-123/view');
  });

  test(
      'language selection persists on the source and is restored by new clients',
      () async {
    final saved = _WebSessionSource();
    ComicSource.sources = [saved];
    final client = MissAvNetwork(source: saved);
    expect(client.language, 'cn');
    await client.setLanguage('en');
    expect(saved.data['siteLanguage'], 'en');
    expect(saved.saves, 1);
    expect(MissAvNetwork(source: saved).sitePath('/cn/playlists'),
        '/en/playlists');
    await client.setLanguage('invalid');
    expect(saved.saves, 1);
  });

  test('detail bilingual names retain the primary URL and metadata', () async {
    final client = network((request) => ResponseBody.fromString('''
        <meta property="og:title" content="Primary title">
        <div x-data="{ url: '/api/items/item-123/view' }"></div>
        <a href="/${request.uri.path.startsWith('/cn') ? 'cn' : 'en'}/actresses/person">
          ${request.uri.path.startsWith('/cn') ? '演员中文名' : 'Actor English Name'}</a>''',
        200));
    final result = await client.getDetail('ssis-001', alternateNames: true);
    expect(result.data.url, 'https://missav.ai/cn/ssis-001');
    expect(
        result.data.links.single.bilingualName, '演员中文名 / Actor English Name');
    expect(requests.map((r) => r.uri.path), ['/cn/ssis-001', '/en/ssis-001']);
  });

  test('catalog uses cached translations without a second language request',
      () async {
    final saved = _WebSessionSource();
    source = saved;
    ComicSource.sources = [saved];
    await MissAvCatalogCache(saved).write(
        'genres',
        'en',
        1,
        const MissAvCatalog([
          MissAvLink('Drama', 'https://missav.ai/en/genres/drama',
              kind: 'genres', chineseName: '剧情', englishName: 'Drama'),
          MissAvLink('Virtual reality', 'https://missav.ai/en/genres/VR',
              kind: 'genres',
              chineseName: '虚拟现实',
              englishName: 'Virtual reality'),
        ]));
    final client = network((request) => ResponseBody.fromString(
        request.uri.path.startsWith('/cn')
            ? '''<main>
          <a href="/dm26/cn/genres/VR">虚拟现实</a>
          <a href="/cn/genres/drama">剧情</a></main>'''
            : '''<main><a href="/en/genres/drama">Drama</a>
          <a href="/en/genres/VR">Virtual reality</a>
          <a href="/en/genres/unmatched">Unmatched</a></main>''',
        200));
    final result = await client.getCatalog('genres');
    expect(result.data.links.map((l) => l.bilingualName),
        ['虚拟现实 / Virtual reality', '剧情 / Drama']);
    expect(result.data.links.first.url, 'https://missav.ai/dm26/cn/genres/VR');
    expect(requests.map((r) => r.uri.path), ['/cn/genres']);
  });

  test('catalog refresh requests only the selected language', () async {
    final saved = _WebSessionSource();
    source = saved;
    ComicSource.sources = [saved];
    final client = network((request) => request.uri.path.startsWith('/cn')
        ? ResponseBody.fromString(
            '<main><a href="/cn/makers/Studio">制作商</a></main>', 200)
        : ResponseBody.fromString('unexpected request', 500));
    final result = await client.getCatalog('makers');
    expect(result.error, false);
    expect(result.data.links.single.bilingualName, '制作商');
    expect(requests, hasLength(1));
  });

  test(
      'an incomplete catalog response does not overwrite the last good snapshot',
      () async {
    final saved = _WebSessionSource();
    source = saved;
    ComicSource.sources = [saved];
    const original = MissAvCatalog([
      MissAvLink('Studio', 'https://missav.ai/cn/makers/Studio', kind: 'makers')
    ]);
    await MissAvCatalogCache(saved).write('makers', 'cn', 1, original);
    final previous = saved.data[MissAvCatalogCache.storageKey];
    final result = await network(
            (_) => ResponseBody.fromString('<main>Loading...</main>', 200))
        .getCatalog('makers');
    expect(result.error, isTrue);
    expect(saved.data[MissAvCatalogCache.storageKey], same(previous));
    expect(
        MissAvCatalogCache(saved)
            .read('makers', 'cn')!
            .catalog
            .links
            .single
            .name,
        'Studio');
  });

  test('CSRF challenge is preserved without posting a favorite mutation',
      () async {
    final result =
        await network((_) => ResponseBody.fromString('blocked', 403, headers: {
              'cf-mitigated': ['challenge']
            })).mutateFavorite('ssis-001', true);
    expect(CloudflareException.fromString(result.errorMessage!)?.url,
        'https://missav.ai/cn/ssis-001');
    expect(requests.single.method, 'GET');
  });

  test(
      'favorite write uses real item ID, CSRF headers and independent readback',
      () async {
    var saved = false;
    final client = network((request) {
      if (request.path.endsWith('/ssis-001'))
        return ResponseBody.fromString(_detailFixture, 200);
      if (request.path.endsWith('/view'))
        return ResponseBody.fromString(
            jsonEncode({
              'result': 'ok',
              'user': {'name': null},
              'saved': saved
            }),
            200);
      if (request.path.endsWith('/save')) {
        saved = true;
        return ResponseBody.fromString('', 201);
      }
      throw StateError('Unexpected fixture path');
    });
    jar.saveCookies([
      Cookie('XSRF-TOKEN', 'token%2Bvalue')
        ..domain = '.missav.ai'
        ..path = '/'
    ]);

    final result = await client.mutateFavorite('/dm26/en/ssis-001', true);

    expect(result.error, isFalse);
    expect(result.data, isTrue);
    final write = requests.singleWhere((request) => request.method == 'POST');
    expect(Uri.parse(write.path).path, '/api/items/item-123/save');
    expect(write.headers['X-XSRF-TOKEN'], 'token+value');
    expect(requests.where((request) => request.path.endsWith('/view')),
        hasLength(2));
  });

  test('favorite write is not repeated when readback disagrees', () async {
    final client = network((request) {
      if (request.path.endsWith('/ssis-001'))
        return ResponseBody.fromString(_detailFixture, 200);
      if (request.path.endsWith('/view'))
        return ResponseBody.fromString(
            jsonEncode({
              'result': 'ok',
              'user': {'name': null},
              'saved': false
            }),
            200);
      if (request.path.endsWith('/save'))
        return ResponseBody.fromString('', 201);
      throw StateError('Unexpected fixture path');
    });

    final result = await client.mutateFavorite('ssis-001', true);

    expect(result.error, isTrue);
    expect(requests.where((request) => request.method == 'POST'), hasLength(1));
    expect(requests.where((request) => request.path.endsWith('/view')),
        hasLength(2));
  });

  test('favorite removal requires the observed 204 response and readback',
      () async {
    var saved = true;
    final client = network((request) {
      if (request.path.endsWith('/ssis-001')) {
        return ResponseBody.fromString(_detailFixture, 200);
      }
      if (request.path.endsWith('/view')) {
        return ResponseBody.fromString(
            jsonEncode({
              'result': 'ok',
              'user': {'name': null},
              'saved': saved
            }),
            200);
      }
      if (request.path.endsWith('/save')) {
        saved = false;
        return ResponseBody.fromString('', 204);
      }
      throw StateError('Unexpected fixture path');
    });

    final result = await client.mutateFavorite('ssis-001', false);

    expect(result.error, isFalse);
    expect(
        Uri.parse(requests
                .singleWhere((request) => request.method == 'DELETE')
                .path)
            .path,
        '/api/items/item-123/save');
    expect(requests.where((request) => request.path.endsWith('/view')),
        hasLength(2));
  });

  test('null user name does not mean logged out, but null user does', () async {
    Object? user = <String, Object?>{'name': null};
    final client = network((request) => ResponseBody.fromString(
        jsonEncode({'result': 'ok', 'user': user, 'saved': false}), 200));

    expect(
        (await client.getFavoriteState('item-123')).data.authenticated, isTrue);
    user = null;
    expect((await client.getFavoriteState('item-123')).data.authenticated,
        isFalse);
  });

  test('login browser UA is used before a separate challenge is saved',
      () async {
    source.data['userAgent'] = 'login-browser-agent';
    jar.saveCookies([Cookie('cf_clearance', 'login-clearance')],
        defaultDomain: 'missav.ai');
    final result = await network((request) => request.uri.path == '/cn'
        ? ResponseBody.fromString('<a href="/dm26/en/new">New</a>', 200)
        : ResponseBody.fromString(_listFixture, 200)).getLatest(1);
    expect(result.error, isFalse);
    expect(requests.last.headers['User-Agent'], 'login-browser-agent');
  });

  test('disabled sources do not start requests or verification', () async {
    final client = network((_) => throw StateError('request started'));
    appdata.appSettings.setComicSourceEnabled(missavKey, false);
    final result = await client.getLatest(1);
    expect(result.error, isTrue);
    expect(requests, isEmpty);
  });

  test('browser capture preserves host-only scope and unread existing cookies',
      () async {
    final uri = Uri.parse(MissAvNetwork.baseUrl);
    jar.saveCookies([
      Cookie('cf_clearance', 'kept')
        ..domain = '.missav.ai'
        ..path = '/',
      Cookie('session', 'old')
        ..domain = '.missav.ai'
        ..path = '/',
      Cookie('other', 'unrelated')
        ..domain = '.other.test'
        ..path = '/',
    ]);
    final cookie = Cookie('session', 'new')
      ..domain = 'missav.ai'
      ..path = '/'
      ..secure = true
      ..httpOnly = true;
    expect(MissAvNetwork.captureCookieList([cookie]), isTrue);
    expect(jar.containsCookie(cookie), isTrue);
    expect(jar.loadForRequest(uri).where((cookie) => cookie.name == 'session'),
        hasLength(1));
    expect(jar.loadForRequestCookieHeader(uri), contains('cf_clearance=kept'));
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://other.test/')),
        contains('other=unrelated'));
    expect(
        jar
            .loadForRequest(Uri.parse('https://sub.missav.ai/'))
            .where((cookie) => cookie.name == 'session'),
        isEmpty);
    expect(
        MissAvNetwork.captureCookieList([
          Cookie('session', 'foreign')..domain = '.sub.missav.ai',
        ]),
        isFalse);
    expect(jar.loadForRequestCookieHeader(uri), contains('session=new'));
  });

  for (final outcome in [
    'success',
    'save failure',
    'cancelled',
    'invalid scope'
  ]) {
    test('browser account publication is atomic on $outcome', () async {
      final webSource = _WebSessionSource();
      source = webSource;
      ComicSource.sources = [source];
      source.data['account'] = 'previous';
      source.data['userAgent'] = 'previous-agent';
      final uri = Uri.parse(MissAvNetwork.baseUrl);
      jar.saveCookies([
        Cookie('session', 'old')
          ..domain = 'missav.ai'
          ..path = '/'
      ]);
      var current = true;
      webSource.onSave = () async {
        if (webSource.saves == 1) {
          expect(jar.loadForRequestCookieHeader(uri), contains('session=old'));
          if (outcome == 'save failure') {
            throw const FileSystemException('fixture');
          }
          if (outcome == 'cancelled') current = false;
        }
      };
      final pending = MissAvNetwork.publishWebSession(
        source: source,
        cookies: [
          Cookie('session', 'new')
            ..domain =
                outcome == 'invalid scope' ? '.sub.missav.ai' : 'missav.ai'
            ..path = '/'
        ],
        userAgent: 'browser-agent',
        isCurrent: () => current,
      );
      if (outcome == 'save failure') {
        await expectLater(pending, throwsA(isA<FileSystemException>()));
      } else {
        expect(await pending, outcome == 'success');
      }
      final successful = outcome == 'success';
      expect(source.data['account'], successful ? 'web' : 'previous');
      expect(source.data['userAgent'],
          successful ? 'browser-agent' : 'previous-agent');
      expect(webSource.saves, successful ? 1 : 2);
      expect(jar.loadForRequestCookieHeader(uri),
          contains(successful ? 'session=new' : 'session=old'));
      expect(jar.responseCookieGuard(uri)(), isTrue);
    });
  }
}

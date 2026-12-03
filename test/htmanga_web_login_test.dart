import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as mobile;
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/htmanga_network/account_session.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/htmanga_network/web_login.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

const _accountHtml = '<form><select name="favc_id">'
    '<option value="0">Default</option></select></form>';
final _site = Uri.parse('https://www.wnacg.com/');

Cookie _cookie(String value,
        {String domain = '.wnacg.com', String path = '/'}) =>
    Cookie('auth', value)
      ..domain = domain
      ..path = path
      ..secure = true
      ..httpOnly = true;

ResponseBody _response(
        {String html = _accountHtml, int status = 200, String? cookie}) =>
    ResponseBody.fromString(html, status, headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      if (cookie != null) 'set-cookie': [cookie],
    });

class _Adapter implements HttpClientAdapter {
  _Adapter({this.respond});

  final FutureOr<ResponseBody> Function(RequestOptions)? respond;
  final requests = <RequestOptions>[];
  final bodies = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (requestStream != null) {
      final body = await requestStream.fold<BytesBuilder>(
          BytesBuilder(copy: false), (bytes, chunk) => bytes..add(chunk));
      bodies.add(utf8.decode(body.takeBytes()));
    }
    return respond == null ? _response() : await respond!(options);
  }

  @override
  void close({bool force = false}) {}
}

class _CachedNetwork extends CachedNetwork {
  _CachedNetwork(this.adapter);
  final HttpClientAdapter adapter;

  @override
  Future<CachedNetworkRes<String>> get(String url, BaseOptions options,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      CookieJarSql? cookieJar,
      bool log = true,
      bool http2 = false,
      CancelToken? cancelToken}) async {
    final dio = Dio(options)..httpClientAdapter = adapter;
    if (cookieJar != null) dio.interceptors.add(CookieManagerSql(cookieJar));
    try {
      final response = await dio.get<String>(url, cancelToken: cancelToken);
      return CachedNetworkRes(response.data!, response.statusCode,
          response.realUri.toString(), response.headers.map);
    } finally {
      dio.close(force: true);
    }
  }
}

class _Source extends ComicSource {
  _Source()
      : super.named(name: 'HT fixture', key: 'htmanga', filePath: 'built-in');
  Future<void> Function()? afterSave;

  @override
  Future<void> saveData() async {
    await super.saveData();
    await afterSave?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late Directory cookiesDirectory;
  late SingleInstanceCookieJar jar;
  late SingleInstanceCookieJar? previousJar;
  late List<ComicSource> previousSources;
  late _Source source;
  late HtAccountSession session;
  var sourceCurrent = true;

  HtmangaNetwork network(_Adapter adapter) => HtmangaNetwork.forTesting(
        dioFactory: (options) => Dio(options)..httpClientAdapter = adapter,
        cachedNetworkFactory: () => _CachedNetwork(adapter),
      );
  HtWebLoginFlow flow(_Adapter adapter) =>
      HtWebLoginFlow(session: session, network: network(adapter));
  File getSourceFile() => File('${App.dataPath}/comic_source/htmanga.data');
  Future<Map<String, dynamic>> saved() async => Map<String, dynamic>.from(
      jsonDecode(await getSourceFile().readAsString()));

  void expectOld() {
    expect(source.data['account'], ['old', 'password']);
    expect(source.data['name'], 'old');
    expect(jar.loadForRequestCookieHeader(_site), 'auth=old');
    expect(
        jar.loadForRequestCookieHeader(Uri.parse('https://eh.fixture.test/')),
        'other=keep');
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://cdn.wnacg.com/')),
        contains('media=keep'));
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-ht-web-');
    App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    previousSources = ComicSource.sources;
    previousJar = SingleInstanceCookieJar.instance;
    SingleInstanceCookieJar.instance = null;
    cookiesDirectory = await root.createTemp('cookies-');
    jar = SingleInstanceCookieJar('${cookiesDirectory.path}/cookies.sqlite');
    jar.saveCookies([
      _cookie('old'),
      Cookie('other', 'keep')..domain = '.eh.fixture.test',
      Cookie('media', 'keep')..domain = 'cdn.wnacg.com',
    ]);
    source = _Source()
      ..data = {
        'account': ['old', 'password'],
        'name': 'old',
        'customSetting': 'keep',
      };
    ComicSource.sources = [source];
    await source.saveData();
    sourceCurrent = true;
    session = HtAccountSession(
      source: source,
      cookieJar: jar,
      site: _site,
      isCurrent: () => sourceCurrent,
    );
  });
  tearDown(() async {
    source.afterSave = null;
    jar.dispose();
    SingleInstanceCookieJar.instance = previousJar;
    ComicSource.sources = previousSources;
    await cookiesDirectory.delete(recursive: true);
  });

  for (final entry in <String, bool>{
    _accountHtml: true,
    '<select id="favc_id"><option value="1">Folder</option></select>': true,
    '': false,
    '<html>Service unavailable</html>': false,
    '<title>Just a moment</title>': false,
    '<select name="language"><option>Chinese</option></select>': false,
    '<select name="favc_id"></select>': false,
    '<p>需要登錄</p>$_accountHtml': false,
    '<p>需要登录</p>$_accountHtml': false,
    '<input name="login_name">$_accountHtml': false,
    '<input name="login_pass">$_accountHtml': false,
  }.entries) {
    test('account verification requires a positive selector: ${entry.key}', () {
      expect(HtmangaNetwork.isWebAccountPage(entry.key), entry.value);
    });
  }

  test(
      'valid cookies verify in isolation then replace only exact source domains',
      () async {
    jar.saveCookies(
        [_cookie('stale', domain: 'www.wnacg.com', path: '/users')]);
    final adapter = _Adapter(respond: (request) {
      expect(request.uri.path, '/users-addfav-id-210814.html');
      expect(request.headers['cookie'], 'auth=candidate');
      expectOld();
      return _response(
          cookie: 'auth=refreshed; Domain=.wnacg.com; '
              'Path=/; Secure; HttpOnly; Max-Age=3600');
    });
    final login = flow(adapter);
    final result = await login.probe([_cookie('candidate')]);

    expect(result.data, isTrue);
    expect(login.done, isTrue);
    expect(source.data['account'], 'web');
    expect(source.data['customSetting'], 'keep');
    expect((await saved())['account'], 'web');
    expect(jar.loadForRequestCookieHeader(_site), 'auth=refreshed');
    final cookie = jar.loadForRequest(_site).single;
    expect(cookie.secure, isTrue);
    expect(cookie.httpOnly, isTrue);
    expect(cookie.expires!.isAfter(DateTime.now()), isTrue);
    expect(jar.loadCookiesForDomains(['www.wnacg.com']), isEmpty);
    expect(
        jar.loadForRequestCookieHeader(Uri.parse('https://eh.fixture.test/')),
        'other=keep');
    expect(await login.probe([_cookie('different')]), isNotNull);
    expect(adapter.requests, hasLength(1));
  });

  test('unauthenticated response cookies never change an existing login',
      () async {
    var authenticated = false;
    final adapter = _Adapter(
        respond: (_) => _response(
            html: authenticated ? _accountHtml : '<p>需要登录</p>',
            cookie: 'auth=visitor; Domain=.wnacg.com; Path=/'));
    final login = flow(adapter);
    expect((await login.probe([_cookie('candidate')])).data, isFalse);
    expectOld();
    expect((await saved())['account'], ['old', 'password']);
    await login.probe([_cookie('candidate')]);
    expect(adapter.requests, hasLength(1));
    authenticated = true;
    expect(
        (await login.probe([_cookie('candidate')], force: true)).data, isTrue);
  });

  test('empty, expired and unrelated cookies do not start a verification',
      () async {
    final adapter = _Adapter();
    final login = flow(adapter);
    await login.probe(const []);
    await login.probe([_cookie('other', domain: '.com')]);
    await login.probe([
      _cookie('expired')
        ..expires = DateTime.now().subtract(const Duration(seconds: 1)),
    ]);
    expect(adapter.requests, isEmpty);
    expectOld();
    login.cancel();
    await login.probe([_cookie('valid')]);
    expect(adapter.requests, isEmpty);
  });

  test('transient verification failure can retry unchanged cookies', () async {
    var failed = true;
    final adapter =
        _Adapter(respond: (_) => _response(status: failed ? 500 : 200));
    final login = flow(adapter);
    expect((await login.probe([_cookie('candidate')])).error, isTrue);
    expectOld();
    failed = false;
    expect((await login.probe([_cookie('candidate')])).data, isFalse);
    expect(adapter.requests, hasLength(1));
    expect(
        (await login.probe([_cookie('candidate')], force: true)).data, isTrue);
    expect(adapter.requests, hasLength(2));
  });

  for (final hostOnly in [false, true]) {
    test(
        'www 403 fallback preserves ${hostOnly ? 'host-only' : 'domain'} scope',
        () async {
      final adapter = _Adapter(respond: (request) {
        if (request.uri.host == 'www.wnacg.com') return _response(status: 403);
        return _response(
            html: request.headers['cookie'] == 'auth=candidate'
                ? _accountHtml
                : '<p>需要登录</p>');
      });
      final result = await flow(adapter).probe([
        _cookie('candidate', domain: hostOnly ? 'www.wnacg.com' : '.wnacg.com'),
      ]);
      expect(result.data, !hostOnly);
      expect(adapter.requests.map((request) => request.uri.host),
          ['www.wnacg.com', 'wnacg.com']);
      if (hostOnly) expectOld();
    });
  }

  test('account redirects are rejected instead of following external locations',
      () async {
    final adapter = _Adapter(
        respond: (_) => ResponseBody.fromString(_accountHtml, 302, headers: {
              'location': ['https://other.fixture.test/']
            }));
    expect((await flow(adapter).probe([_cookie('candidate')])).data, isFalse);
    expect(adapter.requests, hasLength(1));
    expectOld();
  });

  test('closing ignores a late verification and Set-Cookie response', () async {
    final gate = Completer<ResponseBody>();
    final started = Completer<void>();
    final adapter = _Adapter(respond: (_) {
      started.complete();
      return gate.future;
    });
    final login = flow(adapter);
    final pending = login.probe([_cookie('candidate')]);
    await started.future;
    expect((await login.probe([_cookie('duplicate')])).data, isFalse);
    login.cancel();
    expectOld();
    gate.complete(_response(cookie: 'auth=late; Domain=.wnacg.com; Path=/'));
    expect((await pending).data, isFalse);
    await login.settled;
    expect(adapter.requests, hasLength(1));
    expect(login.done, isFalse);
    expectOld();
  });

  test('a newer login wins over an older delayed browser session', () async {
    final gate = Completer<ResponseBody>();
    final started = Completer<void>();
    final old = flow(_Adapter(respond: (_) {
      started.complete();
      return gate.future;
    }));
    final pending = old.probe([_cookie('first')]);
    await started.future;
    final current = flow(_Adapter());
    expect((await current.probe([_cookie('second')])).data, isTrue);
    gate.complete(_response(cookie: 'auth=first; Domain=.wnacg.com; Path=/'));
    expect((await pending).data, isFalse);
    expect(jar.loadForRequestCookieHeader(_site), 'auth=second');
    expect((await saved())['account'], 'web');
  });

  test('removing the source invalidates a pending browser session', () async {
    final gate = Completer<ResponseBody>();
    final started = Completer<void>();
    final pending = flow(_Adapter(respond: (_) {
      started.complete();
      return gate.future;
    })).probe([_cookie('candidate')]);
    await started.future;
    sourceCurrent = false;
    gate.complete(_response());
    expect((await pending).data, isFalse);
    expectOld();
  });

  for (final operation in ['INSERT', 'DELETE']) {
    test('real SQLite $operation failure restores cookies and saved account',
        () async {
      final database = sqlite3.open(jar.path);
      database
          .execute('CREATE TRIGGER fail_cookie BEFORE $operation ON cookies '
              "BEGIN SELECT RAISE(ABORT, 'fixture failure'); END;");
      try {
        final login = flow(_Adapter());
        final result = await login.probe([_cookie('candidate')]);
        expect(result.errorMessage, '保存失败');
        expect(login.done, isFalse);
        expectOld();
        expect((await saved())['account'], ['old', 'password']);
        database.execute('DROP TRIGGER fail_cookie;');
        expect((await login.probe([_cookie('candidate')])).data, isTrue);
      } finally {
        database.dispose();
      }
    });
  }

  test('real source file rename failure preserves the old account artifact',
      () async {
    final file = getSourceFile();
    final protected = await file.rename('${file.path}.protected');
    await Directory(file.path).create();
    try {
      final result = await flow(_Adapter()).probe([_cookie('candidate')]);
      expect(result.errorMessage, '保存失败');
      expectOld();
      expect(jsonDecode(await protected.readAsString())['account'],
          ['old', 'password']);
    } finally {
      await Directory(file.path).delete();
      await protected.rename(file.path);
    }
  });

  for (final logout in [false, true]) {
    test(
        '${logout ? 'logout' : 'close'} during save cannot restore a stale draft',
        () async {
      final savedDraft = Completer<void>();
      final releaseSave = Completer<void>();
      var first = true;
      source.afterSave = () async {
        if (!first) return;
        first = false;
        savedDraft.complete();
        await releaseSave.future;
      };
      final login = flow(_Adapter());
      final pending = login.probe([_cookie('candidate')]);
      await savedDraft.future;
      if (logout) {
        session.logout();
      } else {
        login.cancel();
      }
      source.data['customSetting'] = 'new setting';
      await source.saveData();
      releaseSave.complete();
      expect((await pending).errorMessage, '登录已取消');
      await login.settled;
      expect(source.data['account'], logout ? null : ['old', 'password']);
      expect((await saved())['account'], logout ? null : ['old', 'password']);
      expect((await saved())['customSetting'], 'new setting');
      expect(jar.loadForRequestCookieHeader(_site), logout ? '' : 'auth=old');
    });
  }

  test('password failure and response cookies preserve an existing web account',
      () async {
    source.data['account'] = 'web';
    await source.saveData();
    final adapter = _Adapter(
        respond: (_) => _response(
            html: '{"html":"Wrong password"}',
            cookie: 'auth=visitor; Domain=.wnacg.com; Path=/'));
    final result = await htPasswordLogin('new', 'wrong',
        session: session, network: network(adapter));
    expect(result.error, isTrue);
    expect(source.data['account'], 'web');
    expect((await saved())['account'], 'web');
    expect(jar.loadForRequestCookieHeader(_site), 'auth=old');
  });

  test('password success reuses its POST and saves a password session',
      () async {
    final adapter = _Adapter(
        respond: (_) => _response(
            html: '{"html":"登錄成功"}',
            cookie:
                'auth=password; Domain=.wnacg.com; Path=/; HttpOnly; Secure'));
    final result = await htPasswordLogin('new & user', 'p=word',
        session: session, network: network(adapter));
    expect(result.data, isTrue);
    expect(source.data['account'], ['new & user', 'p=word']);
    expect((await saved())['account'], ['new & user', 'p=word']);
    expect(adapter.bodies, ['login_name=new%20%26%20user&login_pass=p%3Dword']);
    expect(jar.loadForRequestCookieHeader(_site), 'auth=password');
  });

  for (final method in ['GET', 'POST']) {
    test('late ordinary $method cannot overwrite a newer login cookie',
        () async {
      final gate = Completer<ResponseBody>();
      final started = Completer<void>();
      final adapter = _Adapter(respond: (_) {
        started.complete();
        return gate.future;
      });
      final client = network(adapter);
      final pending = method == 'GET'
          ? client.get('${_site}users-users_fav.html', cache: false)
          : client.post('${_site}users-favorite.html', 'fixture=1');
      await started.future;
      expect(adapter.requests.single.headers['cookie'], 'auth=old');
      expect(
          (await flow(_Adapter()).probe([_cookie('candidate')])).data, isTrue);
      gate.complete(_response(cookie: 'auth=late; Domain=.wnacg.com; Path=/'));
      await pending;
      expect(jar.loadForRequestCookieHeader(_site), 'auth=candidate');
    });
  }

  test(
      'shared cookie interceptor rejects late image cookies without HT metadata',
      () async {
    final gate = Completer<ResponseBody>();
    final started = Completer<void>();
    final adapter = _Adapter(respond: (_) {
      started.complete();
      return gate.future;
    });
    final dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(CookieManagerSql(jar));
    try {
      final pending = dio.get<String>('https://www.wnacg.com/image.jpg');
      await started.future;
      expect(
          (await flow(_Adapter()).probe([_cookie('candidate')])).data, isTrue);
      gate.complete(_response(cookie: 'auth=late; Domain=.wnacg.com; Path=/'));
      await pending;
      expect(jar.loadForRequestCookieHeader(_site), 'auth=candidate');
    } finally {
      dio.close(force: true);
    }
  });

  test(
      'source-scoped cookie pause leaves other sources accepting response cookies',
      () async {
    final resume = jar.pauseResponseCookiesForDomains(session.domains);
    final adapter = _Adapter(
        respond: (_) => _response(
            cookie: 'other=updated; Domain=.eh.fixture.test; Path=/'));
    final dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(CookieManagerSql(jar));
    try {
      await dio.get<String>('https://eh.fixture.test/');
      expect(
          jar.loadForRequestCookieHeader(Uri.parse('https://eh.fixture.test/')),
          'other=updated');
      expect(jar.loadForRequestCookieHeader(_site), 'auth=old');
    } finally {
      resume();
      resume();
      dio.close(force: true);
    }
  });

  test('mobile cookie extraction keeps host, path, expiry and flags', () {
    final expiry = DateTime.now().add(const Duration(days: 1));
    final cookie = mobileLoginCookie(
        mobile.Cookie(
          name: 'auth',
          value: 'metadata',
          domain: '.wnacg.com',
          path: '/users',
          expiresDate: expiry.millisecondsSinceEpoch,
          isSecure: true,
          isHttpOnly: true,
        ),
        _site);
    expect(cookie.domain, '.wnacg.com');
    expect(cookie.path, '/users');
    expect(
        cookie.expires!.millisecondsSinceEpoch, expiry.millisecondsSinceEpoch);
    expect(cookie.secure, isTrue);
    expect(cookie.httpOnly, isTrue);
    final hostOnly = mobileLoginCookie(
        mobile.Cookie(
          name: 'auth',
          value: 'session',
          isSessionOnly: true,
          expiresDate: expiry.millisecondsSinceEpoch,
        ),
        _site);
    expect(hostOnly.domain, 'www.wnacg.com');
    expect(hostOnly.expires, isNull);
    jar.replaceCookiesForDomains(session.domains, [cookie]);
    expect(jar.loadForRequestCookieHeader(_site), '');
    expect(jar.loadForRequestCookieHeader(_site.resolve('/users/settings')),
        'auth=metadata');
    expect(jar.loadForRequestCookieHeader(_site.resolve('/users-other')), '');
    expect(
        jar.loadForRequestCookieHeader(Uri.parse('http://www.wnacg.com/users')),
        '');
  });

  test('a deleted Max-Age response is not saved as a permanent session', () {
    jar.saveFromResponseCookieHeader(
        _site, ['auth=gone; Domain=.wnacg.com; Path=/; Max-Age=0']);
    expect(jar.loadForRequestCookieHeader(_site), '');
  });

  test('custom site replacement never claims its parent domain', () {
    final custom = HtAccountSession(
        source: source,
        cookieJar: jar,
        site: Uri.parse('https://custom.fixture.test/'));
    expect(custom.domains, {'custom.fixture.test', '.custom.fixture.test'});
    expect(custom.scopedCookies([_cookie('parent', domain: '.fixture.test')]),
        isEmpty);
    expect(
        () =>
            jar.replaceCookiesForDomains(custom.domains, [_cookie('outside')]),
        throwsArgumentError);
    expectOld();
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _listFixture = '''
<main><a href="/ja/ssis-001/">
<img src="https://cdn.example/cover.jpg"><h2>Fixture</h2>
</a></main>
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

  test('list challenge exposes verification and retry reuses cookies and UA',
      () async {
    final client = network((request) => requests.length == 1
        ? ResponseBody.fromString(
            '<script>window._cf_chl_opt = {};</script>', 403)
        : ResponseBody.fromString(_listFixture, 200));
    final blocked = await client.getLatest(1);
    final challenge = CloudflareException.fromString(blocked.errorMessage!);
    expect(challenge?.url, 'https://missav.ai/ja/new-releases?page=1');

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

    final recovered = await client.getLatest(1);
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

  test('CSRF challenge is preserved without posting a favorite mutation',
      () async {
    final result =
        await network((_) => ResponseBody.fromString('blocked', 403, headers: {
              'cf-mitigated': ['challenge']
            })).mutateFavorite('ssis-001', true);
    expect(CloudflareException.fromString(result.errorMessage!)?.url,
        'https://missav.ai/ja/login');
    expect(requests.single.method, 'GET');
  });

  test('login browser UA is used before a separate challenge is saved',
      () async {
    source.data['userAgent'] = 'login-browser-agent';
    jar.saveCookies([Cookie('cf_clearance', 'login-clearance')],
        defaultDomain: 'missav.ai');
    final result =
        await network((_) => ResponseBody.fromString(_listFixture, 200))
            .getLatest(1);
    expect(result.error, isFalse);
    expect(requests.single.headers['User-Agent'], 'login-browser-agent');
  });

  test('disabled sources do not start requests or verification', () async {
    final client = network((_) => throw StateError('request started'));
    appdata.appSettings.setComicSourceEnabled(missavKey, false);
    final result = await client.getLatest(1);
    expect(result.error, isTrue);
    expect(requests, isEmpty);
  });
}

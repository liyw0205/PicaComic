import 'dart:async';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/hanime.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/hanime_state.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/hanime/browser_session.dart';
import 'package:pica_comic/network/hanime/favorite_action.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/hanime/parser.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/site_account_session.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';
import 'package:pica_comic/pages/hanime/browse_page.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/pages/hanime/browser_host.dart';
import 'package:pica_comic/pages/hanime/login.dart';
import 'package:pica_comic/pages/hanime/video_page.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';
import 'support/missav_webview_fixture.dart';

String _card(String id, String title) => '''
<div class="search-doujin-videos" title="$title">
  <a class="overlay" href="/watch?v=$id"></a>
  <img src="https://media.test/image/icon/card_doujin_background.jpg">
  <img src="https://media.test/$id.jpg">
  <div class="card-mobile-title">$title</div>
  <div class="card-mobile-duration">12:34</div>
  <a class="card-mobile-user" href="/search?query=artist">Artist $id</a>
</div>''';

String _list() => '''<main>
<div class="home-rows-videos-wrapper">${_card('42', 'First')}</div>
<div class="home-rows-videos-wrapper">${_card('43', 'Second')}${_card('42', 'First')}</div>
<ul class="pagination"><li><a href="?page=3">3</a></li></ul>
</main>''';

String _detail({bool streams = true, bool saved = false}) => '''
<meta name="csrf-token" content="csrf-token">
<link rel="canonical" href="https://hanime1.me/watch?v=42">
<h3 id="shareBtn-title">Test video</h3>
<video id="player">${streams ? '''
<source src="https://media.test/video-720p.mp4?token=private" size="720">
<source data-src="https://media.test/video-1080p.mp4?token=private" size="1080">
<source src="https://media.test/video.m3u8" size="2160">
''' : ''}</video>
<div class="video-description-panel"><div class="video-caption-text">Description</div></div>
<div class="video-tags"><a href="/search?tags%5B%5D=Tag">Tag <span>(42)</span></a></div>
<div id="playlist-scroll">${_card('42', 'Test video')}${_card('43', 'Episode two')}</div>
<div id="related-tabcontent">${_card('43', 'Episode two')}${_card('44', 'Related video')}</div>
<input id="save" ${saved ? 'checked' : ''}>
''';

class _Routes extends NavigatorObserver {
  final pages = <AppPageRoute>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is AppPageRoute) pages.add(route);
  }
}

class _LoginCookies extends PlatformCookieManager {
  _LoginCookies()
      : super.implementation(const PlatformCookieManagerCreationParams());

  String session = 'before-login';

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async =>
      [
        Cookie(name: 'cf_clearance', value: 'verified', path: '/'),
        Cookie(name: 'hanime_session', value: session, path: '/'),
      ];
}

class _LoginPlatform extends MissAvTestWebViewPlatform {
  final cookies = _LoginCookies();

  @override
  PlatformCookieManager createPlatformCookieManager(
          PlatformCookieManagerCreationParams params) =>
      cookies;
}

class _LoginSource extends ComicSource {
  _LoginSource()
      : super.named(name: 'Hanime', key: hanimeKey, filePath: 'built-in');

  int saves = 0;

  @override
  Future<void> saveData() async => saves++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Appdata oldData;
  late List<ComicSource> oldSources;
  late io.Directory root;

  setUpAll(() async {
    root = await io.Directory.systemTemp.createTemp('hanime-');
    App.dataPath = root.path;
    AppTranslation.translations = const {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    oldData = appdata;
    oldSources = ComicSource.sources;
    appdata = Appdata()..settings[82] = '000000';
    appdata.appSettings.setComicSourceEnabled(hanimeKey, true);
    ComicSource.sources = [hanime];
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    hanime.invalidateRequests();
    appdata = oldData;
    ComicSource.sources = oldSources;
  });

  test('source registers specialized pages and safe numeric identities', () {
    expect(ComicSourceContract.validateDefinition(hanime), isEmpty);
    expect(hanime.loadComicPages, isNull);
    expect(hanime.searchPageData!.createSession, isNotNull);
    for (final input in ['42', '/watch?v=42', hanimeVideoUrl('42')]) {
      expect(hanimeIdOf(input), '42');
    }
    for (final input in [
      '0',
      '42/slug',
      '//other.test/watch?v=42',
      'https://hanime1.me@other.test/watch?v=42',
      '/watch?v=42&v=43',
      '/watch?v=42#fragment'
    ]) {
      expect(hanimeIdOf(input), isNull, reason: input);
    }
    expect(hanimeHistoryId('hanime:42'), '42');
    expect(hanimeHistoryId('rule34video:42/slug'), isNull);
    expect(hanimeHistoryId('hanime:${hanimeVideoUrl('42')}'), isNull);
    final video = HanimeParser.video(_detail(), '42');
    final favorite = FavoriteItem.fromBaseComic(video.brief);
    expect(favorite.target, '42');
    expect(favorite.type, const FavoriteType(hanimeSourceId));
    expect(FavoriteType(hanimeKey.hashCode), favorite.type);
    expect(video.target, 'hanime:42');
    expect(video.historyType.name, 'Hanime');
  });

  test('old settings migrate with Hanime disabled and preserve source bits',
      () {
    final defaults = Appdata().settings;
    for (var bits = 0; bits < 64; bits++) {
      final flags = bits.toRadixString(2).padLeft(6, '0');
      appdata.settings = SettingsSchema.decode(
          defaults.take(hanimeEnabledSettingIndex).toList()..[82] = flags,
          defaults,
          strict: true);
      expect(appdata.appSettings.isComicSourceEnabled(hanimeKey), isFalse);
      appdata.appSettings.setComicSourceEnabled(hanimeKey, true);
      expect(appdata.settings[82], flags);
      expect(appdata.settings[rule34videoEnabledSettingIndex], '0');
      expect(appdata.appSettings.isComicSourceEnabled(hanimeKey), isTrue);
    }
    final invalid = List.of(defaults)..[hanimeEnabledSettingIndex] = 'yes';
    expect(SettingsSchema.decode(invalid, defaults)[hanimeEnabledSettingIndex],
        '0');
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
  });

  test(
      'list parses overlay cards across sections without titles or covers leaking',
      () {
    final (videos, last) =
        HanimeParser.list(_list(), Uri.parse('$hanimeBaseUrl/'));
    expect(videos.map((v) => v.id), ['42', '43']);
    expect(videos.map((v) => v.title), ['First', 'Second']);
    expect(videos.map((v) => v.cover),
        ['https://media.test/42.jpg', 'https://media.test/43.jpg']);
    expect(videos.first.duration, '12:34');
    expect(videos.last.info, 'Artist 43');
    expect(last, 3);
    const directCards = '''<div class="home-rows-videos-wrapper">
    <a href="/watch?v=51"><img src="/51.jpg"><div class="home-rows-videos-title">One</div></a>
    <a href="/watch?v=52"><img src="/52.jpg"><div class="home-rows-videos-title">Two</div></a>
    </div>''';
    expect(
        HanimeParser.list(directCards, Uri.parse('$hanimeBaseUrl/'))
            .$1
            .map((v) => v.title),
        ['One', 'Two']);
    final lazy = HanimeParser.list('''
      <div class="home-rows-videos-wrapper">
        <a href="/watch?v=53">
          <img src="data:image/gif;base64,placeholder"
            data-srcset="/53-small.jpg 320w, /53-cover.jpg 720w">
          <div class="home-rows-videos-title">Lazy cover</div>
        </a>
      </div>''', Uri.parse('$hanimeBaseUrl/')).$1;
    expect(lazy.single.cover, '$hanimeBaseUrl/53-cover.jpg');
  });

  test('playlist titles stay paired with their watch IDs', () {
    final detail = _detail().replaceFirst(
        RegExp(
            r'<div id="playlist-scroll">[\s\S]*?(?=<div id="related-tabcontent">)'),
        '''
    <div id="playlist-scroll" class="playlist-video-card" title="Series">
      <a href="/watch?v=42"><img src="/42.jpg"><span>12:34</span></a>
      <a href="/watch?v=43" title="Episode two"><img src="/43.jpg"><span>12:34</span></a>
    </div>''');
    final video = HanimeParser.video(detail, '42');
    expect(video.playlist.map((v) => v.title), ['Test video', 'Episode two']);
    expect(video.series.single.title, 'Episode two');
  });

  test(
      'playlist cards use .video-title instead of thumbnail duration and stats',
      () {
    String playlistCard(String id, String title) => '''
      <div class="playlist-hover-wrap clickable-row" data-href="https://hanime1.me/watch?v=$id">
        <div class="playlist-video-card video-item-container no-select">
          <div class="video-thumb-container horizontal-card">
            <div class="thumb-container">
              <a href="https://hanime1.me/watch?v=$id">
                <img class="main-thumb" src="https://hanime1.me/thumb-$id.jpg">
                <div class="duration">16:30</div>
                <div class="stats-container">
                  <div class="stat-item"><i class="material-icons">thumb_up</i> 98%</div>
                  <div class="stat-item">172.7万次</div>
                </div>
              </a>
            </div>
          </div>
          <div class="video-info-container">
            <h4 class="video-title"><a href="https://hanime1.me/watch?v=$id">$title</a></h4>
            <div class="video-meta-data">
              <div class="meta-author"><a href="/search?query=artist">Artist</a></div>
              <div class="meta-stats"><a href="/search?genre=genre">里番</a> • <span>2天前</span></div>
            </div>
          </div>
        </div>
      </div>''';
    final detail = _detail().replaceFirst(
      RegExp(
          r'<div id="playlist-scroll">[\s\S]*?(?=<div id="related-tabcontent">)'),
      '<div id="playlist-scroll">'
      '${playlistCard('42', '樱花绽裂 飘落的花瓣 2')}'
      '${playlistCard('43', '樱花绽裂 飘落的花瓣 1')}'
      '</div>',
    );
    final video = HanimeParser.video(detail, '42');
    expect(video.playlist.map((v) => v.title), [
      'Test video',
      '樱花绽裂 飘落的花瓣 1',
    ]);
    expect(video.series.map((v) => v.title), ['樱花绽裂 飘落的花瓣 1']);
    expect(video.series.single.duration, '16:30');
    expect(video.series.single.cover, 'https://hanime1.me/thumb-43.jpg');
  });

  test('canonical may omit pagination while wrong document identities fail',
      () {
    for (final canonical in [hanimeBaseUrl, '$hanimeBaseUrl/']) {
      for (final path in ['', '/']) {
        expect(
            HanimeParser.list(
                    '<link rel="canonical" href="$canonical">${_list()}',
                    Uri.parse('$hanimeBaseUrl$path'))
                .$1,
            hasLength(2));
      }
    }
    expect(
        HanimeParser.list('<div id="home-rows-wrapper"></div>',
                Uri.parse('$hanimeBaseUrl/search'))
            .$1,
        isEmpty);
    final target = Uri.parse('$hanimeBaseUrl/search?query=test&page=2');
    expect(
        HanimeParser.list(
                '<link rel="canonical" href="$hanimeBaseUrl/search?query=test">${_list()}',
                target)
            .$1,
        hasLength(2));
    for (final canonical in [
      '$hanimeBaseUrl/',
      '$hanimeBaseUrl/search?query=other',
      'https://other.test/search?query=test'
    ]) {
      expect(
          () => HanimeParser.list(
              '<link rel="canonical" href="$canonical">${_list()}', target),
          throwsFormatException);
    }
    expect(
        () => HanimeParser.video(
            _detail().replaceFirst('watch?v=42', 'watch?v=43'), '42'),
        throwsFormatException);
    expect(() => HanimeParser.list('<html>Error</html>', target),
        throwsFormatException);
    expect(HanimeParser.list('<div class="search-results"></div>', target).$1,
        isEmpty);
  });

  test(
      'detail extracts fresh MP4 qualities and separate series and recommendations',
      () {
    final video = HanimeParser.video(
        _detail().replaceFirst('<video id="player">',
            '<video id="player" poster="https://media.test/poster.jpg">'),
        '42');
    expect(video.title, 'Test video');
    expect(video.cover, 'https://media.test/poster.jpg');
    final withoutPoster = _detail().replaceFirst('<video id="player">',
        '<video id="player" src="https://media.test/video.mp4">');
    expect(HanimeParser.video(withoutPoster, '42').cover, isEmpty);
    expect(
        HanimeParser.video(
                '$withoutPoster<div id="video-details"><img data-src="/cover.jpg"></div>',
                '42')
            .cover,
        '$hanimeBaseUrl/cover.jpg');
    expect(video.sources.map((v) => v.height), [720, 1080]);
    expect(video.sources.last.url, contains('token=private'));
    expect(video.description, 'Description');
    expect(video.tags, ['Tag']);
    expect(video.tagCounts, {'Tag': 42});
    final withoutCount = HanimeParser.video(
        _detail().replaceFirst(' <span>(42)</span>', ''), '42');
    expect(withoutCount.tags, ['Tag']);
    expect(withoutCount.tagCounts, isEmpty);
    expect(video.series.map((v) => v.id), ['43']);
    expect(video.series.single.title, 'Episode two');
    expect(video.playlist.map((v) => v.id), ['42', '43']);
    expect(video.playlist.map((v) => v.title), ['Test video', 'Episode two']);
    final reversed = HanimeParser.video(
        _detail().replaceFirst(
            '${_card('42', 'Test video')}${_card('43', 'Episode two')}',
            '${_card('43', 'Episode two')}${_card('42', 'Test video')}'),
        '42');
    expect(reversed.playlist.map((v) => v.id), ['43', '42']);
    expect(video.related.map((v) => v.id), ['44']);
    expect(HanimeParser.video(_detail(streams: false), '42').sources, isEmpty);
  });

  test('network sends site values and distinguishes CF from ordinary failures',
      () async {
    late Uri requested;
    var body = _list();
    final network = HanimeNetwork(loader: (uri, token) async {
      requested = uri;
      return Res(body);
    });
    final list = await network.getList(2,
        keyword: 'test value', genre: '裏番', sort: '最新上傳', tag: 'Tag');
    expect(list.error, isFalse);
    expect(requested.path, '/search');
    expect(requested.queryParameters, {
      'page': '2',
      'query': 'test value',
      'genre': '裏番',
      'sort': '最新上傳',
      'tags[]': 'Tag'
    });
    expect(list.subData, 3);
    body =
        '<html><title>Just a moment...</title><script src="/cdn-cgi/challenge-platform/scripts/jsd/main.js"></script></html>';
    final challenge = await network.getList(1);
    expect(CloudflareException.fromString(challenge.errorMessage!), isNotNull);
    final badGateway = await HanimeNetwork(
        loader: (_, __) async => const Res.error('HTTP 502')).getList(1);
    expect(badGateway.errorMessage, 'HTTP 502');
    expect(CloudflareException.fromString(badGateway.errorMessage!), isNull);
    body = '<link rel="canonical" href="$hanimeBaseUrl/">${_list()}';
    final wrongPage = await network.getList(1, keyword: 'test');
    expect(wrongPage.errorMessage, 'Hanime 页面数据异常，请刷新重试');
    expect(LogManager.logs.last.title, 'Hanime');
    expect(LogManager.logs.last.content,
        contains('reason=Unexpected Hanime document'));
    expect(LogManager.logs.last.content, isNot(contains(body)));
  });

  test('favorite action verifies a Cloudflare challenge then retries once',
      () async {
    var requests = 0;
    final challenge = CloudflareException('$hanimeBaseUrl/save');
    var verifiedUrl = '';
    final result = await runHanimeFavoriteAction(() async {
      requests++;
      return requests == 1 ? Res.error(challenge.toString()) : const Res(true);
    }, verifyChallenge: (value) async {
      verifiedUrl = value.url;
      return true;
    });
    expect(result.error, isFalse);
    expect(requests, 2);
    expect(verifiedUrl, '$hanimeBaseUrl/');
  });

  test('native logout cleanup failure still clears the Hanime account',
      () async {
    final previousJar = SingleInstanceCookieJar.instance;
    final jar = SingleInstanceCookieJar('${root.path}/logout-cookies.db');
    SingleInstanceCookieJar.instance = jar;
    addTearDown(() {
      jar.dispose();
      SingleInstanceCookieJar.instance = previousJar;
    });
    final source = _LoginSource()..data['account'] = '42';
    ComicSource.sources = [source];
    final network = HanimeNetwork(
        source: source,
        loader: (_, __) async {
          fail('Logout must not issue a network request');
        });

    await network.logout(
        clearNativeCookies: (_, __) async =>
            throw StateError('native cookie manager unavailable'));
    expect(source.isLogin, isFalse);
    expect(source.saves, 1);
  });

  test('native logout expires cookies with host-only and prefix-safe scopes',
      () async {
    final writes = <Map<String, Object?>>[];
    await expireNativeAccountCookie(
        Uri.parse('$hanimeBaseUrl/user/42'),
        io.Cookie('__Host-Http-session', 'private')
          ..domain = 'hanime1.me'
          ..path = '/user'
          ..secure = true
          ..httpOnly = true, setCookie: ({
      required uri,
      required name,
      required value,
      required path,
      required domain,
      required expiresDate,
      required maxAge,
      required isSecure,
      required isHttpOnly,
    }) async {
      writes.add({
        'uri': uri,
        'name': name,
        'value': value,
        'path': path,
        'domain': domain,
        'expiresDate': expiresDate,
        'maxAge': maxAge,
        'isSecure': isSecure,
        'isHttpOnly': isHttpOnly,
      });
      return true;
    });
    expect(writes, hasLength(1));
    expect((writes.single['uri'] as Uri).path, '/');
    expect(writes.single['domain'], isNull);
    expect(writes.single['path'], '/');
    expect(writes.single['value'], isEmpty);
    expect(writes.single['maxAge'], -1);
    expect(writes.single['expiresDate'], 0);
    expect(writes.single['isSecure'], isTrue);
    expect(writes.single['isHttpOnly'], isTrue);

    writes.clear();
    await expireNativeAccountCookie(
        Uri.parse('$hanimeBaseUrl/user/42'),
        io.Cookie('session', 'private')
          ..domain = '.hanime1.me'
          ..path = '/user'
          ..secure = true, setCookie: ({
      required uri,
      required name,
      required value,
      required path,
      required domain,
      required expiresDate,
      required maxAge,
      required isSecure,
      required isHttpOnly,
    }) async {
      writes.add({'uri': uri, 'domain': domain, 'path': path});
      return true;
    });
    expect(writes.map((entry) => entry['domain']), [null, '.hanime1.me']);
    expect(writes.every((entry) => entry['path'] == '/user'), isTrue);
  });

  test(
      'browser waits for list content instead of accepting an advertisement video',
      () {
    final engine = FlutterQjs();
    try {
      Object? read(
          {String path = '/',
          String? host,
          bool cards = false,
          bool video = false,
          bool complete = true,
          int status = 200}) {
        return engine.evaluate('''(() => {
          const location = {href: '$hanimeBaseUrl$path', pathname: '$path'};
          const window = {};
          const performance = {getEntriesByType: () => [{responseStatus: $status}]};
          const document = {
            readyState: '${complete ? 'complete' : 'interactive'}',
            title: 'Hanime', body: {}, documentElement: {outerHTML: 'page-html'},
            querySelector: selector => {
              if (${host != null} && selector.split(',').includes('${host ?? ''}')) return {};
              if ($video && selector.split(',').includes('video')) return {};
              if ($cards && selector.startsWith('a[href')) return {};
              return null;
            },
            querySelectorAll: () => []
          };
          return ($hanimeBrowserSnapshot);
        })()''');
      }

      expect(read(video: true), contains('"pending":true'));
      expect(read(video: true, status: 502), contains('HTTP 502'));
      expect(read(host: '#home-rows-wrapper', complete: false),
          contains('"pending":true'));
      expect(
          read(host: '.home-rows-videos-wrapper', cards: true, complete: false),
          contains('"html":"page-html"'));
      expect(read(path: '/search', host: '#search-results'),
          contains('"html":"page-html"'));
      expect(read(path: '/watch', video: true), contains('"html":"page-html"'));
    } finally {
      engine.close();
      engine.port.close();
    }
  });

  test('active verified browser session handles Hanime page requests',
      () async {
    final sessions = HanimeBrowserSessions();
    final owner = Object();
    var browserCalls = 0;
    var nativeCalls = 0;
    sessions.attach(
        owner,
        HanimeBrowserConnection(
            source: hanime,
            isCurrent: () => true,
            load: (uri, _) async {
              browserCalls++;
              expect(uri.origin, hanimeBaseUrl);
              return Res(_list());
            }));
    final network = HanimeNetwork(
        source: hanime,
        browserSessions: sessions,
        loader: (_, __) async {
          nativeCalls++;
          return const Res.error('HTTP 403');
        });

    final result = await network.getList(1);

    expect(result.error, isFalse);
    expect(browserCalls, 1);
    expect(nativeCalls, 0);
    sessions.detach(owner);
  });

  test('favorite mutation uses the active verified browser session', () async {
    final source = _LoginSource()..data['account'] = '42';
    ComicSource.sources = [source];
    final sessions = HanimeBrowserSessions();
    final owner = Object();
    var browserWrites = 0;
    var nativeWrites = 0;
    sessions.attach(
        owner,
        HanimeBrowserConnection(
            source: source,
            isCurrent: () => true,
            load: (_, __) async => const Res('unused'),
            setSaved: (id, saved, token) async {
              browserWrites++;
              expect(id, '42');
              expect(saved, isTrue);
              expect(token.isCancelled, isFalse);
              return const Res(true);
            }));
    final network = HanimeNetwork(
        source: source,
        browserSessions: sessions,
        loader: (_, __) async {
          nativeWrites++;
          return const Res.error('Dio must not handle browser favorites');
        });

    final result = await network.setSaved('42', saved: true);

    expect(result.error, isFalse);
    expect(browserWrites, 1);
    expect(nativeWrites, 0);
    sessions.detach(owner);
  });

  String _authorDetail({String? status = ''}) =>
      _detail().replaceFirst('</video>', '''</video>
<div class="video-details-wrapper">
  <a href="https://hanime1.me/user/351590"><img id="video-user-avatar" src="/avatar.jpg"></a>
  <a id="video-artist-name" href="https://hanime1.me/search?query=shaggy%20SU">shaggy SU</a>
  ${status == null ? '' : '''
  <form id="video-subscribe-form" action="https://hanime1.me/subscribe">
    <input type="hidden" name="_token" value="csrf-token">
    <input name="subscribe-user-id" type="hidden" value="2267674">
    <input name="subscribe-artist-id" type="hidden" value="351590">
    <input name="subscribe-status" type="hidden" value="$status">
    <button id="video-subscribe-btn">${status == '1' ? '已订阅' : '订阅'}</button>
  </form>'''}
</div>''');

  test('video parser extracts author identity and subscription state', () {
    final subscribed = HanimeParser.video(_authorDetail(status: '1'), '42');
    expect(subscribed.authorName, 'shaggy SU');
    expect(subscribed.artistId, '351590');
    expect(subscribed.accountUserId, '2267674');
    expect(subscribed.artistSubscribed, isTrue);

    final unknown = HanimeParser.video(_authorDetail(status: null), '42');
    expect(unknown.authorName, 'shaggy SU');
    expect(unknown.artistId, '351590');
    expect(unknown.artistSubscribed, isNull);
  });

  test('author subscription uses browser session without direct writes',
      () async {
    final source = _LoginSource()..data['account'] = '2267674';
    ComicSource.sources = [source];
    final sessions = HanimeBrowserSessions();
    final owner = Object();
    final calls = <(String, String, bool)>[];
    sessions.attach(
        owner,
        HanimeBrowserConnection(
            source: source,
            isCurrent: () => true,
            load: (_, __) async => const Res('unused'),
            setSubscribed: (videoId, artistId, subscribed, token) async {
              calls.add((videoId, artistId, subscribed));
              return Res(subscribed);
            }));
    final network = HanimeNetwork(
        source: source,
        browserSessions: sessions,
        loader: (_, __) async =>
            const Res.error('Dio must not handle browser subscriptions'));

    final result = await network.setArtistSubscribed(
        videoId: '42', artistId: '351590', subscribed: true);
    expect(result.error, isFalse);
    expect(result.data, isTrue);
    expect(calls, [('42', '351590', true)]);
    sessions.detach(owner);
  });

  test('subscribe response button html reports resulting status', () {
    expect(
        HanimeParser.subscribeStatusFromButtonHtml(
            '<form id="video-subscribe-form"><input name="subscribe-status" value="1"></form>'),
        isTrue);
    expect(
        HanimeParser.subscribeStatusFromButtonHtml(
            '<form id="video-subscribe-form"><input name="subscribe-status" value=""></form>'),
        isFalse);
  });

  test(
      'direct subscribe poster sends current toggle status and verifies result',
      () async {
    final source = _LoginSource()..data['account'] = '2267674';
    ComicSource.sources = [source];
    var state = '';
    final sent = <String>[];
    final network = HanimeNetwork(
        source: source,
        loader: (uri, _) async => Res(_authorDetail(status: state)),
        poster: (uri, fields) async {
          expect(uri.toString(), '$hanimeBaseUrl/watch?v=42');
          expect(fields['subscribe-user-id'], '2267674');
          expect(fields['subscribe-artist-id'], '351590');
          expect(fields['_token'], 'csrf-token');
          sent.add(fields['subscribe-status']!);
          state = fields['subscribe-status'] == '1' ? '' : '1';
          return Res(
              '{"subscribeBtn":"<form><input name=\\"subscribe-status\\" value=\\"$state\\"></form>"}');
        });

    final first = await network.setArtistSubscribed(
        videoId: '42', artistId: '351590', subscribed: true);
    expect(first.error, isFalse, reason: first.errorMessage);
    final second = await network.setArtistSubscribed(
        videoId: '42', artistId: '351590', subscribed: false);
    expect(second.error, isFalse, reason: second.errorMessage);
    expect(sent, ['', '1']);
  });

  testWidgets(
      'login retains the verified page and publishes its UA before account completion',
      (tester) async {
    final previousPlatform = InAppWebViewPlatform.instance;
    final previousJar = SingleInstanceCookieJar.instance;
    final source = _LoginSource();
    ComicSource.sources = [source];
    final platform = _LoginPlatform();
    InAppWebViewPlatform.instance = platform;
    const browserUA = 'Verified Android WebView UA';
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
        'cloudflare.userAgent.$hanimeBaseUrl', browserUA);
    SingleInstanceCookieJar.instance = null;
    final jar = SingleInstanceCookieJar('${root.path}/login-cookies.db');
    addTearDown(() {
      jar.dispose();
      SingleInstanceCookieJar.instance = previousJar;
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });
    var verified = false;
    var html = '<a id="user-modal-trigger" href="/login">Login</a>';
    platform.controller.currentUrl = WebUri('$hanimeBaseUrl/login');
    platform.controller.javascriptResult = (source) {
      if (source == 'navigator.userAgent') return browserUA;
      if (source == 'JSON.stringify(document.documentElement.outerHTML)') {
        return html;
      }
      return verified;
    };
    await tester.pumpWidget(
        MaterialApp(navigatorKey: App.navigatorKey, home: const Scaffold()));
    final opening = openHanimeLogin(App.globalContext!);
    addTearDown(() {
      final revision = HanimeNetwork.accountSessionRevision;
      HanimeNetwork.endAccountSessionChange(revision);
    });
    await tester.pumpAndSettle();
    final view = tester.widget<InAppWebView>(find.byType(InAppWebView));
    expect(view.platform.params.initialSettings?.userAgent, browserUA);
    expect(view.platform.params.initialSettings?.useShouldOverrideUrlLoading,
        isFalse);
    expect(source.isLogin, isFalse);
    expect(jar.loadForRequest(Uri.parse('$hanimeBaseUrl/')), isEmpty);

    verified = true;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(App.navigatorKey.currentState!.canPop(), isTrue);
    expect(source.isLogin, isFalse);
    expect(await savedCloudflareUserAgent(Uri.parse(hanimeBaseUrl)), browserUA);
    expect(jar.loadForRequestCookieHeader(Uri.parse('$hanimeBaseUrl/')),
        contains('cf_clearance=verified'));
    expect(platform.creations, 1);
    expect(platform.controller.navigations, isEmpty);

    platform.cookies.session = 'after-login';
    html = '<a id="user-modal-trigger" href="/user/42">Account</a>';
    final completed = Completer<void>();
    opening.then((_) => completed.complete());
    for (var i = 0; i < 8 && !completed.isCompleted; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(completed.isCompleted, isTrue);
    await opening;
    expect(source.data['account'], '42');
    expect(source.saves, 1);
    expect(App.navigatorKey.currentState!.canPop(), isFalse);
    expect(jar.loadForRequestCookieHeader(Uri.parse('$hanimeBaseUrl/')),
        contains('hanime_session=after-login'));
    expect(platform.creations, 1);
    expect(platform.controller.navigations, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('author name follows, shows badge, and confirms unfollow',
      (tester) async {
    final source = _LoginSource()..data['account'] = '2267674';
    ComicSource.sources = [source];
    var subscribed = false;
    final calls = <bool>[];
    final network = HanimeNetwork(
        source: source,
        loader: (uri, _) async => Res(
            _authorDetail(status: subscribed ? '1' : '')
                .replaceAll(RegExp(r'<img[^>]*>'), '')),
        poster: (uri, fields) async {
          calls.add(fields['subscribe-status'] != '1');
          subscribed = fields['subscribe-status'] != '1';
          final value = subscribed ? '1' : '';
          return Res(
              '{"subscribeBtn":"<form><input name=\\"subscribe-status\\" value=\\"$value\\"></form>"}');
        });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: HanimeVideoPage(id: '42', network: network)));
    await tester.pumpAndSettle();

    final author = find.byKey(const Key('hanime-author-subscribe'));
    expect(author, findsOneWidget);
    expect(
        find.byKey(const Key('hanime-author-subscribed-icon')), findsNothing);

    await tester.ensureVisible(author);
    await tester.tap(author);
    await tester.pumpAndSettle();
    expect(calls, [true]);
    expect(
        find.byKey(const Key('hanime-author-subscribed-icon')), findsOneWidget);

    await tester.tap(author);
    await tester.pumpAndSettle();
    expect(find.text('取消关注'), findsWidgets);
    await tester.tap(find.widgetWithText(TextButton, '取消关注'));
    await tester.pumpAndSettle();
    expect(calls, [true, false]);
    await tester.pump(const Duration(seconds: 3));
    expect(
        find.byKey(const Key('hanime-author-subscribed-icon')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unknown author status is filled silently after first render',
      (tester) async {
    final source = _LoginSource()..data['account'] = '2267674';
    ComicSource.sources = [source];
    var reads = 0;
    final network = HanimeNetwork(
      source: source,
      loader: (uri, _) async {
        reads++;
        final html = reads == 1
            ? _authorDetail(status: null)
            : _authorDetail(status: '1');
        return Res(html.replaceAll(RegExp(r'<img[^>]*>'), ''));
      },
    );
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: HanimeVideoPage(id: '42', network: network)));
    await tester.pumpAndSettle();
    expect(reads, greaterThanOrEqualTo(2));
    expect(
        find.byKey(const Key('hanime-author-subscribed-icon')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'browser challenge releases the view and retry creates a new transport',
      (tester) async {
    final previousPlatform = InAppWebViewPlatform.instance;
    final platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
    addTearDown(() {
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });
    final network = HanimeNetwork(browserSessions: HanimeBrowserSessions());
    await tester.pumpWidget(MaterialApp(
        home: HanimeBrowserHost(
            network: network, child: const Scaffold(body: Text('Results')))));
    platform.controller.snapshot = {
      'url': '$hanimeBaseUrl/',
      'challenge': true
    };
    final challenged = network.getList(1);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }
    final error = await challenged;
    expect(CloudflareException.fromString(error.errorMessage!)?.url,
        '$hanimeBaseUrl/');
    expect(find.byKey(const Key('fixture-browser')), findsNothing);
    expect(platform.controller.stops, greaterThan(0));
    final reads = platform.controller.evaluations.length;
    await tester.pump(const Duration(seconds: 35));
    expect(platform.controller.evaluations, hasLength(reads));
    expect(platform.creations, 1);

    platform.controller.snapshot = {'pending': true};
    final retried = network.getVideo('42');
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
    expect(platform.creations, 2);
    expect(tester.widget<AppWebview>(find.byType(AppWebview)).initialUrl,
        hanimeVideoUrl('42'));
    expect(platform.controller.navigations, isEmpty);
    platform.controller.snapshot = {
      'url': hanimeVideoUrl('42'),
      'html': _detail()
    };
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }
    final video = await retried;
    expect(video.error, isFalse);
    expect(video.data.brief.id, '42');
    expect(find.text('Results'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite write and readback stay inside the verified WebView',
      (tester) async {
    final previousPlatform = InAppWebViewPlatform.instance;
    final platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
    addTearDown(() {
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });
    final source = _LoginSource()..data['account'] = '42';
    ComicSource.sources = [source];
    final network = HanimeNetwork(source: source);
    await tester.pumpWidget(MaterialApp(
        home: HanimeBrowserHost(
            network: network, child: const Scaffold(body: Text('Favorites')))));
    platform.controller.snapshot = {
      'url': hanimeVideoUrl('42'),
      'html': _detail(saved: false),
    };
    Map<String, dynamic>? posted;
    String? postedScript;
    platform.controller.asyncJavascriptResult = (functionBody, arguments) {
      postedScript = functionBody;
      posted = arguments;
      platform.controller.snapshot = {
        'url': hanimeVideoUrl('42'),
        'html': _detail(saved: true),
      };
      return {
        'url': hanimeVideoUrl('42'),
        'status': 200,
        'body': '<html>saved</html>',
      };
    };
    final result = network.setSaved('42', saved: true);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      if (platform.controller.requests.isNotEmpty) break;
    }
    expect(platform.controller.requests, isNotEmpty);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }
    final saved = await result;
    expect(saved.error, isFalse, reason: saved.errorMessage);
    expect(saved.data, isTrue);
    expect(postedScript, hanimeBrowserSave);
    expect(posted, {
      'url': '$hanimeBaseUrl/save',
      'referer': hanimeVideoUrl('42'),
      'form': {
        '_token': 'csrf-token',
        'input_id': 'save',
        'video_id': '42',
        'is_checked': 'true',
        'user_id': '',
      },
    });
    expect(platform.controller.requests, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('browser queue serializes page navigations', () async {
    final queue = HanimeBrowserQueue();
    final firstNavigation = Completer<Res<String>>();
    final paths = <String>[];
    final first =
        queue.load(Uri.parse('$hanimeBaseUrl/first'), CancelToken(), (uri, _) {
      paths.add(uri.path);
      return firstNavigation.future;
    });
    final second = queue.load(Uri.parse('$hanimeBaseUrl/second'), CancelToken(),
        (uri, _) async {
      paths.add(uri.path);
      return Res(uri.path);
    });
    await Future<void>.delayed(Duration.zero);
    expect(paths, ['/first']);

    firstNavigation.complete(const Res('/first'));
    expect((await first).data, '/first');
    expect((await second).data, '/second');
    expect(paths, ['/first', '/second']);
    queue.close();
  });

  test('disabled or replaced source cancels and cannot revive a late response',
      () async {
    final pending = Completer<Res<String>>();
    late CancelToken request;
    var calls = 0;
    final network = HanimeNetwork(loader: (_, token) {
      calls++;
      request = token;
      return pending.future;
    });
    final result = network.getList(1);
    appdata.appSettings.setComicSourceEnabled(hanimeKey, false);
    hanime.invalidateRequests();
    expect(request.isCancelled, isTrue);
    appdata.appSettings.setComicSourceEnabled(hanimeKey, true);
    pending.complete(Res(_list()));
    expect((await result).error, isTrue);
    expect((await network.getList(1)).error, isTrue);
    expect(calls, 1);
    ComicSource.sources = [];
    expect(
        (await HanimeNetwork(loader: (_, __) async {
          fail('Disabled source must not fetch');
        }).getList(1))
            .error,
        isTrue);
  });

  test(
      'numeric Hanime IDs play through shared engine and persist independent history',
      () async {
    final history = HistoryManager.create();
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    final network = HanimeNetwork(loader: (_, __) async => Res(_detail()));
    final platform = FakeR34Platform();
    final playback = R34Playback(
        id: '42',
        network: network,
        platform: platform,
        initialPosition: const Duration(seconds: 12),
        relayFactory: (target) =>
            R34StreamRelay.start(target, userAgent: 'Fixture'));
    final video = HanimeParser.video(_detail(), '42');
    final store = hanimeWatchStore;
    final session = R34ViewingSession(video, store, history);
    try {
      await history
          .addBrowsingHistory(History.fromModel(model: video, ep: 0, page: 0));
      await playback.load();
      expect(playback.value.isInitialized, isTrue);
      expect(playback.value.isPlaying, isTrue);
      expect(playback.quality, '1080p');
      expect(playback.value.position.inSeconds, 12);
      expect(Uri.parse(platform.sources.single.uri!).host, '127.0.0.1');
      expect(platform.sources.single.uri!, isNot(contains('private')));
      playback.hasPlayed = true;
      playback.value =
          playback.value.copyWith(position: const Duration(seconds: 20));
      session.observe(playback);
      await session.close();
      expect(history.getPage().single.target, 'hanime:42');
      expect(history.getPage(browsing: true).single.type.name, 'Hanime');
      final reopened = R34WatchStore(store.path,
          validateId: isHanimeId, identity: (id) => id);
      expect((await reopened.read('42'))!.position.inSeconds, 20);
      expect(
          await R34WatchStore('${root.path}/rule34video_playback.json')
              .read('42/fixture'),
          isNull);
      expect(
          await io.File(store.path).readAsString(), isNot(contains('token')));
    } finally {
      await playback.close();
      playback.dispose();
      await session.close();
      await DataMaintenance.waitForIdle();
      history.close();
    }
  });

  testWidgets('detail uses shared comic layout and disables missing streams',
      (tester) async {
    final requests = <Uri>[];
    final network = HanimeNetwork(loader: (uri, _) async {
      requests.add(uri);
      return Res(uri.path == '/watch'
          ? _detail(streams: false).replaceAll(RegExp(r'<img[^>]*>'), '')
          : _list().replaceAll(RegExp(r'<img[^>]*>'), ''));
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: HanimeVideoPage(id: '42', network: network)));
    await tester.pumpAndSettle();
    expect(find.text('Test video'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Tag(42)'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Tag(42)'), findsOneWidget);
    expect(find.byTooltip('收藏'), findsOneWidget);
    expect(find.byType(VideoDetailShellPage<HanimeVideo, HanimeVideoBrief>), findsOneWidget);
    expect(find.byKey(const Key('hanime-download')), findsOneWidget);
    expect(find.byKey(const Key('hanime-appbar-download')), findsOneWidget);
    expect(find.byTooltip('分享'), findsOneWidget);
    final button = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '暂无可用视频源'));
    expect(button.onPressed, isNull);
    await tester.ensureVisible(find.text('Tag(42)'));
    await tester.tap(find.text('Tag(42)'));
    await tester.pumpAndSettle();
    expect(
        requests
            .lastWhere((uri) => uri.path == '/search')
            .queryParametersAll['tags[]'],
        ['Tag']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Hanime keeps one route while playing the ordered next episode',
      (tester) async {
    await tester.runAsync(() async {
      final oldPlatform = VideoPlayerPlatform.instance;
      final oldHistory = HistoryManager.cache;
      final history = HistoryManager.create();
      final platform = FakeR34Platform();
      VideoPlayerPlatform.instance = platform;
      HistoryManager.cache = history;
      final requested = <String>[];
      final nextEpisode = Completer<void>();
      final network = HanimeNetwork(loader: (uri, _) async {
        final id = uri.queryParameters['v'] ?? '42';
        requested.add(id);
        if (id == '43') await nextEpisode.future;
        return Res(_detail()
            .replaceFirst('watch?v=42', 'watch?v=$id')
            .replaceFirst('Test video</h3>', 'Episode $id</h3>')
            .replaceAll(RegExp(r'<img[^>]*>'), ''));
      });
      hanimeDebugDirectStreamForTest = true;
      try {
        await history.init(
            databasePath: '${root.path}/series-history.db',
            importLegacy: false);
        await tester.pumpWidget(
            MaterialApp(home: HanimeVideoPage(id: '42', network: network)));
        await tester.pump();
        await waitFor(() => requested.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        final play = find.widgetWithText(FilledButton, '播放');
        await tester.ensureVisible(play);
        await tester.pump();
        await tester.tap(play);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await waitFor(() => platform.played.isNotEmpty);
        await tester.pump();
        expect(find.byType(R34PlayerPage), findsOneWidget);
        final engine =
            tester.widget<R34PlayerPage>(find.byType(R34PlayerPage)).playback;
        expect(
            tester
                .widget<R34PlayerPage>(find.byType(R34PlayerPage))
                .episodes
                .map((item) => item.id),
            ['42', '43']);
        platform.events[1]!
            .add(VideoEvent(eventType: VideoEventType.completed));
        await waitFor(() => requested.contains('43'));
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        nextEpisode.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        tester.binding.scheduleForcedFrame();
        await tester.pump();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (
            platform.sources.length < 2 && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          // Lifecycle is paused so framesEnabled=false; force a frame so the
          // ListenableBuilder rebuild that creates the next engine runs now.
          tester.binding.scheduleForcedFrame();
          await tester.pump();
        }
        expect(platform.sources, hasLength(2));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        final page = tester.widget<R34PlayerPage>(find.byType(R34PlayerPage));
        expect(page.video.id, '43');
        expect(page.playback, isNot(same(engine)));
        expect(page.playback.value.position, Duration.zero);
        expect(page.playback.value.isPlaying, isFalse,
            reason:
                'an episode finishing its load in background must stay paused');
        expect(platform.played, [1]);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await waitFor(() => platform.played.contains(2));
        expect(platform.disposed, [1]);
        expect(find.byType(R34PlayerPage), findsOneWidget);
        expect((await hanimeWatchStore.read('42'))!.position.inSeconds, 120);
        expect(tester.takeException(), isNull);
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await waitFor(() => platform.disposed.contains(2));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect((await hanimeWatchStore.read('43'))!.position, Duration.zero);
      } finally {
        hanimeDebugDirectStreamForTest = false;
        if (tester.binding.lifecycleState == AppLifecycleState.paused) {
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        }
        if (tester.binding.lifecycleState == AppLifecycleState.hidden) {
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        }
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpWidget(const SizedBox());
        await DataMaintenance.waitForIdle();
        history.close();
        HistoryManager.cache = oldHistory;
        VideoPlayerPlatform.instance = oldPlatform;
      }
    });
  });

  testWidgets('source builders provide video browsing and categories',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      expect(hanime.explorePages.single.overridePageBuilder!(context),
          isA<HanimeBrowsePage>());
      expect(hanime.categoryData!.overridePageBuilder!(context),
          isA<HanimeCategoryPage>());
      expect(hanime.comicPageBuilder!(context, hanimeVideoUrl('42'), null),
          isA<HanimeVideoPage>());
      return const SizedBox();
    })));
  });

  testWidgets('genre navigation is a popup and sends the selected filter',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final requests = <Uri>[];
    final network = HanimeNetwork(loader: (uri, _) async {
      requests.add(uri);
      return Res(_list().replaceAll(RegExp(r'<img[^>]*>'), ''));
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!),
        home: HanimeBrowsePage(network: network)));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byKey(const Key('hanime-navigation-menu')), findsOneWidget);
    expect(find.byType(VideoBrowseShell<HanimeVideoBrief>), findsOneWidget);
    final gridTop = tester.getTopLeft(find.text('First')).dy;
    // A single filter now opens its picker directly from the toolbar.
    expect(find.byKey(const Key('hanime-sort')), findsOneWidget);
    await tester.tap(find.byKey(const Key('hanime-sort')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hanime-sort')), findsOneWidget);
    expect(tester.getTopLeft(find.text('First')).dy, gridTop);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hanime-navigation-menu')));
    await tester.pumpAndSettle();
    final genre = find.descendant(
        of: find.byType(GridView), matching: find.text('Motion Anime'));
    await tester.ensureVisible(genre);
    await tester.tap(genre);
    await tester.pumpAndSettle();
    expect(requests.last.queryParameters['genre'], 'Motion Anime');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hanime navigation scrolls away without a duplicate title',
      (tester) async {
    final network = HanimeNetwork(
        loader: (_, __) async => Res(
            '<main>${List.generate(30, (index) => _card('${index + 1}', 'Video $index')).join().replaceAll(RegExp(r'<img[^>]*>'), '')}</main>'));
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: HanimeBrowsePage(network: network)));
    await tester.pumpAndSettle();
    expect(find.text('Hanime'), findsNothing);
    expect(find.byKey(const Key('hanime-navigation-menu')).hitTestable(),
        findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hanime-navigation-menu')).hitTestable(),
        findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hanime-navigation-menu')).hitTestable(),
        findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '里番').hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite read opens Hanime detail instead of comic chapters',
      (tester) async {
    final observer = _Routes();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        navigatorObservers: [observer],
        home: const Scaffold()));
    final favorite =
        FavoriteItem.fromBaseComic(HanimeParser.video(_detail(), '42').brief);
    expect(favorite.canDownload, isFalse);
    final opening =
        LocalFavoriteTile(favorite, 'Videos', () {}, true).readComic();
    expect(observer.pages, hasLength(1));
    final page =
        observer.pages.single.builder(App.globalContext!) as HanimeVideoPage;
    expect(page.id, '42');
    App.navigatorKey.currentState!.pop();
    await opening;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

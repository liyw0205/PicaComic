import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/built_in/missav.dart' show missav;
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/site.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/network/missav/list_filter.dart';

class _Data extends Appdata {
  int writes = 0;
  @override
  Future<void> updateSettings([bool syncData = true]) async {
    writes++;
  }
}

class _Source extends ComicSource {
  _Source()
      : super.named(
            name: 'MissAV',
            key: 'missav',
            filePath: 'built-in',
            explorePages: missav.explorePages,
            categoryData: missav.categoryData,
            favoriteData: missav.favoriteData);
  @override
  Future<void> saveData() async {}
}

void main() {
  group('MissAV source and markup', () {
    test('parses video cards and pagination from MissAV markup', () {
      const page = '''
        <main>
          <div><a class="thumbnail group" href="/dm26/en/ssis-001/" title="Sample title">
            <img data-src="https://cdn.example/ssis-001.jpg">
            <span class="duration">01:20:00</span>
          </a><a href="/dm26/en/ssis-001/">Sample title</a></div>
          <a href="/dm26/en/new?page=4">4</a>
        </main>
      ''';
      final videos = MissAvParser.videoList(page,
          pageUrl: 'https://missav.ai/dm26/en/new?page=1');
      expect(videos, hasLength(1));
      expect(videos.single.id, 'ssis-001');
      expect(videos.single.title, 'Sample title');
      expect(videos.single.cover, 'https://cdn.example/ssis-001.jpg');
      expect(videos.single.duration, '01:20:00');
      expect(videos.single.url, 'https://missav.ai/dm26/en/ssis-001/');
      expect(
          MissAvParser.lastPage(page,
              pageUrl: 'https://missav.ai/dm26/en/new?page=1'),
          4);
    });

    test('parses dynamic previews separately from the static cover', () {
      const page = '''
        <main><div><a class="thumbnail group" href="/en/ssis-001" title="Sample">
          <img src="https://cdn.example/cover.jpg">
          <video data-src="https://cdn.example/preview.webm" type="video/webm"></video>
        </a></div></main>
      ''';
      final video =
          MissAvParser.videoList(page, pageUrl: 'https://missav.ai/en/new')
              .single;
      expect(video.cover, 'https://cdn.example/cover.jpg');
      expect(video.previewUrl, 'https://cdn.example/preview.webm');
      expect(video.previewMimeType, 'video/webm');

      const invalid = '''
        <main><div><a class="thumbnail group" href="/en/ssis-001" title="Sample">
          <img src="https://cdn.example/cover.jpg">
          <video data-src="javascript:alert(1)"></video>
        </a></div></main>
      ''';
      expect(
          MissAvParser.videoList(invalid, pageUrl: 'https://missav.ai/en/new')
              .single
              .previewUrl,
          isNull);

      const snapshot = '''
        <article data-pica-preview="https://cdn.example/preview.gif"
            data-pica-preview-type="image/gif">
          <div><a class="thumbnail group" href="/cn/ssis-001" title="Sample">
            <img src="https://cdn.example/cover.jpg">
          </a></div>
          <a href="/cn/ssis-001">Sample</a>
        </article>
      ''';
      final restored = MissAvParser.videoList(snapshot).single;
      expect(restored.previewUrl, 'https://cdn.example/preview.gif');
      expect(restored.previewMimeType, 'image/gif');
      final emptySource = page.replaceFirst(
          'data-src="https://cdn.example/preview.webm"',
          'data-src="" src="https://cdn.example/preview.webm"');
      expect(MissAvParser.videoList(emptySource).single.previewUrl,
          'https://cdn.example/preview.webm');
    });

    test('matches the localized recommendation link by video id', () {
      const page = '''
      <article><div class="flex-none mr-4"><div class="thumbnail group">
        <a href="/cn/first-001"><img alt="Original" data-src="/first-001/cover-t.jpg"></a>
        <a href="/cn/first-001">1:23:45</a>
        <a href="/cn/first-001">Badge</a><a href="/cn/first-001"></a>
        <a href="/cn/first-001"></a>
      </div></div>
      <div><a x-text="item.full_title" href="/cn/first-001">FIRST-001 Localized</a>
      <a href="/cn/second-002">Other title</a></div></article>
      <div class="thumbnail group"><a href="/cn/second-002">加载中...</a></div>
      ''';
      final videos = MissAvParser.videoList(page);
      expect(videos.map((v) => (v.id, v.title)), [('first-001', 'FIRST-001 Localized')]);
    });

    test('parses each recommendation thumbnail instead of its shared grid', () {
      const page = '''
        <div class="grid">
          <div class="thumbnail group"><a href="/cn/first-001"><img src="https://cdn.example/first.jpg"></a><div class="my-2">First title</div><time>0:01:02</time></div>
          <div class="thumbnail group"><a href="/cn/second-002"><img src="https://cdn.example/second.jpg"></a><div class="my-2">Second title</div><time>0:02:03</time></div>
        </div>
      ''';
      final videos = MissAvParser.videoList(page,
          pageUrl: 'https://missav.ai/cn/012717-001');
      expect(videos.map((v) => v.id), ['first-001', 'second-002']);
      expect(videos.map((v) => v.title), ['First title', 'Second title']);
    });

    test('keeps recommendation cards while cover URLs are still lazy', () {
      const page = '''
        <main>
          <a class="thumbnail group" href="/cn/first-001" title="First">
            <img src="data:image/gif;base64,placeholder">
            <img data-src="" src="data:image/gif;base64,placeholder"
              data-srcset="https://cdn.example/first-small.jpg 320w, https://cdn.example/first.jpg 720w">
          </a>
          <a class="thumbnail group" href="/cn/second-002" title="Second"></a>
        </main>
      ''';
      final videos = MissAvParser.videoList(page,
          pageUrl: 'https://missav.ai/cn/ssis-001');

      expect(videos.map((video) => video.id), ['first-001', 'second-002']);
      expect(videos.first.cover, 'https://cdn.example/first.jpg');
      expect(videos.last.cover, isEmpty);
    });

    test('recovers a title beside a lazy detail recommendation thumbnail', () {
      const page = '''
        <div class="flex mb-6">
          <div class="flex-none mr-4">
            <div class="thumbnail group">
              <a href="/cn/first-001"><img data-src="https://cdn.example/first.jpg"></a>
              <a href="/cn/first-001"><time>1:23:45</time></a>
            </div>
          </div>
          <div><a href="/cn/first-001">First recommendation title</a></div>
        </div>
      ''';
      final videos = MissAvParser.videoList(page,
          pageUrl: 'https://missav.ai/cn/detail-001');
      expect(videos.single.title, 'First recommendation title');
      expect(videos.single.cover, 'https://cdn.example/first.jpg');
    });

    test('prefers the visible recommendation heading over a thumbnail label',
        () {
      const page = '''
        <article>
          <div class="thumbnail group">
            <a href="/cn/first-001" title="无码影片">
              <img src="https://cdn.example/first.jpg">
            </a>
          </div>
          <h3>Visible recommendation title</h3>
        </article>
      ''';
      final videos = MissAvParser.videoList(page,
          pageUrl: 'https://missav.ai/cn/detail-001');
      expect(videos.single.title, 'Visible recommendation title');
    });

    test('rejects non-video routes and off-site IDs', () {
      expect(MissAvParser.idOf('/dm26/en/genres/drama'), isNull);
      expect(MissAvParser.idOf('https://example.org/ja/ssis-001'), isNull);
      expect(MissAvParser.idOf('/dm26/en/ssis-001/'), 'ssis-001');
      expect(
          missav.idMatcher!.hasMatch('https://missav.ai/cn/chinese-subtitle'),
          false);
    });

    test('builds canonical video URLs from slug IDs', () {
      expect(
          MissAvVideoUrl.urlFor('ssis-001'), 'https://missav.ai/cn/ssis-001');
    });

    test('legacy detail paths resolve to safe video IDs', () {
      expect(missAvHistoryVideoId('/dm26/en/ssis-001/'), 'ssis-001');
      expect(missAvHistoryVideoId('https://missav.ai/cn/ssis-001'), 'ssis-001');
      expect(missAvHistoryVideoId('https://other.test/cn/ssis-001'), isNull);
      expect(missAvHistoryVideoId('/dm26/en/genres/drama'), isNull);
    });

    test('normalizes bare and canonical MissAV download targets', () {
      final matcher = RegExp(missav.matchBriefIdReg!);
      expect(matcher.firstMatch('ssis-001')?.group(1), 'ssis-001');
      expect(
          matcher.firstMatch('https://missav.ai/dm26/en/ssis-001/')?.group(1),
          'ssis-001');
      expect(matcher.firstMatch('https://example.org/ssis-001'), isNull);
    });

    test('parses real item ID, relation links and safe detail metadata', () {
      const page = '''
        <meta property="og:title" content="Sample title">
        <meta property="og:image" content="https://cdn.example/cover.jpg">
        <meta property="og:video:duration" content="3600">
        <meta property="og:video:release_date" content="2026-12-01">
        <meta name="description" content="Description">
        <meta name="csrf-token" content="fixture-csrf">
        <div x-data="{ url: '/api/items/opaque-123/view' }"></div>
        <a href="/dm26/en/genres/Creampie">Creampie</a>
        <a href="https://other.example/genres/ignored">Ignored</a>
        <h1>Fallback</h1>
      ''';
      final video =
          MissAvParser.detail(page, 'https://missav.ai/dm26/en/ymym-003');
      expect(video.brief.id, 'ymym-003');
      expect(video.itemId, 'opaque-123');
      expect(video.brief.title, 'Sample title');
      expect(video.brief.cover, 'https://cdn.example/cover.jpg');
      expect(video.releaseDate, '2026-12-01');
      expect(
          video.links.single.url, 'https://missav.ai/dm26/en/genres/Creampie');
      expect(MissAvParser.csrf(page), 'fixture-csrf');
    });

    test('does not display site promotion as the video description', () {
      const page = '''
        <meta property="og:title" content="Sample title">
        <meta name="description" content="免费高清日本 AV 在线观看，无需下载，高速播放没有延迟，超过十万部影片，每日更新，开始播放后不会再有广告，支持任何装置包括手机、电脑及智能电视。免费加入会员后可任意收藏影片供日后观赏。">
      ''';
      final video = MissAvParser.detail(page, 'https://missav.ai/cn/ssis-001');
      expect(video.description, isEmpty);

      const genuine = '''
        <meta property="og:title" content="Sample title">
        <meta name="description" content="A short scene description.">
      ''';
      expect(
          MissAvParser.detail(genuine, 'https://missav.ai/cn/ssis-001')
              .description,
          'A short scene description.');
    });

    test('prefers visible detail information and parses tags', () {
      const page = '''
        <meta property="og:title" content="012717-001 Display title">
        <meta property="og:image" content="https://cdn.example/cover.jpg">
        <meta property="og:video:duration" content="1268">
        <meta property="og:video:release_date" content="2021-12-19">
        <div class="text-secondary"><span>发行日期:</span><time>2017-01-27</time></div>
        <div class="text-secondary"><span>标题:</span><span class="font-medium">マンコ図鑑 ももき希</span></div>
        <a href="/dm1/cn/tags/example">示例标签</a>
      ''';
      final video =
          MissAvParser.detail(page, 'https://missav.ai/dm711/cn/012717-001');
      expect(video.releaseDate, '2017-01-27');
      expect(video.originalTitle, 'マンコ図鑑 ももき希');
      expect(video.brief.duration, '21:08');
      expect(video.links.single.kind, 'tags');
    });

    test('rejects foreign and malformed image metadata', () {
      expect(
          MissAvParser.imageUrl('', pageUrl: 'https://missav.ai/en/ssis-001'),
          isEmpty);
      expect(MissAvParser.imageUrl('javascript:alert(1)'), isEmpty);
      expect(MissAvParser.imageUrl('https://user:pass@cdn.example/a.jpg'),
          isEmpty);
      expect(MissAvParser.siteUrl('https://other.example/en/ssis-001'), isNull);
    });
  });

  test('page language preserves dm routing, encoded names, query and anchors',
      () {
    expect(MissAvSite.localize('/en/playlists', 'cn'), '/cn/playlists');
    expect(MissAvSite.localize('/cn/playlists', 'en'), '/en/playlists');
    expect(
        MissAvSite.localize(
            'https://missav.ai/dm26/en/search/a%2Fb?page=2#list', 'cn'),
        'https://missav.ai/dm26/cn/search/a%2Fb?page=2#list');
    expect(MissAvSite.localize('/api/items/item-123/save', 'cn'),
        '/api/items/item-123/save');
    expect(MissAvSite.localize('/dm26/genres/VR', 'cn'), '/dm26/cn/genres/VR');
    expect(
        MissAvSite.routeKey('/dm26/en/new/'), MissAvSite.routeKey('/cn/new'));
  });

  test('safe first-party anchors are not foreign sites, ports and userinfo are',
      () {
    expect(MissAvParser.siteUrl('https://missav.ai/cn#menu'), isNotNull);
    expect(MissAvParser.siteUrl('https://missav.ai:444/cn'), isNull);
    expect(MissAvParser.siteUrl('https://user@missav.ai/cn'), isNull);
    expect(MissAvParser.idOf('/cn/chinese-subtitle'), isNull);
  });

  test('main-page URL guards do not block CF or media subframes', () {
    bool offSite(String url) => MissAvParser.siteUrl(url) == null;
    final webview = AppWebview(
        initialUrl: 'https://missav.ai/cn',
        mainFrameNavigationOnly: true,
        onNavigation: offSite);
    const challengeFrame = 'https://challenges.cloudflare.com/turnstile/frame';
    expect(webview.blocksNavigation(challengeFrame, isMainFrame: false), false);
    expect(webview.blocksNavigation(challengeFrame, isMainFrame: true), true);
    expect(
        webview.blocksNavigation('https://missav.ai/cn#menu',
            isMainFrame: true),
        false);
    final legacy =
        AppWebview(initialUrl: 'https://missav.ai/cn', onNavigation: offSite);
    expect(legacy.blocksNavigation(challengeFrame, isMainFrame: false), true);
    final sync = RegExp(MissAvParser.browserNavigationPattern());
    expect(sync.hasMatch('https://missav.ai/cn/new?page=2'), isTrue);
    expect(sync.hasMatch('https://missav.ai:443/cdn-cgi/challenge-platform/x'),
        isTrue);
    for (final url in [
      'https://missav.ai.other.test/cn',
      'https://missav.ai@other.test/cn',
      'https://user@missav.ai/cn',
      'https://missav.ai:444/cn',
      'http://missav.ai/cn',
    ]) {
      expect(sync.hasMatch(url), isFalse, reason: url);
    }
  });

  test('detail navigation allows native CF redirects without leaving the video',
      () {
    final sync =
        RegExp(MissAvParser.browserNavigationPattern(videoId: 'ssis-001'));
    for (final url in [
      'https://missav.ai/cn/ssis-001?__cf_chl_tk=challenge',
      'https://missav.ai/dm26/en/ssis-001/#player',
      'https://missav.ai/ssis-001',
      'https://missav.ai/cdn-cgi/challenge-platform/h/g/flow/x',
    ]) {
      expect(sync.hasMatch(url), isTrue, reason: url);
      expect(MissAvParser.blocksVideoNavigation(url, 'ssis-001'), isFalse,
          reason: url);
    }
    for (final url in [
      'https://missav.ai/cn/ssis-002',
      'https://missav.ai/cn/ssis-001/other',
      'https://missav.ai/cn/saved',
      'https://other.test/cdn-cgi/challenge-platform/x',
      'https://user@missav.ai/cn/ssis-001',
      'https://missav.ai:444/cn/ssis-001',
    ]) {
      expect(sync.hasMatch(url), isFalse, reason: url);
      expect(MissAvParser.blocksVideoNavigation(url, 'ssis-001'), isTrue,
          reason: url);
    }
  });

  test('navigation labels are Chinese and preserve first-party hrefs', () {
    final links = MissAvParser.navigation('''
      <a href="/dm26/en/new">Recently updated</a>
      <a href="/dm31/en/release">New releases</a>
      <a href="/cn/chinese-subtitle">Chinese subtitle</a>
      <a href="https://other.example/new">Advertisement</a>
    ''');
    expect(links.map((l) => l.name), ['最近更新', '最新发布', '中文字幕']);
    expect(links.first.url, 'https://missav.ai/dm26/en/new');
  });

  test('only a persistent challenge or foreign document requests intervention',
      () {
    final gate = MissAvDocumentGate();
    expect(gate.inspect({'pending': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'challenge': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'challenge': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'url': 'https://missav.ai/cn'}),
        MissAvDocumentState.ready);
    expect(gate.inspect({'challenge': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'challenge': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'challenge': true}), MissAvDocumentState.challenge);
    expect(gate.inspect({'foreign': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'foreign': true}), MissAvDocumentState.pending);
    expect(gate.inspect({'foreign': true}), MissAvDocumentState.foreign);
  });

  test('upgrade registers MissAV pages once without undoing later user choices',
      () async {
    final previous = appdata;
    final data = _Data();
    appdata = data;
    addTearDown(() => appdata = previous);
    final source = _Source();
    await missav.initData!(source);
    expect(data.appSettings.categoryPages.where((k) => k == 'missav'),
        hasLength(1));
    expect(data.appSettings.networkFavorites.where((k) => k == 'missav'),
        hasLength(1));
    expect(data.writes, 1);
    data.appSettings.categoryPages = ['nhentai'];
    await missav.initData!(source);
    expect(data.appSettings.categoryPages, ['nhentai']);
    expect(data.writes, 1);
    expect(missav.favoriteData!.overridePageBuilder, isNotNull);
    expect(missav.categoryData!.overridePageBuilder, isNotNull);
  });

  group('local filters', () {
    test('duration parser accepts list clocks and numeric metadata seconds',
        () {
      for (final entry in {
        '20:00': 1200,
        '120:00': 7200,
        '02:30:00': 9000,
        ' 1:00:01 ': 3601,
        '1800': 1800
      }.entries) {
        expect(MissAvDurationFilter.durationSeconds(entry.key), entry.value);
      }
      for (final invalid in [
        '',
        '0',
        '00:00',
        '01:60',
        '1:60:00',
        '1:00:00junk',
        '-10',
        '3.2',
        '60 min',
        '9999999'
      ]) {
        expect(MissAvDurationFilter.durationSeconds(invalid), isNull,
            reason: invalid);
      }
    });

    test('duration ranges partition known values and keep unknowns explicit',
        () {
      for (final entry in {
        '1800': MissAvDurationFilter.short,
        '1801': MissAvDurationFilter.medium,
        '3600': MissAvDurationFilter.medium,
        '3601': MissAvDurationFilter.long,
        '7200': MissAvDurationFilter.long,
        '7201': MissAvDurationFilter.extraLong,
        '': MissAvDurationFilter.unknown,
      }.entries) {
        final video = MissAvVideoBrief(
            id: 'ssis-001', title: '', cover: '', duration: entry.key);
        expect(MissAvDurationFilter.all.matches(video), isTrue);
        expect(
            MissAvDurationFilter.values.where((value) =>
                value != MissAvDurationFilter.all && value.matches(video)),
            [entry.value]);
      }
    });

    test('local playback modes partition recorded and unrecorded videos', () {
      for (final played in [false, true]) {
        expect(MissAvPlaybackFilter.all.matches(played), isTrue);
        expect(MissAvPlaybackFilter.played.matches(played), played);
        expect(MissAvPlaybackFilter.unplayed.matches(played), !played);
      }
    });
  });
}

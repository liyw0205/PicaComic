import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/hanime/dio_experiment.dart';
import 'package:pica_comic/network/hanime/browser_session.dart';
import 'package:pica_comic/network/hanime/models.dart';

import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';

String _fixtureCard(String id, String title) => '''
<div class="search-doujin-videos" title="$title">
  <a class="overlay" href="/watch?v=$id"></a>
  <img src="https://media.test/image/icon/card_doujin_background.jpg">
  <img src="https://media.test/$id.jpg">
  <div class="card-mobile-title">$title</div>
  <div class="card-mobile-duration">12:34</div>
  <a class="card-mobile-user" href="/search?query=artist">Artist $id</a>
</div>''';

String _fixtureList() => '''<main>
<div class="home-rows-videos-wrapper">${_fixtureCard('42', 'First')}</div>
<div class="home-rows-videos-wrapper">${_fixtureCard('43', 'Second')}${_fixtureCard('42', 'First')}</div>
<ul class="pagination"><li><a href="?page=3">3</a></li></ul>
</main>''';

String _fixtureDetail({bool streams = true, bool saved = false}) => '''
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
<div id="playlist-scroll">${_fixtureCard('42', 'Test video')}${_fixtureCard('43', 'Episode two')}</div>
<div id="related-tabcontent">${_fixtureCard('43', 'Episode two')}${_fixtureCard('44', 'Related video')}</div>
<input id="save" ${saved ? 'checked' : ''}>
''';

void main() {
  late Appdata previousAppdata;
  late List<String> previousImplicit;

  setUp(() {
    previousAppdata = appdata;
    previousImplicit = List.of(appdata.implicitData);
    appdata = Appdata();
    appdata.settings[hanimeEnabledSettingIndex] = '1';
    HanimeDioExperiment.setEnabled(appdata.implicitData, false);
  });

  tearDown(() {
    appdata = previousAppdata;
    appdata.implicitData = previousImplicit;
  });

  test('toggle is off by default and lives in implicit data', () {
    final implicit = List<String>.from(appdata.implicitData);
    while (implicit.length <= hanimeDioExperimentSettingIndex) {
      implicit.add('0');
    }
    expect(HanimeDioExperiment.enabled(implicit), isFalse);
    HanimeDioExperiment.setEnabled(implicit, true);
    expect(HanimeDioExperiment.enabled(implicit), isTrue);
    HanimeDioExperiment.setEnabled(implicit, false);
    expect(HanimeDioExperiment.enabled(implicit), isFalse);
    expect(implicit[hanimeDioExperimentSettingIndex], '0');
  });

  test('only ordinary GET list/detail reads are eligible', () {
    expect(
      HanimeDioExperiment.shouldTryDio(
          enabled: true,
          browserAvailable: true,
          method: 'GET',
          path: '/'),
      isTrue,
    );
    expect(
      HanimeDioExperiment.shouldTryDio(
          enabled: true,
          browserAvailable: true,
          method: 'GET',
          path: '/watch?v=42'),
      isTrue,
    );
    for (final path in ['/login', '/save', '/subscribe', '/user/42/saves']) {
      expect(
        HanimeDioExperiment.shouldTryDio(
            enabled: true,
            browserAvailable: true,
            method: 'POST',
            path: path),
        isFalse,
        reason: path,
      );
      expect(
        HanimeDioExperiment.shouldTryDio(
            enabled: true,
            browserAvailable: true,
            method: 'GET',
            path: path),
        isFalse,
        reason: path,
      );
    }
    expect(
      HanimeDioExperiment.shouldTryDio(
          enabled: false,
          browserAvailable: true,
          method: 'GET',
          path: '/'),
      isFalse,
    );
    expect(
      HanimeDioExperiment.shouldTryDio(
          enabled: true,
          browserAvailable: false,
          method: 'GET',
          path: '/'),
      isFalse,
    );
  });

  test('fallback reasons and outcomes are coarse', () {
    expect(HanimeDioExperiment.reasonForRes('CloudflareException: https://x'),
        'challenge');
    expect(HanimeDioExperiment.reasonForRes('Login expired'), 'loginExpired');
    expect(HanimeDioExperiment.reasonForRes('Hanime 页面数据异常，请刷新重试'),
        'parse');
    expect(HanimeDioExperiment.reasonForRes('Hanime 页面跳转异常，请重试'),
        'redirect');
  });

  test('switch off uses loader directly; switch on uses Dio then browser fallback',
      () async {
    final source = _ExperimentSource();
    final previousSources = ComicSource.sources;
    ComicSource.sources = [source];
    addTearDown(() => ComicSource.sources = previousSources);
    final sessions = HanimeBrowserSessions();
    var browserCalls = 0;
    sessions.attach(source, HanimeBrowserConnection(
      source: source,
      isCurrent: () => true,
      load: (uri, token) async {
        browserCalls++;
        return Res(uri.path.startsWith('/watch') ? _fixtureDetail() : _fixtureList());
      },
    ));
    var dioCalls = 0;
    final network = HanimeNetwork(
      source: source,
      browserSessions: sessions,
      loader: (uri, token) async {
        dioCalls++;
                if (uri.path == '/watch') {
          return const Res.error('CloudflareException: https://hanime1.me/watch');
        }
        return Res(_fixtureList());
      },
    );
    expect(network.isAvailable, isTrue);
    final baseline = await network.getList(1);
    expect(baseline.errorMessage, isNull);
    expect(dioCalls, 0);
    expect(browserCalls, 1);

    HanimeDioExperiment.setEnabled(appdata.implicitData, true);
    final dioFirst = await network.getList(1);
    expect(dioFirst.error, isFalse);
    expect(dioCalls, 1);
    expect(browserCalls, 1);

    final fallback = await network.getVideo('42', cancelToken: null);
    expect(fallback.error, isFalse);
    expect(dioCalls, 2);
    expect(browserCalls, 2);
    final telemetry =
        SourceNetworkPolicy.instance.bucketTelemetry(hanimeKey).toJson();
    expect((telemetry['byCategoryTransport'] as Map)['detail|dio'], 1);
    expect((telemetry['byCategoryTransport'] as Map)['detail|webview'], 1);
    expect((telemetry['fallbackChains'] as Map)['dio>webview'], 1);
  });

  test('writes never use the experiment path and cancel is respected', () async {
    final source = _ExperimentSource()..data['account'] = '42';
    final previousSources = ComicSource.sources;
    ComicSource.sources = [source];
    addTearDown(() => ComicSource.sources = previousSources);
    final sessions = HanimeBrowserSessions();
    var browserCalls = 0;
    sessions.attach(source, HanimeBrowserConnection(
      source: source,
      isCurrent: () => true,
      load: (uri, token) async {
        browserCalls++;
        return Res(_fixtureDetail(saved: false));
      },
      setSaved: (id, saved, token) async {
        browserCalls++;
        return Res(saved);
      },
      setSubscribed: (videoId, artistId, subscribed, token) async {
        browserCalls++;
        return Res(subscribed);
      },
    ));
    var dioCalls = 0;
    final network = HanimeNetwork(
      source: source,
      browserSessions: sessions,
      loader: (uri, token) async {
        dioCalls++;
        return Res(_fixtureDetail(saved: true));
      },
    );
    HanimeDioExperiment.setEnabled(appdata.implicitData, true);
    expect((await network.setSaved('42', saved: true)).data, isTrue);
    expect(dioCalls, 0);
    expect(browserCalls, greaterThan(0));

    final token = CancelToken();
    token.cancel('Source or account changed');
    final cancelled = await network.getList(1, cancelToken: token);
    expect(cancelled.error, isTrue);
    expect(dioCalls, 0);
  });

  test('source disabled and account session changes invalidate reads', () async {
    final source = _ExperimentSource();
    final previousSources = ComicSource.sources;
    ComicSource.sources = [source];
    addTearDown(() => ComicSource.sources = previousSources);
    final sessions = HanimeBrowserSessions();
    sessions.attach(source, HanimeBrowserConnection(
      source: source,
      isCurrent: () => true,
      load: (uri, token) async => Res(_fixtureList()),
    ));
    final network = HanimeNetwork(
      source: source,
      browserSessions: sessions,
      loader: (uri, token) async => Res(_fixtureList()),
    );
    HanimeDioExperiment.setEnabled(appdata.implicitData, true);
    expect(await network.getList(1), isA<Res>());

    final revision = HanimeNetwork.beginAccountSessionChange();
    expect(revision, isNotNull);
    final during = await network.getList(1);
    expect(during.errorMessage, 'Login state changed');
    HanimeNetwork.endAccountSessionChange(revision!);

    appdata.settings[hanimeEnabledSettingIndex] = '0';
    final disabled = await network.getList(1);
    expect(disabled.errorMessage, '漫画源已关闭或已变更');
  });
}

class _ExperimentSource extends ComicSource {
  _ExperimentSource() : super.named(key: hanimeKey, name: 'Hanime', filePath: 'fixture://hanime', version: '1');
}

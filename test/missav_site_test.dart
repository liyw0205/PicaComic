import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/built_in/missav.dart' show missav;
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/site.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/webview.dart';

class _Data extends Appdata {
  int writes = 0;
  @override
  Future<void> updateSettings([bool syncData = true]) async {
    writes++;
  }
}

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: 'missav', filePath: 'built-in');
  @override
  Future<void> saveData() async {}
}

void main() {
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
}

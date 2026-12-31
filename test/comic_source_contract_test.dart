import 'dart:convert';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/comic_source/built_in/picacg.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_main_network.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_models.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/network/htmanga_network/ht_download_model.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/hitomi/hitomi_comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

class _LastRandom implements math.Random {
  final List<int> bounds = [];

  @override
  int nextInt(int max) {
    bounds.add(max);
    return max - 1;
  }

  @override
  bool nextBool() => throw UnsupportedError('nextBool');

  @override
  double nextDouble() => throw UnsupportedError('nextDouble');
}

class _SinglePassTags extends Iterable<String> {
  _SinglePassTags(this.tags);

  final List<String> tags;
  int reads = 0;

  @override
  Iterator<String> get iterator {
    if (++reads > 1) throw StateError('Tags were read more than once');
    return tags.iterator;
  }
}

class _FixtureComic extends BaseComic {
  const _FixtureComic(this.id, this.title, this.cover);

  @override
  final String id;

  @override
  final String title;

  @override
  final String cover;

  @override
  String get subTitle => '';

  @override
  List<String> get tags => const [];

  @override
  String get description => 'fixture';
}

class _FixtureCachedNetwork extends CachedNetwork {
  _FixtureCachedNetwork(this.responses);

  final Map<String, Map<String, dynamic>> responses;
  final List<Uri> requests = [];

  @override
  Future<CachedNetworkRes<String>> get(String url, BaseOptions options,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      CookieJarSql? cookieJar,
      bool log = true,
      bool http2 = false,
      CancelToken? cancelToken}) async {
    final uri = Uri.parse(url);
    requests.add(uri);
    final response = responses[uri.path];
    if (response == null) throw StateError('Unexpected fixture request: $uri');
    return CachedNetworkRes(jsonEncode(response), 200, url);
  }
}

// These payloads contain only synthetic values. Keep all source error cases
// on the same redacted JSON shape so contract tests never depend on live data.
const _fixtureErrorJson = <String, String>{
  'rate-limited':
      '{"code":"RATE_LIMITED","message":"fixture rate","token":"<redacted>"}',
  'authentication':
      '{"code":"FORBIDDEN","message":"fixture auth","password":"<redacted>"}',
  'timeout': '{"code":"REQUEST_TIMEOUT","message":"fixture timeout"}',
  'cancelled': '{"code":"REQUEST_CANCELLED","message":"fixture cancelled"}',
  'parse': '{"code":"INVALID_JSON","message":"fixture parse"}',
};

Future<Res<ComicInfoData>> _fixtureDetail(String id) async => Res(
      ComicInfoData(
        'Fixture one',
        null,
        'https://fixture.test/cover-1.jpg',
        'fixture details',
        const {
          'tag': ['fixture']
        },
        const {'chapter 1': 'ep-1'},
        const ['https://fixture.test/thumb-1.jpg'],
        null,
        1,
        const [],
        'fixture_source',
        id,
      ),
    );

ComicSource _fixtureSource({
  bool duplicatePage = false,
  Future<Res<ComicInfoData>> Function(String id)? loadComicInfo,
}) {
  return ComicSource.named(
    name: 'Offline fixture',
    key: 'fixture_source',
    filePath: 'test-fixture',
    searchPageData: SearchPageData.named(
      loadPage: (keyword, page, options) async {
        expect(keyword, 'fixture');
        expect(options, const ['all']);
        if (page == 1) {
          return const Res([
            _FixtureComic(
                'comic-1', 'Fixture one', 'https://fixture.test/cover-1.jpg'),
          ], subData: 3);
        }
        if (page == 2) {
          if (duplicatePage) {
            return const Res([
              _FixtureComic(
                  'comic-1', 'Fixture one', 'https://fixture.test/cover-1.jpg'),
            ], subData: 3);
          }
          return const Res([], subData: 3);
        }
        return const Res([], subData: 3);
      },
    ),
    loadComicInfo: loadComicInfo ?? _fixtureDetail,
    loadComicPages: (id, ep) async => const Res([
      'https://fixture.test/image-1.jpg',
      'https://fixture.test/image-2.jpg',
    ]),
  );
}

void main() {
  late Directory htmangaTestRoot;

  setUpAll(() async {
    AppTranslation.translations = const {};
    htmangaTestRoot =
        await Directory.systemTemp.createTemp('pica-htmanga-contract-');
    App.cachePath = htmangaTestRoot.path;
    App.dataPath = htmangaTestRoot.path;
  });

  tearDownAll(() => htmangaTestRoot.delete(recursive: true));

  test('PICACG detail keeps the uploader identity separate from the comic',
      () async {
    final oldData = picacg.data;
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    addTearDown(() {
      picacg.data = oldData;
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
    });
    picacg.data = {'token': 'fixture-token'};
    appdata.settings[8] = '';
    appdata.settings[58] = '0';
    final cachedNetwork = _FixtureCachedNetwork({
      '/comics/comic-1': {
        'data': {
          'comic': {
            '_id': 'comic-1',
            '_creator': {
              '_id': 'uploader-2',
              'name': 'Fixture uploader',
              'exp': 100,
              'level': 2,
              'avatar': null,
            },
            'title': 'Fixture comic',
            'thumb': {
              'fileServer': 'https://fixture.test',
              'path': 'cover.jpg'
            },
            'tags': ['fixture'],
            'categories': ['fixture category'],
            'pagesCount': 2,
            'epsCount': 1,
            'updated_at': '2026-11-19T00:00:00Z',
          },
        },
      },
      '/comics/comic-1/eps': {
        'data': {
          'eps': {
            'pages': 1,
            'docs': [
              {'title': 'Chapter 1'},
            ],
          },
        },
      },
      '/comics/comic-1/recommendation': {
        'data': {'comics': []},
      },
    });
    final network =
        PicacgNetwork.forTesting(cachedNetworkFactory: () => cachedNetwork);

    final result = await network.getComicInfo('comic-1');

    expect(result.success, isTrue, reason: result.errorMessage);
    expect(result.data.id, 'comic-1');
    expect(result.data.creator.id, 'uploader-2');
    expect(result.data.creator.name, 'Fixture uploader');
    expect(result.data.creator.avatarUrl, defaultAvatarUrl);
    expect(result.data.eps, ['Chapter 1']);
    expect(result.data.toJson()['creator']['id'], 'uploader-2');
    expect(cachedNetwork.requests.map((uri) => uri.path), [
      '/comics/comic-1',
      '/comics/comic-1/eps',
      '/comics/comic-1/recommendation',
    ]);
    expect(cachedNetwork.requests[1].queryParameters, {'page': '1'});
  });

  test('random categories bound the sample and include the final legal start',
      () {
    final tags = List.generate(4, (index) => 'tag$index');
    for (final count in [1, 3]) {
      final fixedRandom = _LastRandom();
      final runtimeRandom = _LastRandom();
      final fixed = RandomCategoryPart('tags', tags, count, 'search',
          random: fixedRandom);
      final runtime = RandomCategoryPartWithRuntimeData(
          'tags', () => tags, count, 'search',
          random: runtimeRandom);
      final expected = tags.sublist(tags.length - count);
      expect(fixed.categories, expected);
      expect(runtime.categories, expected);
      expect(fixedRandom.bounds, [tags.length - count + 1]);
      expect(runtimeRandom.bounds, fixedRandom.bounds);
      expect(runtime.categoryParams, isNull);
    }
  });

  test('random categories handle empty, non-positive, and oversized samples',
      () {
    for (final tags in [
      <String>[],
      ['one', 'two']
    ]) {
      for (final count in [-1, 0, tags.length, tags.length + 1]) {
        final random = _LastRandom();
        final fixed =
            RandomCategoryPart('tags', tags, count, 'search', random: random);
        final runtime = RandomCategoryPartWithRuntimeData(
            'tags', () => tags, count, 'search',
            random: random);
        final expected = count <= 0 ? <String>[] : tags;
        expect(fixed.categories, expected);
        expect(runtime.categories, expected);
        expect(random.bounds, isEmpty);
      }
    }
  });

  test('runtime categories read each iterable only once per refresh', () {
    final samples = <_SinglePassTags>[];
    final part = RandomCategoryPartWithRuntimeData('tags', () {
      final tags = _SinglePassTags(['one', 'two', 'three']);
      samples.add(tags);
      return tags;
    }, 2, 'category', random: _LastRandom(), buildParam: (tag) => '/tag/$tag');
    expect(part.categories, ['two', 'three']);
    expect(part.categoryParams, ['/tag/two', '/tag/three']);
    expect(part.categoryParams, ['/tag/two', '/tag/three']);
    expect(samples, hasLength(1));
    expect(part.categories, ['two', 'three']);
    expect(samples, hasLength(2));
    expect(samples.map((sample) => sample.reads), [1, 1]);
  });

  test('runtime parameters keep their label snapshot until the next refresh',
      () {
    var tags = ['one', 'two'];
    var loads = 0;
    final part = RandomCategoryPartWithRuntimeData('tags', () {
      loads++;
      return tags;
    }, 2, 'category', buildParam: (tag) => '/tag/$tag');
    final labels = part.categories;
    tags = ['three', 'four'];
    labels.clear();
    final params = part.categoryParams!;
    expect(params, ['/tag/one', '/tag/two']);
    params.clear();
    expect(part.categoryParams, ['/tag/one', '/tag/two']);
    expect(loads, 1);
    expect(part.categories, ['three', 'four']);
    expect(part.categoryParams, ['/tag/three', '/tag/four']);
    expect(loads, 2);
  });

  test('runtime category refresh replaces the label and parameter snapshot',
      () {
    var tags = ['one', 'two'];
    var loads = 0;
    final part = RandomCategoryPartWithRuntimeData('tags', () {
      loads++;
      return tags;
    }, 2, 'category', buildParam: (tag) => '/tag/$tag');

    expect(part.categories, ['one', 'two']);
    expect(part.categoryParams, ['/tag/one', '/tag/two']);

    tags = ['three', 'four'];
    expect(part.refreshCategories(), ['three', 'four']);
    expect(part.categoryParams, ['/tag/three', '/tag/four']);
    expect(loads, 2);
  });

  test('an empty runtime snapshot does not reload while building parameters',
      () {
    var loads = 0;
    final part = RandomCategoryPartWithRuntimeData('tags', () {
      loads++;
      return [];
    }, 50, 'category', buildParam: (tag) => '/tag/$tag');
    expect(part.categoryParams, isEmpty);
    expect(part.categoryParams, isEmpty);
    expect(loads, 1);
    expect(part.categories, isEmpty);
    expect(part.categoryParams, isEmpty);
    expect(loads, 2);
  });

  test('full random samples do not expose the source list to display edits',
      () {
    final tags = ['one', 'two'];
    final part = RandomCategoryPart('tags', tags, 50, 'search');
    part.categories.clear();
    expect(tags, ['one', 'two']);
    expect(part.categories, tags);
  });

  test('Hitomi detail reports its page count from the image files', () {
    const page =
        HitomiComicPage.fromLink('https://hitomi.la/galleries/42.html');
    HitomiComic comicWithFiles(List<HitomiFile> files) => HitomiComic(
          '42',
          'Fixture',
          [],
          '',
          [],
          '',
          [],
          [],
          [],
          '',
          files,
          [],
          'cover',
        );
    final logic = StateController.put(
      ComicPageLogic<HitomiComic>()..data = comicWithFiles([]),
      tag: page.tag,
    );
    addTearDown(() {
      logic.controller.dispose();
      StateController.remove<ComicPageLogic<HitomiComic>>(page.tag);
    });

    expect(page.pages, isNull);
    logic.data = comicWithFiles([
      HitomiFile('1.jpg', 'a', false, false, 1, 1, '42'),
      HitomiFile('2.jpg', 'b', false, false, 1, 1, '42'),
    ]);
    expect(page.pages, 2);
  });

  testWidgets('custom comic detail exposes its parsed page count',
      (tester) async {
    late BaseComicPage<ComicInfoData> page;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      page = const ComicPage(sourceKey: 'fixture_source', id: 'fixture')
          .build(context) as BaseComicPage<ComicInfoData>;
      return const SizedBox();
    })));
    final logic = StateController.put(
      ComicPageLogic<ComicInfoData>()
        ..data = const ComicInfoData(
          'Fixture',
          null,
          '',
          null,
          {},
          null,
          null,
          null,
          0,
          null,
          'fixture_source',
          'fixture',
          pages: 14,
        ),
      tag: page.tag,
    );
    addTearDown(() {
      logic.controller.dispose();
      StateController.remove<ComicPageLogic<ComicInfoData>>(page.tag);
    });

    expect(page.pages, 14);
    await tester.pumpWidget(const SizedBox());
  });

  test('Hitomi and Htmanga parsers accept current source URL variants', () {
    final gallery = HiNetwork.decodeGalleryJson('''
      var galleryinfo = {"title":"fixture","type":"manga",
        "language":"chinese","galleryurl":"/galleries/42.html",
        "tags":[{"tag":"female:fixture","female":"1","url":"/tag/fixture.html"}],
        "artists":null};
    ''');
    final brief = HiNetwork.briefFromGalleryJson('42', gallery);
    expect(brief.title, 'fixture');
    expect(brief.link, 'https://hitomi.la/galleries/42.html');
    expect(brief.tags, ['female:fixture ♀']);
    expect(brief.tagList.single.link, 'https://hitomi.la/tag/fixture.html');
    expect(brief.subTitle, 'N/A');
    for (final target in [
      'https://hitomi.la/galleries/42.html',
      'https://hitomi.la/reader/42.html?from=app#page=3',
      'https://hitomi.la/doujinshi/title-42.html',
      '42',
    ]) {
      expect(hitomiGalleryIdFromTarget(target), '42');
      expect(
          canonicalHitomiTarget(target), 'https://hitomi.la/galleries/42.html');
    }
    expect(
      FavoriteItem.fromHitomi(HitomiComicBrief(
        'fixture',
        'manga',
        'chinese',
        const [],
        '',
        'N/A',
        'https://hitomi.la/reader/42.html?from=app',
        'https://fixture.test/cover.jpg',
      )).target,
      'https://hitomi.la/galleries/42.html',
    );
    expect(
      HitomiFile('01.webp', 'hash', false, true, 1, 1, '42').preferredExtension,
      'avif',
    );

    expect(
      HtmangaNetwork.resolveUrl('//img.fixture.test/cover.jpg',
          base: 'https://www.wnacg.com'),
      'https://img.fixture.test/cover.jpg',
    );
    expect(
      HtmangaNetwork.resolveUrl('https://img.fixture.test/cover.jpg',
          base: 'https://www.wnacg.com'),
      'https://img.fixture.test/cover.jpg',
    );
    // URLs embedded in JavaScript string literals arrive with escaped
    // slashes; left untouched they became `https:////host/path` and the cover
    // request failed before it was even sent.
    expect(
      HtmangaNetwork.resolveUrl(r'\/\/img.fixture.test\/cover.jpg',
          base: 'https://www.wnacg.com'),
      'https://img.fixture.test/cover.jpg',
    );
    expect(
      HtmangaNetwork.resolveUrl('"//img.fixture.test/cover.jpg"',
          base: 'https://www.wnacg.com'),
      'https://img.fixture.test/cover.jpg',
    );
    expect(
      HtmangaNetwork.detailUrls('405320', base: 'https://www.wnacg.com/'),
      [
        'https://www.wnacg.com/photos-index-page-1-aid-405320.html',
        'https://www.wnacg.com/photos-index-aid-405320.html',
      ],
    );
    // A 200 response is not sufficient: a WNACG error page can still use
    // the successful transport status and must allow the URL fallback.
    expect(
      HtmangaNetwork.isDetailPage(
          '<div class="userwrap"><h2>fixture detail</h2></div>'),
      isTrue,
    );
    expect(HtmangaNetwork.isDetailPage('<div>fixture error</div>'), isFalse);
    // The favorites selector was switched from <option> to a custom dropdown.
    expect(
      HtmangaNetwork.parseFavoriteFolders('''
        <div class="af-cs-list" id="afCsList">
          <div class="af-cs-item af-placeholder" data-val="">
            請選擇收藏分類
          </div>
          <div class="af-cs-item" data-val="2402524">测试夹2</div>
          <div class="af-cs-item" data-val="2400999">My Shelf</div>
        </div>
      '''),
      {'2402524': '测试夹2', '2400999': 'My Shelf'},
    );
    expect(
      HtmangaNetwork.parseFavoriteFolders('''
        <select><option value="">请选择</option>
        <option value="7">Legacy</option></select>
      '''),
      {'7': 'Legacy'},
    );
    expect(HtmangaNetwork.parseFavoriteFolders(''), isEmpty);
    for (final info in [
      '2026-01-01, 12頁',
      '12页，2026-01-01',
      '2026-01-01, 12',
      '章節：6 話，2026-09-25',
    ]) {
      expect(HtmangaNetwork.parsePages(info), info.contains('6 話') ? 6 : 12);
      expect(HtmangaNetwork.parseTime(info),
          info.contains('6 話') ? '2026-09-25' : '2026-01-01');
    }

    const seriesHtml = '''
      <div id="sr_pub">
        <a class="tagshow" data-chid="218635"
          href="/photos-slide-aid-218635-sid-405320.html"
          title="第1話 29P">第1話 第一章</a>
        <a class="tagshow" data-chid="268347"
          href="/photos-slide-aid-268347-sid-405320.html">第2話 第二章</a>
      </div>
    ''';
    expect(HtmangaNetwork.parseChapterLinks(seriesHtml), {
      '218635': '第1話 第一章',
      '268347': '第2話 第二章',
    });
    expect(
        HtmangaNetwork.parseChapterLinks('<div>single gallery</div>'), isNull);

    // Favorites folder page: the current mobile markup uses div.itemBox.
    const favoriteFolderHtml = '''
      <div id="subscribeBox">
        <div class="itemBox">
          <div class="itemImg">
            <a href="/photos-index-aid-421682.html" title="Mobile fixture"><img
              src="//t4.qy0.ru/data/t/x.webp"></a>
          </div>
          <div class="itemTxt">
            <div class="title">
              <p class="subname"><a href="/photos-index-aid-421682.html"
                title="Mobile fixture">Mobile fixture</a></p>
            </div>
            <p class="To_p">書架分類：<a href="/users-users_fav-c-1.html">测试夹2</a></p>
            <p class="To_p">創建時間：<span class="fred">2026-12-31 16:26:42</span></p>
            <a class="PubBtn can" href="javascript:void(0)"
              onclick="Mui.box.show('/users-fav_del-id-86651692.html')">取消收藏</a>
          </div>
        </div>
      </div>
      <div class="block-pagination"><div class="page">
        <span class="thispage">1</span> <a href="?page=2">2</a>
      </div></div>
    ''';
    // Mobile list markup: ul.col_2 > li cards with 張圖片 page label.
    const mobileListHtml = '''
      <ul class="col_2" id="classify_container">
        <li class="cate-12">
          <a class="ImgA" href="/photos-index-aid-421689.html">
            <img src="//t4.qy0.ru/data/t/x.webp'"></a>
          <a class="txtA">[作者] 移动版fixture</a>
          <span class="info">16張圖片， 創建於2026-12-31</span>
        </li>
        <li class="cate-12">
          <a class="ImgA" href="/photos-index-aid-421687.html">
            <img src="//t4.qy0.ru/data/t/y.webp"></a>
          <a class="txtA">[作者] 另一部</a>
          <span class="info">26張圖片， 創建於2026-12-30</span>
        </li>
      </ul>
      <div class="block-pagination"><div class="page">
        <span class="thispage">1</span>
        <a href="/albums-index-page-2.html">2</a>
        <a href="/albums-index-page-15793.html">15793</a>
      </div></div>
    ''';
    expect(HtmangaNetwork.parseCardInfo('16張圖片， 創建於2026-12-31'),
        (pages: 16, time: '2026-12-31'));
    expect(HtmangaNetwork.parseCardInfo('2026-01-01, 12頁'),
        (pages: 12, time: '2026-01-01'));
    expect(HtmangaNetwork.favoriteFolderPages(mobileListHtml, 1), 15793);

    final folderComics =
        HtmangaNetwork.parseFavoriteFolderComics(favoriteFolderHtml);
    expect(folderComics, hasLength(1));
    expect(folderComics.single.id, '421682');
    expect(folderComics.single.title, 'Mobile fixture');
    expect(folderComics.single.cover, 'https://t4.qy0.ru/data/t/x.webp');
    expect(folderComics.single.time, '2026-12-31 16:26:42');
    expect(folderComics.single.favoriteId, '86651692');
    expect(HtmangaNetwork.favoriteFolderPages(favoriteFolderHtml, 1), 2);
    // Desktop UA markup with renamed wrapper classes still parses by link.
    const redesignedFolderHtml = '''
      <section class="fav-item">
        <div class="fav-cover">
          <a href="/photos-index-page-1-aid-421690.html">
            <img data-original="//t4.qy0.ru/data/t/z.webp"></a>
        </div>
        <div class="fav-body">
          <a class="fav-name" href="/photos-index-page-1-aid-421690.html"
            title="Desktop fixture">Desktop fixture</a>
          <p>創建時間：2026-12-30 10:11:12</p>
          <p>頁數：28</p>
          <a href="javascript:void(0)"
            onclick="Mui.box.show('/users-fav_del-id-999.html')">取消收藏</a>
        </div>
      </section>
      <div class="fav-item">
        <a href="/photos-index-page-1-aid-421690.html">
          <img src="//t4.qy0.ru/data/t/dup.webp"></a>
      </div>
      <aside class="sidebar">
        <a href="/photos-index-aid-777777.html">推荐</a>
      </aside>
    ''';
    final redesigned =
        HtmangaNetwork.parseFavoriteFolderComics(redesignedFolderHtml);
    expect(redesigned, hasLength(1));
    expect(redesigned.single.id, '421690');
    expect(redesigned.single.title, 'Desktop fixture');
    expect(redesigned.single.cover, 'https://t4.qy0.ru/data/t/z.webp');
    expect(redesigned.single.pages, 28);
    expect(redesigned.single.favoriteId, '999');

    // Wrapper without classes and with nested markup keeps the title anchor.
    final unclassed = HtmangaNetwork.parseFavoriteFolderComics('''
      <div>
        <a href="/photos-index-aid-555001.html"><img
          src="//t4.qy0.ru/data/t/u.webp"></a>
        <div><a href="/photos-index-aid-555001.html">Unclassed fixture</a>
          <span>2026-12-29</span></div>
        <a href="javascript:void(0)"
          onclick="Mui.box.show('/users-fav_del-id-4242.html')">取消收藏</a>
      </div>
    ''');
    expect(unclassed, hasLength(1));
    expect(unclassed.single.title, 'Unclassed fixture');
    expect(unclassed.single.favoriteId, '4242');

    expect(
      HtmangaNetwork.parseFavoriteFolderComics(
          '<div class="subscribeBox"><div class="no_conten_txt1">'
          '親，你還沒有收藏哦</div></div>'),
      isEmpty,
    );
    // When the page exposes remove markers, cards without one (sidebar
    // recommendations) are not treated as favorites.
    final mixed = HtmangaNetwork.parseFavoriteFolderComics('''
      <div class="fav-item">
        <a href="/photos-index-aid-900001.html">
          <img src="//t4.qy0.ru/data/t/a.webp"></a>
        <a href="/photos-index-aid-900001.html">Real</a>
        <span>2026-12-28</span>
        <a href="javascript:void(0)"
          onclick="Mui.box.show('/users-fav_del-id-11.html')">取消收藏</a>
      </div>
      <div class="recommend">
        <a href="/photos-index-aid-900002.html">
          <img src="//t4.qy0.ru/data/t/b.webp"></a>
        <a href="/photos-index-aid-900002.html">Recommend</a>
        <span>2026-12-27</span>
      </div>
    ''');
    expect(mixed.map((comic) => comic.id), ['900001']);

    // Real mobile markup keeps the cover inside a JS string, so the attribute
    // value carries escaped slashes; the parsed cover must still be loadable.
    final escaped = HtmangaNetwork.parseFavoriteFolderComics(r'''
      <div class="itemBox">
        <div class="itemImg">
          <a href="/photos-index-aid-421682.html">
            <img src="//t4.qy0.ru/data/t/4216/82/17987042449336515.webp"></a>
        </div>
        <div class="itemTxt">
          <div class="title"><p class="subname"><a
            href="/photos-index-aid-421682.html"> escaped cover</a></p></div>
          <p class="To_p">創建時間：<span class="fred">2026-12-31 10:00:00</span></p>
          <a class="PubBtn can" href="javascript:void(0)"
            onclick="Mui.box.show('/users-fav_del-id-86651692.html')">取消收藏</a>
        </div>
      </div>
    ''');
    expect(escaped.map((comic) => comic.cover),
        ['https://t4.qy0.ru/data/t/4216/82/17987042449336515.webp']);
    expect(Uri.parse(escaped.single.cover).host, 't4.qy0.ru');

    final series = HtComicInfo(
      '405320',
      'https://fixture.test/cover.jpg',
      'fixture series',
      '合集',
      2,
      const {},
      '',
      'uploader',
      '',
      1,
      const [],
      chapters: const {'218635': '第1话 第一章', '268347': '第2话 第二章'},
    );
    final restored = HtComicInfo.fromJson(series.toJson());
    expect(restored.chapters, series.chapters);

    final downloaded = DownloadedHtComic(restored, 12.5);
    expect(downloaded.eps, ['第1话 第一章', '第2话 第二章']);
    expect(downloaded.downloadedEps, [0, 1]);
    downloaded.downloadedEps.remove(0);
    final partial = DownloadedHtComic.fromJson(downloaded.toJson());
    expect(partial.downloadedEps, [1]);
    final downloading =
        DownloadingHtComic(series, null, null, null, 'Ht405320');
    expect(downloading.haveEps, isTrue);

    const singleEpisode = ComicInfoData(
      'single episode',
      null,
      'https://fixture.test/cover.jpg',
      null,
      <String, List<String>>{},
      null,
      null,
      null,
      1,
      null,
      'fixture_source',
      'single-episode',
    );
    expect(singleEpisode.toJson()['chapters'], isNull);
    final restoredSingleEpisode =
        ComicInfoData.fromJson(jsonDecode(jsonEncode(singleEpisode.toJson())));
    expect(restoredSingleEpisode.chapters, isNull);
    final emptyChaptersJson = Map<String, dynamic>.from(singleEpisode.toJson())
      ..['chapters'] = <String, String>{};
    final restoredEmptyChapters = ComicInfoData.fromJson(emptyChaptersJson);
    expect(restoredEmptyChapters.chapters, isNull);

    final emptySeriesJson = Map<String, dynamic>.from(series.toJson())
      ..['chapters'] = <String, String>{};
    final restoredEmptySeries = HtComicInfo.fromJson(emptySeriesJson);
    expect(restoredEmptySeries.chapters, isNull);
    expect(restoredEmptySeries.toJson()['chapters'], isNull);
    final emptyDownloaded = DownloadedHtComic(restoredEmptySeries, 1);
    expect(emptyDownloaded.eps, ['EP 1']);
    expect(emptyDownloaded.downloadedEps, [0]);
    final emptyDownloading =
        DownloadingHtComic(restoredEmptySeries, null, null, null, 'Ht405320');
    expect(emptyDownloading.haveEps, isFalse);

    final legacyDownloaded = CustomDownloadedItem.fromJson({
      'comicSize': null,
      'downloadedEps': <int>[0],
      'chapters': null,
      'id': 'Other-single-episode',
      'name': 'single episode',
      'subTitle': '',
      'tags': <String>[],
      'sourceKey': 'fixture_source',
      'sourceName': 'Fixture source',
      'cover': 'https://fixture.test/cover.jpg',
      'comicId': 'single-episode',
    });
    expect(legacyDownloaded.chapters, isNull);
    final emptyDownloadedSnapshot = CustomDownloadedItem.fromJson({
      ...legacyDownloaded.toJson(),
      'chapters': <String, String>{},
    });
    expect(emptyDownloadedSnapshot.chapters, isNull);
    expect(emptyDownloadedSnapshot.eps, ['EP 1']);
    final emptyDownloadedItem = CustomDownloadedItem(
      1,
      [0],
      <String, String>{},
      'Other-single-episode',
      'single episode',
      '',
      const [],
      'fixture_source',
      'Fixture source',
      'https://fixture.test/cover.jpg',
      'single-episode',
    );
    expect(emptyDownloadedItem.chapters, isNull);
    final emptyReading =
        CustomReadingData('single-episode', 'single episode', null, {});
    expect(emptyReading.hasEp, isFalse);
    expect(emptyReading.buildImageKey(1, 0, 'page.jpg'),
        'single-episodesingle-episodepage.jpg');

    final downloadedSeries = CustomDownloadedItem(
      2,
      [1],
      const {'chapter-1': 'Chapter 1', 'chapter-2': 'Chapter 2'},
      'fixture-comic-1',
      'Fixture comic',
      'Fixture author',
      const [],
      'fixture_source',
      'Fixture source',
      'https://fixture.test/cover.jpg',
      'comic-1',
    )
      ..directory = 'Fixture comic'
      ..time = DateTime(2026, 1, 1);
    final refreshedSeries = refreshCustomDownloadedChapters(
      downloadedSeries,
      const {
        'chapter-1': 'Chapter 1 updated',
        'chapter-2': 'Chapter 2',
        'chapter-3': 'Chapter 3',
      },
    );
    expect(refreshedSeries.downloadedEps, [1]);
    expect(
        refreshedSeries.eps, ['Chapter 1 updated', 'Chapter 2', 'Chapter 3']);
    expect(refreshedSeries.directory, 'Fixture comic');
    expect(refreshedSeries.time, DateTime(2026, 1, 1));
    expect(
      () => refreshCustomDownloadedChapters(
        downloadedSeries,
        const {
          'chapter-new': 'New chapter',
          'chapter-1': 'Chapter 1',
          'chapter-2': 'Chapter 2',
        },
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      () => refreshCustomDownloadedChapters(
        emptyDownloadedItem,
        const {'chapter-1': 'Chapter 1'},
      ),
      throwsA(isA<StateError>()),
    );

    expect(
      HtmangaNetwork.parseImageList(
        r'''document.writeln("var imglist = [{ url: fast_img_host+\"//img.example/data/01.jpg?verify=token&sig=abc\", caption: \"[01]\"}];");''',
      ),
      ['https://img.example/data/01.jpg?verify=token&sig=abc'],
    );
    expect(
      HtmangaNetwork.parseImageList(
        'var imglist = [{url: "//img.example/data/[02].jpg"}];',
      ),
      ['https://img.example/data/[02].jpg'],
    );
    expect(
      HtmangaNetwork.parseImageList('//img.example/data/03.jpg'),
      ['https://img.example/data/03.jpg'],
    );
    expect(
      HtmangaNetwork.firstNonEmptyText(['', '  \n ', '简介：样本内容']),
      '简介：样本内容',
    );
    expect(HtmangaNetwork.firstNonEmptyText(const []), '');
  });

  test('WNACG detail fallback retries a 200 non-detail page', () async {
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paths = <String>[];
    const detailHtml = '''
      <div class="userwrap">
        <h2>Fixture detail</h2>
        <div class="asTB">
          <div class="asTBcell uwthumb">
            <img src="http://fixture.test/cover.jpg">
          </div>
        </div>
        <div class="asTBcell uwconn">
          <label>分类：单行本</label>
          <label>页数：2页</label>
          <p>fixture description</p>
        </div>
        <div class="asTBcell uwuinfo">
          <a><p>fixture uploader</p>
            <img src="http://fixture.test/avatar.jpg">
          </a>
          <p><font>7</font></p>
        </div>
        <div class="pic_box tb">
          <a><img src="http://fixture.test/thumb.jpg"></a>
        </div>
      </div>
    ''';
    final subscription = server.listen((request) async {
      paths.add(request.uri.path);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.html;
      request.response.write(request.uri.path.contains('page-1')
          ? '<div>fixture error</div>'
          : detailHtml);
      await request.response.close();
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
    });

    appdata.settings[31] = 'http://127.0.0.1:${server.port}';
    appdata.settings[8] = '';
    appdata.settings[58] = '0';
    proxyHttpOverrides = null;

    final result = await HtmangaNetwork().getComicInfo('405320');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(paths, [
      '/photos-index-page-1-aid-405320.html',
      '/photos-index-aid-405320.html',
    ]);
    expect(result.data.title, 'Fixture detail');
    expect(result.data.pages, 2);
    expect(result.data.cover, 'http://fixture.test/cover.jpg');
  });

  test('WNACG folder page requests mobile UA and falls back when empty',
      () async {
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final agents = <String>[];
    const mobileHtml = """
      <div class="itemBox">
        <div class="itemImg">
          <a href="/photos-index-aid-410001.html"><img
            src="//t4.qy0.ru/data/t/m.webp"></a>
        </div>
        <div class="itemTxt">
          <div class="title"><p class="subname"><a
            href="/photos-index-aid-410001.html">Mobile</a></p></div>
          <p class="To_p">創建時間：<span class="fred">2026-12-30 10:00:00</span></p>
          <a class="PubBtn can" href="javascript:void(0)"
            onclick="Mui.box.show('/users-fav_del-id-7001.html')">取消收藏</a>
        </div>
      </div>
    """;
    const desktopHtml = """
      <div class="asTB">
        <div class="asTBcell thumb"><div><img
          src="//t4.qy0.ru/data/t/d.webp"></div></div>
        <div class="box_cel u_listcon">
          <p class="l_catg"><a href="/users-users_fav-c-1.html">1</a>
            <span>創建時間：2026-12-29 09:00:00</span></p>
          <p class="l_title"><a href="/photos-index-aid-410002.html">Desktop</a></p>
          <p class="l_detla">頁數：22</p>
          <p class="alopt">操作：<a href="javascript:void(0)"
            onclick="Mui.box.show('/users-fav_del-id-7002.html')">[刪除]</a></p>
        </div>
      </div>
    """;
    final subscription = server.listen((request) async {
      final agent = request.headers.value('user-agent') ?? '';
      agents.add(agent);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.html;
      final folder = RegExp(r'-c-(\d+)\.html').firstMatch(request.uri.path);
      final id = folder?.group(1) ?? '';
      final isMobile = agent.contains('Mobile');
      request.response.write(id == '8'
          ? '<div class="no_conten_txt1">親，你還沒有收藏哦</div>'
          : id == '10'
              ? '<div>您沒有權限，需要登錄！</div>'
              : isMobile
                  ? (id == '9' ? '<div>no cards here</div>' : mobileHtml)
                  : desktopHtml);
      await request.response.close();
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
    });

    appdata.settings[31] = 'http://127.0.0.1:${server.port}';
    appdata.settings[8] = '';
    appdata.settings[58] = '0';
    proxyHttpOverrides = null;

    final mobile = await HtmangaNetwork().getFavoriteFolderComics('7', 1);
    expect(mobile.error, isFalse, reason: mobile.errorMessage);
    expect(mobile.data.map((comic) => comic.id), ['410001']);
    expect(agents.single, HtmangaNetwork.mobileUserAgent);
    expect(agents.single, contains('Mobile'));

    // Empty folder answer is not retried with the desktop UA.
    final empty = await HtmangaNetwork().getFavoriteFolderComics('8', 1);
    expect(empty.error, isFalse, reason: empty.errorMessage);
    expect(empty.data, isEmpty);
    expect(agents.length, 2);

    // A mobile page that yields no cards falls back to the default UA once.
    final desktop = await HtmangaNetwork().getFavoriteFolderComics('9', 1);
    expect(desktop.data.map((comic) => comic.id), ['410002']);
    expect(agents.last, contains('Windows'));

    // A login prompt is reported as an expired session and never retried.
    final beforeLogin = agents.length;
    final login = await HtmangaNetwork().getFavoriteFolderComics('10', 1);
    expect(login.error, isTrue);
    expect(login.errorMessage, contains('未登录'));
    expect(agents.length, beforeLogin + 1);
  });

  test('WNACG empty gallery image lists fail explicitly', () async {
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paths = <String>[];
    final subscription = server.listen((request) async {
      paths.add(request.uri.path);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.html;
      request.response.write('<script>var imglist = [];</script>');
      await request.response.close();
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
    });

    appdata.settings[31] = 'http://127.0.0.1:${server.port}/';
    appdata.settings[8] = '';
    appdata.settings[58] = '0';
    proxyHttpOverrides = null;

    final result = await HtmangaNetwork().getImages('405322');
    expect(result.error, isTrue);
    expect(result.errorMessage, contains('图片列表为空'));
    expect(paths, ['/photos-gallery-aid-405322.html']);
  });

  test('WNACG thumbnails normalize the domain and fallback first page',
      () async {
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paths = <String>[];
    const detailHtml = '''
      <div class="userwrap"><h2>Fixture detail</h2></div>
      <div class="pic_box tb">
        <a><img src="http://fixture.test/thumb.jpg"></a>
      </div>
    ''';
    final subscription = server.listen((request) async {
      paths.add(request.uri.path);
      final missingFirstPage = request.uri.path.contains('405321') &&
          request.uri.path.contains('page-1');
      request.response.statusCode =
          missingFirstPage ? HttpStatus.notFound : HttpStatus.ok;
      request.response.headers.contentType = ContentType.html;
      request.response.write(missingFirstPage
          ? '<div>fixture missing</div>'
          : request.uri.path.contains('page-1')
              ? '<div>fixture error</div>'
              : detailHtml);
      await request.response.close();
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
    });

    appdata.settings[31] = 'http://127.0.0.1:${server.port}/';
    appdata.settings[8] = '';
    appdata.settings[58] = '0';
    proxyHttpOverrides = null;

    final result = await HtmangaNetwork().getThumbnails('405320', 1);
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(paths, [
      '/photos-index-page-1-aid-405320.html',
      '/photos-index-aid-405320.html',
    ]);
    expect(result.data, ['http://fixture.test/thumb.jpg']);

    final pageTwo = await HtmangaNetwork().getThumbnails('405320', 2);
    expect(pageTwo.error, isFalse, reason: pageTwo.errorMessage);
    expect(pageTwo.data, ['http://fixture.test/thumb.jpg']);
    expect(paths, [
      '/photos-index-page-1-aid-405320.html',
      '/photos-index-aid-405320.html',
      '/photos-index-page-2-aid-405320.html',
    ]);

    final missingFirstPage = await HtmangaNetwork().getThumbnails('405321', 1);
    expect(missingFirstPage.error, isFalse,
        reason: missingFirstPage.errorMessage);
    expect(missingFirstPage.data, ['http://fixture.test/thumb.jpg']);
    expect(paths, [
      '/photos-index-page-1-aid-405320.html',
      '/photos-index-aid-405320.html',
      '/photos-index-page-2-aid-405320.html',
      '/photos-index-page-1-aid-405321.html',
      '/photos-index-aid-405321.html',
    ]);
  });

  test('built-in source definitions are valid without opening the network', () {
    final keys = <String>{};
    expect(ComicSource.builtIn.map((source) => source.key).toSet(),
        containsAll(builtInSources));
    for (final source in ComicSource.builtIn) {
      expect(keys.add(source.key), isTrue,
          reason: 'duplicate built-in source key ${source.key}');
      expect(ComicSourceContract.validateDefinition(source), isEmpty,
          reason: source.key);
    }
  });

  test('offline contract accepts a terminal empty page and validates details',
      () async {
    final source = _fixtureSource(
      loadComicInfo: (id) async {
        switch (id) {
          case 'cancelled':
            return Res.error(_fixtureErrorJson['cancelled']!);
          case 'rate-limited':
            return Res.error(_fixtureErrorJson['rate-limited']!);
          case 'authentication':
            return Res.error(_fixtureErrorJson['authentication']!);
          case 'timeout':
            return Res.error(_fixtureErrorJson['timeout']!);
          case 'parse':
            return Res.error(_fixtureErrorJson['parse']!);
          case 'wrapped-parse':
            throw DioException(
              requestOptions: RequestOptions(path: 'https://fixture.test'),
              error: const FormatException('fixture JSON'),
            );
          default:
            return _fixtureDetail(id);
        }
      },
    );
    final report = await ComicSourceContract.verify(
      source: source,
      searchOptions: const ['all'],
      errorCases: [
        ComicSourceContractErrorCase(
          name: 'cancelled',
          operation: () => source.loadComicInfo!('cancelled'),
          expectedKind: SourceNetworkErrorKind.cancelled,
        ),
        ComicSourceContractErrorCase(
          name: 'rate-limited',
          operation: () => source.loadComicInfo!('rate-limited'),
          expectedKind: SourceNetworkErrorKind.rateLimited,
        ),
        ComicSourceContractErrorCase(
          name: 'authentication',
          operation: () => source.loadComicInfo!('authentication'),
          expectedKind: SourceNetworkErrorKind.authentication,
        ),
        ComicSourceContractErrorCase(
          name: 'timeout',
          operation: () => source.loadComicInfo!('timeout'),
          expectedKind: SourceNetworkErrorKind.timeout,
        ),
        ComicSourceContractErrorCase(
          name: 'parse',
          operation: () => source.loadComicInfo!('parse'),
          expectedKind: SourceNetworkErrorKind.parse,
        ),
        ComicSourceContractErrorCase(
          name: 'wrapped-parse',
          operation: () => source.loadComicInfo!('wrapped-parse'),
          expectedKind: SourceNetworkErrorKind.parse,
        ),
      ],
    );

    expect(report.isValid, isTrue,
        reason: report.violations.map((e) => e.toString()).join('\n'));
    expect(report.pagesChecked, [1, 2]);
    expect(report.emptyPages, [2]);
  });

  test('definition rejects metadata that page UIs cannot consume', () {
    final source = ComicSource.named(
      name: 'Invalid fixture',
      key: 'invalid_fixture',
      filePath: 'test-fixture',
      searchPageData: SearchPageData.named(
        searchOptions: [
          SearchOptions.named(
            options: LinkedHashMap<String, String>(),
            label: 'sort',
          ),
        ],
        loadPage: (keyword, page, options) async => const Res([]),
      ),
      categoryData: const CategoryData(
        title: 'Invalid fixture',
        key: 'invalid_fixture',
        categories: [],
        enableRankingPage: true,
      ),
      categoryComicsData: CategoryComicsData.named(
        options: [
          CategoryComicsOptions.named(
            options: LinkedHashMap<String, String>(),
          ),
        ],
        load: (category, param, options, page) async => const Res([]),
      ),
    );

    final codes = ComicSourceContract.validateDefinition(source)
        .map((violation) => violation.code)
        .toSet();
    expect(
        codes,
        containsAll(<String>[
          'empty-search-options',
          'empty-category-options',
          'missing-ranking-loader',
        ]));
    expect(codes, isNot(contains('missing-search-loader')));
  });

  test('definition reports every required ranking and favorite boundary', () {
    final rankingWithoutData = ComicSource.named(
      name: 'Missing category fixture',
      key: 'missing_category_fixture',
      filePath: 'test-fixture',
      categoryData: const CategoryData(
        title: 'Missing category fixture',
        key: 'missing_category_fixture',
        categories: [],
        enableRankingPage: true,
      ),
    );
    final emptyRanking = ComicSource.named(
      name: 'Empty ranking fixture',
      key: 'empty_ranking_fixture',
      filePath: 'test-fixture',
      categoryData: const CategoryData(
        title: 'Empty ranking fixture',
        key: 'empty_ranking_fixture',
        categories: [],
        enableRankingPage: true,
      ),
      categoryComicsData: CategoryComicsData.named(
        load: (category, param, options, page) async => const Res([]),
        rankingData: RankingData.named(
          options: const {},
          load: (option, page) async => const Res([]),
        ),
      ),
    );
    final mismatchedFavorite = ComicSource.named(
      name: 'Mismatched favorite fixture',
      key: 'favorite_fixture',
      filePath: 'test-fixture',
      favoriteData: FavoriteData(
        key: 'other_fixture',
        title: 'Other fixture',
        multiFolder: false,
        loadComic: (page, [folder]) async => const Res([]),
      ),
    );

    expect(
        ComicSourceContract.validateDefinition(rankingWithoutData)
            .map((violation) => violation.code),
        contains('missing-category-comics'));
    expect(
        ComicSourceContract.validateDefinition(emptyRanking)
            .map((violation) => violation.code),
        contains('empty-ranking-options'));
    expect(
        ComicSourceContract.validateDefinition(mismatchedFavorite)
            .map((violation) => violation.code),
        contains('favorite-key-mismatch'));
  });

  test('offline contract reports duplicate pages and invalid image data',
      () async {
    final source = ComicSource.named(
      name: 'Broken fixture',
      key: 'broken_fixture',
      filePath: 'test-fixture',
      searchPageData: SearchPageData.named(
        loadPage: (keyword, page, options) async {
          return const Res([
            _FixtureComic('same', 'same', 'https://fixture.test/cover.jpg'),
          ]);
        },
      ),
      loadComicInfo: (id) async => Res(
        ComicInfoData(
          'Broken',
          null,
          'https://fixture.test/cover.jpg',
          null,
          const {},
          null,
          const ['bad thumbnail\n'],
          null,
          1,
          null,
          'broken_fixture',
          id,
        ),
      ),
      loadComicPages: (id, ep) async => const Res(['not a url\n']),
    );

    final report = await ComicSourceContract.verify(
      source: source,
      maxPages: 2,
    );
    final codes = report.violations.map((violation) => violation.code).toSet();
    expect(codes, contains('duplicate-comic'));
    expect(codes, contains('thumbnail-url-invalid'));
    expect(codes, contains('image-url-invalid'));
  });

  test('oversized custom source is rejected before evaluation', () async {
    final source = 'x' * (ComicSourceParser.maxSourceBytes + 1);
    await expectLater(
      ComicSourceParser().parse(source, 'oversized.js'),
      throwsA(isA<ComicSourceParseException>()),
    );
  });

  test('custom source size gate uses normalized UTF-8 bytes', () {
    final withinLimit = 'x\r\n' * (ComicSourceParser.maxSourceBytes ~/ 2);
    expect(() => ComicSourceParser.validateSourceSize(withinLimit),
        returnsNormally);

    final oversizedAfterNormalization =
        'x' * (ComicSourceParser.maxSourceBytes + 1);
    expect(
      () => ComicSourceParser.validateSourceSize(oversizedAfterNormalization),
      throwsA(isA<ComicSourceParseException>()),
    );
  });

  test('source save recovers after a failed atomic write', () async {
    final source = ComicSource.named(
      name: 'Save fixture',
      key: 'blocked/nested',
      filePath: 'test-fixture',
    );
    final sourceDirectory = Directory('${App.dataPath}/comic_source');
    await sourceDirectory.create(recursive: true);
    final blocked = File('${sourceDirectory.path}/blocked');
    await blocked.writeAsString('not a directory');

    source.data['state'] = 'failed';
    await expectLater(source.saveData(), throwsA(isA<FileSystemException>()));

    await blocked.delete();
    source.data['state'] = 'recovered';
    await source.saveData().timeout(const Duration(seconds: 1));

    final saved = File('${sourceDirectory.path}/blocked/nested.data');
    expect(jsonDecode(await saved.readAsString()), {'state': 'recovered'});
    expect(
      await saved.parent
          .list()
          .where((entry) => entry.path.contains('.tmp'))
          .toList(),
      isEmpty,
    );
  });
}

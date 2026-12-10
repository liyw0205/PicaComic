import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/source_network_policy.dart';

class _Case {
  final String key;
  final String base;
  final int imageCount;
  const _Case(this.key, this.base, this.imageCount);

  bool get w => key == 'wmanhua';
  String detail([String id = '101']) => w ? '/comic/$id.html' : '/book/$id';
  String reader([String ep = '11', String id = '101']) =>
      w ? '/chapter/$id-$ep.html' : '/chapter/$ep';
  String get uuid => '11111111-1111-1111-1111-111111111111';
  String get imageBase =>
      'https://image4.wmanhua.com/mh/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/';
  String get bridge =>
      'https://cover.aabamh.com/covBridge.php?url=https://imgs.34img.cc/manga-cover/202/cover.jpg';
  String get cover => w
      ? '${imageBase}cover.webp'
      : 'https://stcov.aabamh.com/cover/manga-cover/202/cover.jpg';
  String picture(int i) => w
      ? '$imageBase$uuid/${i + 1}.webp'
      : 'https://cfpic.se8manhua.club/imgBridge2024.php?url=https://aimgs.34img.cc/2026/007/202/fixture/$i.jpg';
}

const _cases = [
  _Case('wmanhua', 'https://www.wmanhua.com', 66),
  _Case('abamh', 'https://www.abamhc4.click', 64),
];

class _Adapter implements HttpClientAdapter {
  late _Case spec;
  String mode = 'normal';
  Map<String, dynamic>? recordings;
  final requests = <RequestOptions>[];
  final png = image.encodePng(image.Image(width: 8, height: 12));

  String html(String body) => '<html><body>$body'
      '<script>globalThis.siteScriptExecuted = true; throw new Error("Do not execute");</script>'
      '</body></html>';

  String card(String id, {bool home = false}) {
    final href = mode == 'external-card'
        ? 'https://other.test${spec.detail(id)}'
        : spec.detail(id);
    if (spec.w) {
      return home
          ? '<article class="comic-feature"><a class="comic-feature-cover" href="$href"><img src="${spec.cover}"></a>'
              '<h3><a href="$href">Fixture $id</a></h3></article>'
          : '<a class="book" href="$href"><div class="thumb" style="background-image:url(\'${spec.cover}\')"></div><h3>Fixture $id</h3></a>';
    }
    return '<div class="mh-item"><h2 class="title"><a href="$href">Fixture $id</a></h2>'
        '<p class="mh-cover" data-original="${mode == 'external-cover' ? 'https://other.test/cover.jpg' : spec.bridge}"></p></div>';
  }

  String search(Uri uri) {
    final keyword = uri.queryParameters[spec.w ? 'query' : 'keyword']!;
    final page = int.parse(uri.queryParameters['page'] ?? '1');
    final empty = keyword == 'none';
    final cards = empty
        ? ''
        : '${card(page == 1 ? '101' : '102')}${card(page == 1 ? '101' : '102')}';
    if (!spec.w) {
      return html(
          '<input id="txtKeywords"><div class="box-body"><ul class="mh-list">$cards</ul>'
          '${mode == 'unexpected-pagination' ? '<a href="/search?keyword=$keyword&amp;page=2">Next</a>' : ''}</div>');
    }
    final current = mode == 'wrong-page' ? page + 1 : page;
    final total = empty ? 1 : 3;
    final word = mode == 'wrong-search' ? 'other' : keyword;
    final next =
        '/search?query=$word&amp;page=${mode == 'skip-search' ? page + 2 : page + 1}';
    return html('<div class="filter-title"><h1>搜索结果：$word</h1>'
        '<span>共找到 ${empty ? 0 : mode == 'incomplete-search' ? 3 : 2} 部作品 · 第 $current / $total 页</span></div>'
        '<section class="catalog">$cards</section><nav class="pager">'
        '<input class="pager-input" value="$current" max="$total">'
        '${page < total && mode != 'missing-pagination' ? '<a href="${mode == 'external-pagination' ? 'https://other.test$next' : next}">Next</a>' : ''}</nav>');
  }

  String directory() {
    final id = mode == 'wrong-directory' ? '999' : '101';
    final canonical =
        '${spec.w ? spec.base : 'https://www.abamh.com'}${spec.detail(id)}';
    final next = mode == 'duplicate-chapter' ? '11' : '12';
    final epList = spec.w ? ['13', '12'] : ['11', next];
    final links = mode == 'empty-directory'
        ? ''
        : epList.map((ep) {
            final path =
                spec.reader(ep, mode == 'foreign-chapter' ? '999' : '101');
            final href =
                mode == 'external-chapter' ? 'https://other.test$path' : path;
            final label = spec.w && ep == '12' ? 'Chapter 1' : 'Chapter $ep';
            return '<a href="$href">$label</a>';
          }).join();
    if (spec.w) {
      return html('<link rel="canonical" href="$canonical">'
          '<meta property="og:image" content="${spec.cover}">'
          '<div class="profile-title"><h1>Fixture 101</h1></div><span id="chapterCount">共 3 话</span>'
          '<div id="chaptersList">$links</div>');
    }
    return html(
        '<link rel="canonical" href="$canonical"><div class="banner_detail_form">'
        '<div class="info"><h1>Fixture 101</h1></div><div class="cover"><img data-original="${spec.bridge}"></div></div>'
        '<ul id="detail-list-select">$links</ul>');
  }

  String allChapters() {
    final data = [
      for (final ep in [11, 12, mode == 'duplicate-chapter' ? 11 : 13])
        {
          'id': ep,
          'contentId': mode == 'foreign-chapter' ? 999 : 101,
          'chapterName': ep < 13 ? 'Chapter 1' : 'Chapter 13',
          'chapterNum': mode == 'invalid-count' ? 0 : spec.imageCount,
          'chapterPath': mode == 'invalid-path' ? '../evil' : spec.uuid,
        }
    ];
    if (mode == 'incomplete-directory') data.removeLast();
    if (mode == 'malformed-json') return '{';
    return jsonEncode({
      'code': mode == 'business-error' ? 1 : 0,
      'data': {'chapters': mode == 'empty-directory' ? [] : data}
    });
  }

  String reader(Uri uri) {
    final page = int.parse(uri.queryParameters['page'] ?? '1');
    final id = mode == 'wrong-reader' ? '999' : '101';
    final ep = mode == 'wrong-episode' ? '12' : '11';
    final label = mode == 'wrong-title'
        ? 'Other chapter'
        : spec.w
            ? 'Chapter 1'
            : 'Chapter 11';
    final path = spec.reader(ep, id);
    if (spec.w) {
      final imagePath = mode == 'wrong-image-path'
          ? '22222222-2222-2222-2222-222222222222'
          : spec.uuid;
      final base =
          mode == 'external-image' ? 'https://other.test/' : spec.imageBase;
      final metadata = mode == 'missing-images' || mode == 'locked'
          ? ''
          : '<script>var totalPages = parseInt(\'${mode == 'wrong-count' ? 2 : spec.imageCount}\');'
              'var imgBaseUrl = \'$base\' + (\'$imagePath\' || \'$label\') + \'/\';'
              '${mode == 'ambiguous-script' ? 'var imgBaseUrl = \'other\';' : ''}</script>';
      return html('<link rel="canonical" href="${spec.base}$path">'
          '<h1>$label</h1><div class="mobile-read-top"><a href="${spec.detail(id)}">Fixture 101</a></div>'
          '<div id="comicPages"><img src="/resource/image/loading.svg"></div>$metadata'
          '<a href="${spec.reader('12')}">Next chapter</a>');
    }
    final current = mode == 'wrong-page' ? page + 1 : page;
    final count = page < 5 ? 15 : 4;
    final start = (page - 1) * 15;
    final images = mode == 'missing-images' || mode == 'locked'
        ? ''
        : List.generate(count, (i) {
            final index = mode == 'duplicate-image' ||
                    (mode == 'repeated-page' && page > 1)
                ? 0
                : start + i;
            final src = mode == 'external-image'
                ? 'https://other.test/$index.jpg'
                : spec.picture(index);
            return '<img class="lazy" ${mode == 'missing-image' && i == 3 ? '' : 'data-original="$src"'} src="/placeholder.jpg">';
          }).join();
    final nextEp = mode == 'cross-chapter' ? '12' : '11';
    final nextPage = mode == 'loop-page'
        ? page
        : mode == 'skip-page'
            ? page + 2
            : page + 1;
    final next =
        '${spec.reader(nextEp)}?page=$nextPage&amp;id=${mode == 'wrong-query-id' ? '999' : nextEp}';
    final prev = '${spec.reader()}/?page=${current - 1}&amp;id=11';
    return html(
        '<link rel="canonical" href="https://www.abamh.com$path${page > 1 ? '?page=$current&amp;id=11' : ''}">'
        '<a class="comic-name" href="${spec.detail(id)}">Fixture 101</a><h1 class="title">Fixture 101 $label</h1>'
        '<div class="comiclist">$images</div><div class="fanye">'
        '${page > 1 ? '<a id="prevPage" href="$prev">上一页</a>' : ''}'
        '${mode == 'missing-pagination' ? '' : page < 5 ? '<a id="nextPage" href="${mode == 'external-pagination' ? 'https://other.test$next' : next}">下一页</a>' : '<a>下一页</a>'}'
        '<a href="${spec.reader('12')}">下一章</a></div>');
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (mode == 'offline') throw StateError('No network offline');
    if (recordings != null) {
      expect(options.uri.host, Uri.parse(spec.base).host);
      expect(
          options.headers['Referer'],
          options.method == 'POST'
              ? '${spec.base}${options.uri.path}.html'
              : '${spec.base}/');
      final key = '${options.method} ${options.uri}';
      final body = recordings![key];
      if (body is! String) {
        throw StateError('Unrecorded browser response: $key');
      }
      return ResponseBody.fromString(body, 200);
    }
    expect(
        options.headers['Referer'],
        options.method == 'POST'
            ? '${spec.base}${spec.detail()}'
            : '${spec.base}/');
    if (options.uri.host != Uri.parse(spec.base).host) {
      expect(
          options.uri.host,
          isIn([
            'image4.wmanhua.com',
            'stcov.aabamh.com',
            'cfpic.se8manhua.club'
          ]));
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    if (mode == 'http-error' ||
        (mode == 'middle-error' &&
            options.uri.queryParameters['page'] == '3')) {
      return ResponseBody.fromString('Unavailable', 503);
    }
    if (mode == 'bad-html') {
      return ResponseBody.fromString(html('Blocked'), 200);
    }
    final uri = options.uri;
    String body;
    if (uri.path == '/') {
      body = html(
          '${card('101', home: true)}${card('101', home: true)}${card('102', home: true)}');
    } else if (uri.path == '/search') {
      body = search(uri);
    } else if (uri.path == spec.detail()) {
      body = directory();
    } else if (spec.w && uri.path == '/comic/101' && options.method == 'POST') {
      body = allChapters();
    } else if (uri.path == spec.reader()) {
      body = reader(uri);
    } else {
      throw StateError('Unexpected request: $uri');
    }
    if (mode == 'truncated') body = body.replaceFirst('</html>', '');
    return ResponseBody.fromString(body, 200, headers: {
      'content-type': ['text/html']
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Dio dio;
  late _Adapter adapter;
  late SingleInstanceCookieJar cookieJar;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-migrated-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    await Directory('${root.path}/comic_source').create();
    cookieJar = SingleInstanceCookieJar('${root.path}/cookies.db');
    adapter = _Adapter();
    dio = Dio(BaseOptions(
        responseType: ResponseType.plain, validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    await JsEngine().init(throwOnError: true, dio: dio);
    ImageManager().dio.httpClientAdapter = adapter;
  });

  setUp(() {
    adapter.mode = 'normal';
    adapter.recordings = null;
    adapter.requests.clear();
  });

  tearDownAll(() async {
    ComicSource.sources.clear();
    JsEngine().dispose();
    dio.close(force: true);
    ImageManager.cache?.dio.close(force: true);
    ImageManager.cache = null;
    await CacheManager().clear();
    CacheManager.instance = null;
    cookieJar.dispose();
    SingleInstanceCookieJar.instance = null;
    await root.delete(recursive: true);
  });

  Future<ComicSource> load(_Case spec) async {
    adapter.spec = spec;
    ComicSource.sources.clear();
    JsEngine().runCode(
        'ComicSource.sources = {}; delete globalThis.siteScriptExecuted;');
    final source = await ComicSourceParser().parse(
        await File('test/fixtures/remote_sources/${spec.key}.js')
            .readAsString(),
        'fixture/${spec.key}.js');
    source.data.clear();
    ComicSource.sources.add(source);
    SourceNetworkPolicy.instance.configure(source.key,
        const SourceNetworkConfig(minInterval: Duration.zero, maxRetries: 0));
    return source;
  }

  for (final spec in _cases) {
    group(spec.key, () {
      test('sanitized browser responses reproduce in real QuickJS', () async {
        final source = await load(spec);
        final snapshot = jsonDecode(
            await File('test/fixtures/remote_sources/batch_migrated_live.json')
                .readAsString()) as Map<String, dynamic>;
        adapter.recordings = snapshot['responses'] as Map<String, dynamic>;
        final id = spec.w ? '6186' : '11658';
        final ep = spec.w ? '663092' : '272211';
        final info = await source.loadComicInfo!(id);
        expect(info.success, isTrue, reason: info.errorMessage);
        expect(info.data.title, 'Fixture $id');
        expect(info.data.chapters!.length, spec.w ? 14 : 21);
        expect(info.data.chaptersComplete, isTrue);
        final pages = await source.loadComicPages!(id, ep);
        expect(pages.success, isTrue, reason: pages.errorMessage);
        expect(pages.data.length, spec.imageCount);
        expect(pages.data.toSet().length, spec.imageCount);
        final first = await source.searchPageData!.loadPage!('女', 1, []);
        expect(first.success, isTrue, reason: first.errorMessage);
        expect(first.data.length, spec.w ? 24 : 20);
        final second = await source.searchPageData!.loadPage!('女', 2, []);
        expect(second.success, isTrue, reason: second.errorMessage);
        expect(second.data.length, spec.w ? 24 : 0);
        final empty =
            await source.searchPageData!.loadPage!('codexNoMatch981734', 1, []);
        expect(empty.success, isTrue, reason: empty.errorMessage);
        expect(empty.data, isEmpty);
        final home = await source.explorePages.single.loadMultiPart!();
        expect(home.success, isTrue, reason: home.errorMessage);
        expect(home.data.single.comics.length, spec.w ? 3 : 28);
      });

      test('real QuickJS contract, complete directory, full reader and home',
          () async {
        final source = await load(spec);
        final report = await ComicSourceContract.verify(
            source: source,
            comicId: '101',
            episode: '11',
            searchKeyword: 'fixture',
            maxPages: 2);
        expect(report.isValid, isTrue, reason: report.violations.join('\n'));
        final info = await source.loadComicInfo!('101');
        expect(info.success, isTrue, reason: info.errorMessage);
        expect(info.data.chapters!.keys,
            spec.w ? ['11', '12', '13'] : ['11', '12']);
        expect(info.data.chaptersComplete, isTrue);
        if (spec.w) {
          expect(info.data.chapters!['11'], info.data.chapters!['12']);
        }
        final pages = await source.loadComicPages!('101', '11');
        expect(pages.success, isTrue, reason: pages.errorMessage);
        expect(pages.data,
            [for (var i = 0; i < spec.imageCount; i++) spec.picture(i)]);
        expect(adapter.requests.where((r) => r.uri.path == spec.reader('12')),
            isEmpty);
        if (!spec.w) {
          expect(
              adapter.requests
                  .where((r) => r.uri.path == spec.reader())
                  .last
                  .uri
                  .queryParameters['page'],
              '5');
        }
        final home = await source.explorePages.single.loadMultiPart!();
        expect(home.success, isTrue, reason: home.errorMessage);
        expect(home.data.single.comics.map((c) => c.id), ['101', '102']);
        expect(
            JsEngine().runCode('globalThis.siteScriptExecuted === undefined'),
            isTrue);
        expect(source.account, isNull);
        expect(source.version, '1.0.0');
      });

      test(
          'search pagination, true empty results and no repeated single-page fetch',
          () async {
        final source = await load(spec);
        final first = await source.searchPageData!.loadPage!('fixture', 1, []);
        expect(first.success, isTrue, reason: first.errorMessage);
        expect(first.data.single.id, '101');
        final count = adapter.requests.length;
        final second = await source.searchPageData!.loadPage!('fixture', 2, []);
        expect(second.success, isTrue, reason: second.errorMessage);
        if (spec.w) {
          expect(second.data.single.id, '102');
          expect(second.subData, 3);
          final last = await source.searchPageData!.loadPage!('fixture', 3, []);
          expect(last.subData, 3);
        } else {
          expect(second.data, isEmpty);
          expect(first.subData, 1);
          expect(adapter.requests.length, count);
        }
        final empty = await source.searchPageData!.loadPage!('none', 1, []);
        expect(empty.success, isTrue, reason: empty.errorMessage);
        expect(empty.data, isEmpty);
      });

      for (final mode in [
        'http-error',
        'bad-html',
        'truncated',
        'wrong-directory',
        'duplicate-chapter',
        'external-chapter',
        'empty-directory',
        if (spec.w) ...[
          'foreign-chapter',
          'business-error',
          'malformed-json',
          'invalid-count',
          'invalid-path',
          'incomplete-directory'
        ]
      ]) {
        test('rejects $mode directory', () async {
          final source = await load(spec);
          adapter.mode = mode;
          final info = await source.loadComicInfo!('101');
          expect(info.error, isTrue);
          expect(info.dataOrNull, isNull);
        });
      }

      for (final mode in [
        'http-error',
        'bad-html',
        'truncated',
        'wrong-reader',
        'wrong-episode',
        'wrong-title',
        'missing-images',
        'locked',
        'external-image',
        if (spec.w) ...[
          'wrong-count',
          'wrong-image-path',
          'ambiguous-script'
        ] else ...[
          'middle-error',
          'missing-image',
          'duplicate-image',
          'repeated-page',
          'wrong-page',
          'missing-pagination',
          'cross-chapter',
          'loop-page',
          'skip-page',
          'wrong-query-id',
          'external-pagination'
        ]
      ]) {
        test(
            'rejects $mode reader without partial data or next-chapter requests',
            () async {
          final source = await load(spec);
          await source.loadComicInfo!('101');
          adapter.mode = mode;
          final pages = await source.loadComicPages!('101', '11');
          expect(pages.error, isTrue);
          expect(pages.dataOrNull, isNull);
          expect(
              adapter.requests
                  .every((r) => r.uri.host == Uri.parse(spec.base).host),
              isTrue);
          expect(adapter.requests.where((r) => r.uri.path == spec.reader('12')),
              isEmpty);
        });
      }

      for (final mode in [
        'http-error',
        'bad-html',
        'truncated',
        'external-card',
        if (spec.w) ...[
          'wrong-page',
          'wrong-search',
          'incomplete-search',
          'missing-pagination',
          'external-pagination',
          'skip-search'
        ] else ...[
          'external-cover',
          'unexpected-pagination'
        ]
      ]) {
        test('rejects $mode search', () async {
          final source = await load(spec);
          adapter.mode = mode;
          expect(
              (await source.searchPageData!.loadPage!('fixture', 1, [])).error,
              isTrue);
        });
      }

      test('invalid and unknown IDs never request readers', () async {
        final source = await load(spec);
        expect((await source.loadComicInfo!('../101')).error, isTrue);
        expect((await source.loadComicInfo!('101\n')).error, isTrue);
        expect((await source.loadComicPages!('101', '../11')).error, isTrue);
        expect((await source.loadComicPages!('101', '11\n')).error, isTrue);
        expect(adapter.requests, isEmpty);
        expect((await source.loadComicPages!('101', '999')).error, isTrue);
        expect(adapter.requests.where((r) => r.uri.path == spec.reader('999')),
            isEmpty);
      });

      test('cached paths cannot redirect to foreign hosts', () async {
        final source = await load(spec);
        await source.loadComicInfo!('101');
        final directory = source.data['directory_101'] as Map;
        if (spec.w) {
          ((directory['metadata'] as Map)['11'] as Map)['path'] =
              'https://other.test/reader';
        } else {
          (directory['paths'] as Map)['11'] = 'https://other.test/reader';
        }
        final pages = await source.loadComicPages!('101', '11');
        expect(spec.w ? pages.success : pages.error, isTrue);
        expect(
            adapter.requests
                .every((r) => r.uri.host == Uri.parse(spec.base).host),
            isTrue);
      });

      test(
          'image hooks constrain protocol, host, traversal and bridge inner target',
          () async {
        final source = await load(spec);
        for (final url in [
          'https://other.test/image.jpg',
          spec.picture(0).replaceFirst('https:', 'http:'),
          '${spec.picture(0)}\n',
          spec.picture(0).replaceFirst('/fixture/', '/../'),
          if (!spec.w) ...[
            spec.picture(0).replaceFirst('aimgs.34img.cc', 'other.test'),
            '${spec.picture(0)}&extra=1',
            spec.picture(0).replaceFirst('/fixture/', '/%2e%2e/')
          ]
        ]) {
          if (spec.w && url == spec.picture(0)) continue;
          await expectLater(source.getImageLoadingConfig!(url, '101', '11'),
              throwsA(anything));
        }
        for (final url in [
          'https://other.test/cover.jpg',
          '${spec.cover}\n',
          spec.cover.replaceFirst('https:', 'http:'),
          if (!spec.w) spec.bridge.replaceFirst('imgs.34img.cc', 'other.test')
        ]) {
          expect(
              () => source.getThumbnailLoadingConfig!(url), throwsA(anything));
        }
        if (!spec.w) {
          expect(source.getThumbnailLoadingConfig!(spec.bridge)['url'],
              spec.cover);
        }
        expect(adapter.requests, isEmpty);
      });

      test('thumbnail, image cache, downloaded metadata and offline decode',
          () async {
        final source = await load(spec);
        final info = (await source.loadComicInfo!('101')).data;
        final pages = (await source.loadComicPages!('101', '11')).data;
        final thumb =
            await ImageManager().getCustomThumbnail(info.cover, spec.key).last;
        expect(await thumb.getFile().readAsBytes(), adapter.png);
        final progress = await ImageManager()
            .getCustomImage(pages.first, '101', '11', spec.key)
            .last;
        expect(await progress.getFile().readAsBytes(), adapter.png);
        final saved = CustomDownloadedItem(
            null,
            [0],
            info.chapters,
            '${spec.key}101',
            info.title,
            '',
            [],
            spec.key,
            source.name,
            info.cover,
            '101');
        final restored = CustomDownloadedItem.fromJson(
            jsonDecode(jsonEncode(saved.toJson())) as Map<String, dynamic>);
        expect(restored.sourceKey, spec.key);
        expect(restored.chapters!.keys, info.chapters!.keys);
        expect(restored.downloadedEps, [0]);
        ComicSource.sources.clear();
        adapter.mode = 'offline';
        final count = adapter.requests.length;
        final cached = await ImageManager()
            .getCustomImage(pages.first, '101', '11', spec.key)
            .last;
        final codec = await ui
            .instantiateImageCodec(await cached.getFile().readAsBytes());
        final frame = await codec.getNextFrame();
        expect(frame.image.width, 8);
        expect(frame.image.height, 12);
        frame.image.dispose();
        codec.dispose();
        expect(adapter.requests.length, count);
        expect(ImageManager.haveTask, isFalse);
      });
    });
  }
}

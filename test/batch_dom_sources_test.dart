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

  String get ep => key == 'drmh' ? 'abcdefghijklmnopqrst' : '11';
  String get nextEp => key == 'drmh' ? 'ABCDEFGHIJKLMNOPQRST' : '12';
  String detail([String id = '101']) => switch (key) {
        'kxmanhua' => '/manga/$id',
        'drmh' => '/comics-reading/$id.html',
        'rourou' => '/mangaread/$id.html',
        _ => '/book/$id',
      };
  String reader(String chapter, [String id = '101']) => switch (key) {
        'kxmanhua' => '/manga/$id/detail/$chapter',
        'drmh' => '/comics-reading/$id/$chapter.html',
        'rourou' => '/mangaread/$id/$chapter.html',
        _ => '/chapter/$chapter',
      };
  String picture(int i, [String id = '101', String? chapter]) => switch (key) {
        'kxmanhua' => 'https://img.imh99.top/webtoon/content/202/303/$i.webp',
        'drmh' ||
        'rourou' =>
          'https://p3p.18rouman.vip/manga_pics/202601/$i.jpg',
        _ =>
          'https://www.jjmhw13.one/static/upload/book/$id/${chapter ?? ep}/$i.jpg',
      };
  String cover([String id = '101']) => switch (key) {
        'kxmanhua' => 'https://img.imh99.top/webtoon/cover-image/202_123.webp',
        'drmh' ||
        'rourou' =>
          'https://p3p.18rouman.vip/manga_pics/202601/cover.webp',
        _ => 'https://www.jjmhw13.one/static/upload/book/$id/cover.jpg',
      };
}

const _cases = [
  _Case('kxmanhua', 'https://kxmanhua.com', 64),
  _Case('drmh', 'https://drmh3.com', 113),
  _Case('rourou', 'https://18rouman.org', 260),
  _Case('manxiaosi', 'https://www.jjmh.top', 250),
];

class _Adapter implements HttpClientAdapter {
  late _Case spec;
  String mode = 'normal';
  final requests = <Uri>[];
  final png = image.encodePng(image.Image(width: 8, height: 12));

  String html(String body) => '<html><body>$body'
      '<script>throw new Error("Site scripts must not execute");</script>'
      '</body></html>';

  String card(String id) {
    final path = spec.detail(id);
    final cover = spec.cover(id);
    final href = mode == 'external-card' ? 'https://other.test$path' : path;
    return switch (spec.key) {
      'kxmanhua' => '<div class="product__item">'
          '<div class="product__item__pic" data-setbg="$cover"></div>'
          '<div class="product__item__text"><h6><a href="$href">Fixture $id</a></h6></div></div>',
      'drmh' =>
        '<a class="hl-item-thumb" href="$href" title="Fixture $id" data-original="$cover"></a>',
      'rourou' => '<div class="stui-vodlist__box">'
          '<a class="stui-vodlist__thumb" href="$href" data-original="$cover"></a>'
          '<h4 class="title"><a>Fixture $id</a></h4></div>',
      _ =>
        '<div class="mh-item"><h2 class="title"><a href="$href">Fixture $id</a></h2>'
            '<p class="mh-cover" style="background-image: url($cover)"></p></div>',
    };
  }

  String search(Uri uri) {
    final path = uri.path;
    final keyword = uri.queryParameters['keyword'] ?? path.split('/')[2];
    final page = int.parse(uri.queryParameters['page'] ??
        (spec.key == 'drmh' || spec.key == 'rourou'
            ? path.split('/').last
            : '1'));
    final empty = keyword == 'none';
    final cards = empty
        ? ''
        : '${card(page == 1 ? '101' : '102')}${card(page == 1 ? '101' : '102')}';
    final nextKeyword = mode == 'wrong-search' ? 'other' : keyword;
    final currentPage = mode == 'wrong-page' ? page + 1 : page;
    final next = page < 3 && mode != 'missing-pagination'
        ? switch (spec.key) {
            'kxmanhua' =>
              '/manga/search?keyword=$nextKeyword&amp;page=${page + 1}',
            'drmh' => '/comics-searching/$nextKeyword/page/${page + 1}',
            _ => '/searchmanga/$nextKeyword/page/${page + 1}',
          }
        : '';
    final href =
        mode == 'external-pagination' ? 'https://other.test$next' : next;
    return switch (spec.key) {
      'kxmanhua' => html(
          '<div class="row"><div class="col-lg-12"><h5>共找到${empty ? 0 : 3}个结果</h5></div></div>$cards'
          '${empty ? '' : '<div class="product__pagination"><a class="current-page">$currentPage</a>${next.isEmpty ? '' : '<a href="$href">Next</a>'}</div>'}'),
      'drmh' => html('<div class="hl-rb-title"><h1>搜索结果：$nextKeyword</h1></div>'
          '<div class="hl-rb-total"><em class="hl-total">${empty ? 0 : 3}</em></div>'
          '<div class="hl-page-total">$currentPage / ${empty ? 0 : 3}页</div>$cards'
          '<div class="hl-page-wrap">${empty || next.isEmpty ? '' : '<a href="$href">Next</a>'}</div>'),
      'rourou' => html(
          '<div class="head"><span class="text">肉漫库：搜索结果：$nextKeyword</span></div><ul class="stui-vodlist">$cards</ul>'
          '${empty ? '' : '<ul class="stui-page__item"><li class="active"><a href="#">$currentPage</a></li>${next.isEmpty ? '' : '<li><a href="$href">Next</a></li>'}</ul>'}'),
      _ => html(
          '<section><strong id="counts">${empty ? 0 : mode == 'incomplete-search' ? 2 : 1}</strong>'
          '<ul class="mh-list">$cards</ul></section>'),
    };
  }

  String directory() {
    final id = mode == 'wrong-directory' ? '999' : '101';
    final cover = spec.cover(id);
    final ep = spec.ep;
    final next = mode == 'duplicate-chapter' ? ep : spec.nextEp;
    final links = [ep, next].map((chapter) {
      final label = chapter == ep ? 'Chapter 1' : 'Chapter 2';
      final href = mode == 'external-chapter'
          ? 'https://other.test${spec.reader(chapter, id)}'
          : spec.reader(chapter, id);
      return '<a href="$href" title="$label">${spec.key == 'drmh' ? 'Short' : label}</a>';
    }).toList();
    final chapters = mode == 'empty-directory'
        ? ''
        : (spec.key == 'kxmanhua' ? links.reversed : links).join();
    final canonical =
        '<link rel="canonical" href="${spec.base}${spec.detail(id)}">';
    return switch (spec.key) {
      'kxmanhua' => html(
          '$canonical<div class="anime__details__title"><h3>Fixture 101</h3></div>'
          '<div class="anime__details__pic" data-setbg="$cover"></div><div class="chapter_list">$chapters</div>'),
      'drmh' => html('$canonical<h1 class="hl-dc-title">Fixture 101</h1>'
          '<div class="hl-dc-pic"><span class="hl-item-thumb" data-original="$cover"></span></div>'
          '<ul id="hl-plays-list">$chapters</ul>'),
      'rourou' => html(
          '$canonical<div class="stui-content__detail"><h1 class="title">《Fixture 101》</h1></div>'
          '<div class="stui-content__thumb"><img data-original="$cover"></div>'
          '<ul class="stui-content__playlist">$chapters</ul>'),
      _ => html(
          '<div class="info"><h1>Fixture 101</h1></div><div class="cover"><img src="$cover"></div>'
          '<ul class="detail-list-select">$chapters</ul>'),
    };
  }

  String reader() {
    final id = mode == 'wrong-reader' ? '999' : '101';
    final ep = mode == 'wrong-episode' ? spec.nextEp : spec.ep;
    final chapter = mode == 'wrong-title' ? 'Other chapter' : 'Chapter 1';
    final canonical =
        '<link rel="canonical" href="${spec.base}${spec.reader(ep, id)}">';
    final images = mode == 'empty-images'
        ? ''
        : List.generate(spec.imageCount, (i) {
            final index =
                mode == 'duplicate-image' || (spec.key == 'rourou' && i == 18)
                    ? 14
                    : i;
            final src = mode == 'external-image'
                ? 'https://other.test/$index.jpg'
                : mode == 'placeholder'
                    ? 'data:image/gif;base64,placeholder'
                    : spec.picture(index, id, ep);
            final attr = spec.key == 'kxmanhua' ? 'src' : 'data-original';
            final classes = spec.key == 'drmh' ? 'lazy hl-lazy' : 'lazyload';
            return '<img class="$classes" ${mode == 'missing-image' && i == 5 ? '' : '$attr="$src"'}>';
          }).join();
    final back = '<a href="${spec.detail(id)}">Directory</a>';
    final next =
        '<a href="${spec.reader(spec.nextEp)}">Next chapter must not be followed</a>';
    return switch (spec.key) {
      'kxmanhua' => html(
          '$canonical<meta name="manga-name" content="Fixture 101">'
          '<meta name="chap-title" content="$chapter"><div class="blog__details__content">$images</div>$back$next'),
      'drmh' ||
      'rourou' =>
        html('$canonical<center><h1>《Fixture 101》</h1><h2>$chapter</h2>'
            '<div>$images</div>$back$next</center>'),
      _ => html('<div class="comiclist">$images</div>$back$next'),
    };
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options.uri);
    if (mode == 'offline') throw StateError('No network offline');
    expect(options.headers['Referer'], '${spec.base}/');
    if (options.uri.host != Uri.parse(spec.base).host) {
      expect(options.uri.host,
          isIn(['img.imh99.top', 'p3p.18rouman.vip', 'www.jjmhw13.one']));
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    if (mode == 'http-error') return ResponseBody.fromString('Blocked', 403);
    if (mode == 'bad-html') {
      return ResponseBody.fromString(html('Blocked'), 200);
    }
    final path = options.uri.path;
    String body;
    if (path == '/') {
      body = html('${card('101')}${card('101')}${card('102')}');
    } else if (path.contains('search')) {
      body = search(options.uri);
    } else if (path == spec.detail()) {
      body = directory();
    } else if (path == spec.reader(spec.ep)) {
      body = reader();
    } else {
      throw StateError('Unexpected request: ${options.uri}');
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
    root = await Directory.systemTemp.createTemp('pica-batch-dom-');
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
    JsEngine().runCode('ComicSource.sources = {};');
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
      test('QuickJS contract, full directory, full reader and home', () async {
        final source = await load(spec);
        final report = await ComicSourceContract.verify(
            source: source,
            comicId: '101',
            episode: spec.ep,
            searchKeyword: 'fixture',
            maxPages: 2);
        expect(report.isValid, isTrue, reason: report.violations.join('\n'));
        final info = await source.loadComicInfo!('101');
        expect(info.success, isTrue, reason: info.errorMessage);
        expect(info.data.chapters!.keys, [spec.ep, spec.nextEp]);
        expect(info.data.chapters![spec.ep], 'Chapter 1');
        expect(info.data.chaptersComplete, isTrue);
        expect(source.account, isNull);
        expect(source.version, '1.0.0');
        final pages = await source.loadComicPages!('101', spec.ep);
        expect(pages.success, isTrue, reason: pages.errorMessage);
        expect(pages.data, [
          for (var i = 0; i < spec.imageCount; i++)
            spec.picture(spec.key == 'rourou' && i == 18 ? 14 : i)
        ]);
        expect(adapter.requests.any((u) => u.path == spec.reader(spec.nextEp)),
            isFalse);
        final home = await source.explorePages.single.loadMultiPart!();
        expect(home.success, isTrue, reason: home.errorMessage);
        expect(home.data.single.comics.map((c) => c.id), ['101', '102']);
      });

      test(
          'search pages, duplicate cards, terminal page and real empty results',
          () async {
        final source = await load(spec);
        final first = await source.searchPageData!.loadPage!('fixture', 1, []);
        expect(first.success, isTrue, reason: first.errorMessage);
        expect(first.data.single.id, '101');
        final count = adapter.requests.length;
        final second = await source.searchPageData!.loadPage!('fixture', 2, []);
        expect(second.success, isTrue, reason: second.errorMessage);
        if (spec.key == 'manxiaosi') {
          expect(first.subData, 1);
          expect(second.data, isEmpty);
          expect(adapter.requests.length, count);
        } else {
          expect(second.data.single.id, '102');
          final last = await source.searchPageData!.loadPage!('fixture', 3, []);
          expect(last.subData, 3);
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
        'empty-directory'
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
        'missing-image',
        'empty-images',
        'external-image',
        'placeholder',
        if (spec.key != 'rourou') 'duplicate-image',
        if (spec.key != 'manxiaosi') 'wrong-title'
      ]) {
        test('rejects $mode reader without returning partial data', () async {
          final source = await load(spec);
          await source.loadComicInfo!('101');
          adapter.mode = mode;
          final pages = await source.loadComicPages!('101', spec.ep);
          expect(pages.error, isTrue);
          expect(pages.dataOrNull, isNull);
          expect(
              adapter.requests
                  .every((u) => u.host == Uri.parse(spec.base).host),
              isTrue);
        });
      }

      for (final mode in [
        'http-error',
        'bad-html',
        'truncated',
        'external-card',
        if (spec.key != 'manxiaosi') 'external-pagination',
        if (spec.key != 'manxiaosi') 'wrong-search',
        if (spec.key != 'manxiaosi') 'wrong-page',
        if (spec.key == 'drmh') 'missing-pagination',
        if (spec.key == 'manxiaosi') 'incomplete-search',
      ]) {
        test('rejects $mode search', () async {
          final source = await load(spec);
          adapter.mode = mode;
          expect(
              (await source.searchPageData!.loadPage!('fixture', 1, [])).error,
              isTrue);
        });
      }

      test('unknown and invalid IDs never request a reader', () async {
        final source = await load(spec);
        final unknown = spec.key == 'drmh' ? 'zzzzzzzzzzzzzzzzzzzz' : '999';
        expect((await source.loadComicPages!('101', unknown)).error, isTrue);
        expect(adapter.requests.any((u) => u.path == spec.reader(unknown)),
            isFalse);
        final count = adapter.requests.length;
        expect((await source.loadComicInfo!('../101')).error, isTrue);
        expect((await source.loadComicPages!('101', '../11')).error, isTrue);
        expect(adapter.requests.length, count);
      });

      test('cached chapter paths cannot redirect requests to another domain',
          () async {
        final source = await load(spec);
        await source.loadComicInfo!('101');
        final directory = source.data['directory_101'] as Map;
        (directory['paths'] as Map)[spec.ep] =
            'https://other.test${spec.reader(spec.ep)}';
        final count = adapter.requests.length;
        expect((await source.loadComicPages!('101', spec.ep)).error, isTrue);
        expect(adapter.requests.length, count);
      });

      test(
          'image hooks reject foreign URLs, traversal and mismatched image IDs',
          () async {
        final source = await load(spec);
        final valid = spec.picture(0);
        for (final url in [
          'https://other.test/image.jpg',
          valid.replaceFirst('https:', 'http:'),
          valid.replaceFirst('/0.', '/../0.'),
          '$valid\n',
          valid.replaceFirst('https://', 'https://user@'),
          valid.replaceFirst('https://', 'https://evil.test/'),
        ]) {
          expect(
              () => source.getThumbnailLoadingConfig!(url), throwsA(anything));
          await expectLater(source.getImageLoadingConfig!(url, '101', spec.ep),
              throwsA(anything));
        }
        if (spec.key == 'manxiaosi') {
          for (final url in [
            spec.picture(0, '999'),
            spec.picture(0, '101', '12')
          ]) {
            await expectLater(
                source.getImageLoadingConfig!(url, '101', spec.ep),
                throwsA(anything));
          }
        }
        expect(adapter.requests, isEmpty);
      });

      test('thumbnail, image cache, metadata round trip and offline decoding',
          () async {
        final source = await load(spec);
        final info = (await source.loadComicInfo!('101')).data;
        final urls = (await source.loadComicPages!('101', spec.ep)).data;
        final thumbnail = source.getThumbnailLoadingConfig!(info.cover);
        expect(thumbnail['headers']['Referer'], '${spec.base}/');
        final thumb =
            await ImageManager().getCustomThumbnail(info.cover, spec.key).last;
        expect(await thumb.getFile().readAsBytes(), adapter.png);
        final progress = await ImageManager()
            .getCustomImage(urls.first, '101', spec.ep, spec.key)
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
        expect(restored.chapters!.keys, [spec.ep, spec.nextEp]);
        expect(restored.downloadedEps, [0]);
        ComicSource.sources.clear();
        adapter.mode = 'offline';
        final count = adapter.requests.length;
        final cached = await ImageManager()
            .getCustomImage(urls.first, '101', spec.ep, spec.key)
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

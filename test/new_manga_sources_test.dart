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

class _SourceAdapter implements HttpClientAdapter {
  String mode = 'normal';
  final requests = <Uri>[];
  final png = image.encodePng(image.Image(width: 8, height: 12));

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options.uri);
    if (mode == 'offline') throw StateError('Network must not be used offline');
    if (['image1.tuku.cc', 'cover1.tuku.cc'].contains(options.uri.host)) {
      expect(options.headers['Referer'], 'https://www.tuku.cc/');
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    if (['s2.baozimh.com', 'static-tw.baozimh.com', 'oss.mkzcdn.com']
        .contains(options.uri.host)) {
      expect(options.headers['Referer'], 'https://www.biqumh.com/');
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    if (options.uri.host == 'imgmhc.antbyw.com') {
      expect(options.headers['Referer'], 'https://www.antbyw.com/');
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    if (mode == 'http-error') return ResponseBody.fromString('Blocked', 403);
    if (mode == 'bad-html') {
      return ResponseBody.fromString('<html>Blocked</html>', 200);
    }
    final body = switch (options.uri.host) {
      'www.tuku.cc' => _tuku(options.uri),
      'www.biqumh.com' => _biqumh(options),
      'www.antbyw.com' => _antbyw(options.uri),
      _ => throw StateError('Unexpected request: ${options.uri}'),
    };
    return ResponseBody.fromString(body, 200, headers: {
      'content-type': ['text/html']
    });
  }

  String _biqumh(RequestOptions options) {
    final uri = options.uri;
    if (uri.path == '/') {
      return '<a href="/index.php/comic/fixture"><img alt="Fixture comic" data-src="http://oss.mkzcdn.com/cover.jpg" src="data:image/gif;base64,placeholder"></a>';
    }
    if (uri.path == '/index.php/api/data/comic') {
      expect(options.headers['Referer'], contains('/index.php/search?key='));
      final page = int.parse(uri.queryParameters['page']!);
      return jsonEncode({
        'code': mode == 'business-error' ? -1 : 1,
        'data': page > 2 || uri.queryParameters['key'] == 'none'
            ? []
            : [
                if (mode == 'overlap-page' && page == 2)
                  {
                    'name': 'Alias',
                    'url': '/index.php/comic/fixture',
                    'pic': 'https://static-tw.baozimh.com/cover.jpg'
                  },
                {
                  'name': 'Fixture comic',
                  'url': '/index.php/comic/fixture${page == 1 ? '' : '2'}',
                  'pic': 'https://static-tw.baozimh.com/cover.jpg'
                },
                {
                  'name': 'Fixture comic',
                  'url': '/index.php/comic/fixture${page == 1 ? '' : '2'}',
                  'pic': 'https://static-tw.baozimh.com/cover.jpg'
                }
              ]
      });
    }
    if (uri.path == '/index.php/comic/fixture') {
      final chapters =
          mode == 'duplicate-chapter' ? ['90', '90'] : ['90', '11'];
      return '''
<div class="comic-info-box"><div class="box-back" style="background-image: url('https://static-tw.baozimh.com/cover.jpg')"></div>
<div class="comic-info"><h1 class="comic-name">Fixture comic</h1><div class="au-name">Author</div></div></div>
<span class="comic-intro">Description</span><div class="catalog-list">
${chapters.map((ep) => '<li class="chapter-item"><a href="/index.php/chapter/$ep">Chapter $ep</a>${mode == 'paid' ? '<i class="i-dt-lock"></i>' : ''}</li>').join()}</div>
<a class="start-read" href="/index.php/chapter/90">Duplicate start link</a>''';
    }
    if (uri.path == '/index.php/chapter/11') {
      final id = mode == 'wrong-reader' ? 'other' : 'fixture';
      final count = mode == 'missing-image' ? 19 : 20;
      return '''<a class="back-btn" href="/index.php/comic/$id">Exit</a><span class="comic-a">20</span>
<ul class="comic-list">${List.generate(count, (i) {
        final index = mode == 'wrong-index' && i == 5 ? 8 : i + 1;
        final imageIndex = mode == 'duplicate-image' ? 1 : i + 1;
        final src = mode == 'placeholder'
            ? 'data:image/gif;base64,placeholder'
            : 'https://s2.baozimh.com/$imageIndex.jpg';
        return '<li class="comic-page" data-index="$index"><img src="$src"></li>';
      }).join()}</ul><img src="https://static-tw.baozimh.com/gift.jpg"><a href="/index.php/chapter/90">Next chapter</a>
<script>comic.read(101, ${mode == 'wrong-episode' ? 90 : 11}, ${mode == 'reader-paid' ? 1 : 0}, 0);</script>''';
    }
    throw StateError('Unexpected Biqumh path: $uri');
  }

  String _antbyw(Uri uri) {
    String link(String action, String id, [String? ep, int? page]) =>
        '/plugin.php?id=jameson_manhua&a=$action&kuid=$id'
        '${ep == null ? '' : '&zjid=$ep'}${page == null ? '' : '&page=$page'}';
    if (uri.path == '/' || uri.queryParameters['a'] == 'search') {
      if (uri.queryParameters['keyword'] == 'none') {
        return '<div class="rootcate"><div class="uk-width-expand"><div class="uk-alert-danger">暂无记录</div></div></div>';
      }
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      final id = page == 1 ? '101' : '102';
      return '''<div class="uk-card"><div class="uk-card-media-top"><a href=".${link('bofang', id)}"><img src="https://imgmhc.antbyw.com/cover.jpg"></a></div>
<p><a>Fixture comic</a></p><a href="${link('bofang', id)}">Duplicate read link</a></div><div class="pg"></div>''';
    }
    if (uri.queryParameters['a'] == 'bofang') {
      final id = mode == 'wrong-comic' ? '999' : '101';
      return '''<div class="uk-grid-collapse"><div class="uk-width-medium"><img src="https://imgmhc.antbyw.com/cover.jpg"></div></div>
<ul class="uk-switcher"><li><h3 class="uk-heading-line">Fixture comic</h3><div class="uk-alert">Description</div></li></ul>
<h3 class="uk-alert-warning">Volumes</h3><ul class="uk-switcher"><li><a class="zj-container" href="${link('read', id, '90')}">Volume</a></li></ul>
<h3 class="uk-alert-warning">Episodes</h3><ul class="uk-switcher"><li><a class="zj-container" href="${link('read', id, '12')}">Chapter 2</a><a class="zj-container" href="${link('read', id, '11')}">Chapter 1</a></li></ul>''';
    }
    if (uri.queryParameters['a'] == 'read' &&
        uri.queryParameters['zjid'] == '11') {
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      if (page == 2 && mode == 'page-failure') return '<html>Blocked</html>';
      final first = (page - 1) * 5 + 1;
      final count = page == 11 ? (mode == 'missing-image' ? 3 : 4) : 5;
      final images = List.generate(
          count,
          (i) =>
              'https://imgmhc.antbyw.com/${mode == 'repeat-page' ? i + 1 : first + i}.webp');
      final nextId = mode == 'wrong-next-comic' ? '999' : '101';
      final nextEp = mode == 'next-chapter' ? '12' : '11';
      final nextPage = mode == 'loop-page' ? page : page + 1;
      final next = page < 11 && !(page == 2 && mode == 'missing-next')
          ? '<a class="nxt" href="${mode == 'external-next' ? 'https://other.test' : ''}${link('read', nextId, nextEp, nextPage)}">Next page</a>'
          : '';
      final json = mode == 'invalid-json'
          ? '["https://imgmhc.antbyw.com/1.webp", run()];'
          : '${jsonEncode(images)};';
      return '''<a href="${link('bofang', mode == 'wrong-reader' ? '999' : '101')}">Directory</a>
<span class="uk-badge">本章 ${mode == 'changed-count' && page == 2 ? 55 : 54} 图</span>
<div class="pg"><strong>${mode == 'wrong-current' && page == 2 ? 1 : page}</strong><span title="共 11 页"></span>$next</div>
<a href="${link('read', '101', '12')}">Next chapter must not be followed</a>
<script>let urls = $json throw new Error('Site script must not execute');</script>''';
    }
    throw StateError('Unexpected Antbyw path: $uri');
  }

  String _tuku(Uri uri) {
    if (uri.path == '/' || uri.path == '/search') {
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      return '''
<div class="search-card"><div class="swiper-card-item"><a class="swiper-card-item-img" href="/manga-${100 + page}/"><img data-original="https://cover1.tuku.cc/cover.jpg" src=""></a>
<a class="card-item-title">Fixture comic</a></div>
<div class="page"><a data-index="${page + 1}">Next window</a></div></div>''';
    }
    if (uri.path == '/manga-101/') {
      final id = mode == 'wrong-comic' ? '999' : '101';
      final chapters = List.generate(
              716,
              (i) => '''
<a class="manga-chapter-item" href="/chapter${1000 + i}/"><p class="title-text"><span>Chapter ${i + 1}</span><span>(3p)</span></p></a>''')
          .join();
      return '''
<a class="manga-cover" href="/manga-$id/"><img src="https://cover1.tuku.cc/cover.jpg"></a>
<div class="manga-info-wrap"><h1>Fixture comic</h1><p class="multi-ellipsis">Description</p></div>
<div class="manga-chapter-wrap">$chapters</div>
<script>throw new Error('Site script must not execute');</script>''';
    }
    if (uri.path == '/chapter1000/') {
      final id = mode == 'wrong-reader' ? '999' : '101';
      final count = mode == 'missing-image' ? 2 : 3;
      final images = List.generate(count, (i) {
        final index = mode == 'duplicate-image' ? 1 : i + 1;
        final ep = mode == 'wrong-image' ? '999' : '1000';
        final src = mode == 'placeholder'
            ? ''
            : ' data-original="https://image1.tuku.cc/$index.jpg?cid=$ep&amp;key=signed&amp;type=1"';
        return '<img src="../assets/images/manga-img-default.jpg"$src>';
      }).join();
      return '<a href="/manga-$id/">Exit</a><div class="content">$images</div><a href="/chapter1001/">Next chapter</a>';
    }
    throw StateError('Unexpected Tuku path: $uri');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Dio dio;
  late _SourceAdapter adapter;
  late SingleInstanceCookieJar cookieJar;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-new-manga-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    await Directory('${root.path}/comic_source').create();
    cookieJar = SingleInstanceCookieJar('${root.path}/cookies.db');
    adapter = _SourceAdapter();
    dio = Dio(BaseOptions(
        responseType: ResponseType.plain, validateStatus: (status) => true))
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

  Future<ComicSource> load(String file) async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    final source = await ComicSourceParser().parse(
        await File('test/fixtures/remote_sources/$file').readAsString(),
        'fixture/$file');
    source.data.clear();
    ComicSource.sources.add(source);
    SourceNetworkPolicy.instance.configure(source.key,
        const SourceNetworkConfig(minInterval: Duration.zero, maxRetries: 0));
    return source;
  }

  test('Tuku reads all 716 raw chapters and signed lazy images in QuickJS',
      () async {
    final source = await load('tuku.js');
    final report = await ComicSourceContract.verify(
        source: source,
        comicId: '101',
        episode: '1000',
        searchKeyword: 'fixture',
        maxPages: 2);
    expect(report.isValid, isTrue, reason: report.violations.join('\n'));
    final info = await source.loadComicInfo!('101');
    expect(info.data.chapters, hasLength(716));
    expect(info.data.chapters!.keys.first, '1000');
    expect(info.data.chapters!.keys.last, '1715');
    expect(info.data.chaptersComplete, isTrue);
    final pages = await source.loadComicPages!('101', '1000');
    expect(pages.dataOrNull, [
      for (var i = 1; i <= 3; i++)
        'https://image1.tuku.cc/$i.jpg?cid=1000&key=signed&type=1'
    ]);
    expect(adapter.requests.any((uri) => uri.path == '/chapter1001/'), isFalse);
    final home = await source.explorePages.single.loadMultiPart!();
    expect(home.success, isTrue, reason: home.errorMessage);
    expect(source.account, isNull);
  });

  test('Tuku search keeps unknown page count rather than visible window limit',
      () async {
    final source = await load('tuku.js');
    final page = await source.searchPageData!.loadPage!('fixture', 1, []);
    final next = await source.searchPageData!.loadPage!('fixture', 2, []);
    expect(page.subData, isNull);
    expect(page.data.single.id, '101');
    expect(next.data.single.id, '102');
  });

  for (final mode in [
    'wrong-reader',
    'missing-image',
    'duplicate-image',
    'wrong-image',
    'placeholder'
  ]) {
    test('Tuku rejects $mode without returning partial pages', () async {
      final source = await load('tuku.js');
      await source.loadComicInfo!('101');
      adapter.mode = mode;
      final result = await source.loadComicPages!('101', '1000');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    });
  }

  for (final mode in ['wrong-comic', 'http-error', 'bad-html']) {
    test('Tuku rejects $mode directory', () async {
      final source = await load('tuku.js');
      adapter.mode = mode;
      expect((await source.loadComicInfo!('101')).error, isTrue);
    });
  }

  test('Tuku rejects unknown chapters before requesting a reader', () async {
    final source = await load('tuku.js');
    expect((await source.loadComicPages!('101', '999')).error, isTrue);
    expect(adapter.requests.any((uri) => uri.path == '/chapter999/'), isFalse);
  });

  test('Tuku images survive disk cache and downloaded metadata round trips',
      () async {
    final source = await load('tuku.js');
    final info = (await source.loadComicInfo!('101')).data;
    final urls = (await source.loadComicPages!('101', '1000')).data;
    final progress = await ImageManager()
        .getCustomImage(urls.first, '101', '1000', source.key)
        .last;
    expect(await progress.getFile().readAsBytes(), adapter.png);
    final downloaded = CustomDownloadedItem(null, [0], info.chapters, 'tuku101',
        info.title, '', [], source.key, source.name, info.cover, '101');
    final restored = CustomDownloadedItem.fromJson(
        jsonDecode(jsonEncode(downloaded.toJson())) as Map<String, dynamic>);
    expect(restored.chapters!.keys.first, '1000');
    expect(restored.sourceKey, 'tuku');
    expect(restored.downloadedEps, [0]);
    ComicSource.sources.clear();
    adapter.mode = 'offline';
    final requestCount = adapter.requests.length;
    final cached = await ImageManager()
        .getCustomImage(urls.first, '101', '1000', source.key)
        .last;
    final codec =
        await ui.instantiateImageCodec(await cached.getFile().readAsBytes());
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 8);
    expect(frame.image.height, 12);
    frame.image.dispose();
    codec.dispose();
    expect(adapter.requests.length, requestCount);
    expect(ImageManager.haveTask, isFalse);
  });

  test('Biqumh uses paged API and reverses only the real catalog in QuickJS',
      () async {
    final source = await load('biqumh.js');
    final report = await ComicSourceContract.verify(
        source: source,
        comicId: 'fixture',
        episode: '11',
        searchKeyword: 'fixture',
        maxPages: 2);
    expect(report.isValid, isTrue, reason: report.violations.join('\n'));
    final info = (await source.loadComicInfo!('fixture')).data;
    expect(info.chapters!.keys, ['11', '90']);
    expect(info.cover, 'https://static-tw.baozimh.com/cover.jpg');
    expect(info.chaptersComplete, isTrue);
    final pages = await source.loadComicPages!('fixture', '11');
    expect(pages.dataOrNull,
        [for (var i = 1; i <= 20; i++) 'https://s2.baozimh.com/$i.jpg']);
    expect(adapter.requests.any((uri) => uri.path == '/index.php/chapter/90'),
        isFalse);
    final home = await source.explorePages.single.loadMultiPart!();
    expect(home.success, isTrue, reason: home.errorMessage);
    expect(source.account, isNull);
    final search = await source.searchPageData!.loadPage!('fixture', 1, []);
    final next = await source.searchPageData!.loadPage!('fixture', 2, []);
    expect(search.data, hasLength(1));
    expect(next.data.single.id, 'fixture2');
    final empty = await source.searchPageData!.loadPage!('none', 1, []);
    expect(empty.success, isTrue);
    expect(empty.data, isEmpty);
  });

  for (final mode in [
    'wrong-reader',
    'wrong-episode',
    'reader-paid',
    'missing-image',
    'wrong-index',
    'duplicate-image',
    'placeholder'
  ]) {
    test('Biqumh rejects $mode without returning partial pages', () async {
      final source = await load('biqumh.js');
      await source.loadComicInfo!('fixture');
      adapter.mode = mode;
      final result = await source.loadComicPages!('fixture', '11');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    });
  }

  test('Biqumh rejects paid, unknown and duplicate chapters', () async {
    final source = await load('biqumh.js');
    adapter.mode = 'duplicate-chapter';
    expect((await source.loadComicInfo!('fixture')).error, isTrue);
    adapter.mode = 'paid';
    expect((await source.loadComicPages!('fixture', '11')).error, isTrue);
    expect((await source.loadComicPages!('fixture', '999')).error, isTrue);
    expect(adapter.requests.any((uri) => uri.path == '/index.php/chapter/11'),
        isFalse);
    adapter.mode = 'business-error';
    expect((await source.searchPageData!.loadPage!('fixture', 1, [])).error,
        isTrue);
  });

  test('Biqumh deduplicates aliases across sequential search pages', () async {
    final source = await load('biqumh.js');
    adapter.mode = 'overlap-page';
    await source.searchPageData!.loadPage!('fixture', 1, []);
    final page = await source.searchPageData!.loadPage!('fixture', 2, []);
    expect(page.data.map((c) => c.id), ['fixture2']);
    final retry = await source.searchPageData!.loadPage!('fixture', 1, []);
    expect(retry.data.map((c) => c.id), ['fixture']);
  });

  test('Antbyw preserves sections and merges all 11 pages/54 images in QuickJS',
      () async {
    final source = await load('antbyw.js');
    final report = await ComicSourceContract.verify(
        source: source,
        comicId: '101',
        episode: '11',
        searchKeyword: 'fixture',
        maxPages: 2);
    expect(report.isValid, isTrue, reason: report.violations.join('\n'));
    final info = (await source.loadComicInfo!('101')).data;
    expect(info.chapters!.keys, ['90', '11', '12']);
    expect(info.chapters!['11'], 'Episodes / Chapter 1');
    expect(info.chaptersComplete, isTrue);
    adapter.requests.clear();
    final pages = await source.loadComicPages!('101', '11');
    expect(pages.dataOrNull,
        [for (var i = 1; i <= 54; i++) 'https://imgmhc.antbyw.com/$i.webp']);
    final requests = adapter.requests
        .where((uri) => uri.queryParameters['a'] == 'read')
        .toList();
    expect(requests, hasLength(11));
    expect(
        requests.every((uri) => uri.queryParameters['zjid'] == '11'), isTrue);
    expect(requests.last.queryParameters['page'], '11');
    final home = await source.explorePages.single.loadMultiPart!();
    expect(home.success, isTrue, reason: home.errorMessage);
    expect(source.account, isNull);
  });

  for (final mode in [
    'wrong-reader',
    'page-failure',
    'missing-image',
    'repeat-page',
    'next-chapter',
    'loop-page',
    'external-next',
    'wrong-next-comic',
    'missing-next',
    'invalid-json',
    'changed-count',
    'wrong-current'
  ]) {
    test('Antbyw rejects $mode without returning a partial chapter', () async {
      final source = await load('antbyw.js');
      await source.loadComicInfo!('101');
      adapter.mode = mode;
      final result = await source.loadComicPages!('101', '11');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
      expect(adapter.requests.every((uri) => uri.host == 'www.antbyw.com'),
          isTrue);
      expect(
          adapter.requests.any((uri) =>
              uri.queryParameters['a'] == 'read' &&
              uri.queryParameters['zjid'] != '11'),
          isFalse);
    });
  }

  test('Antbyw rejects a directory for another work', () async {
    final source = await load('antbyw.js');
    adapter.mode = 'wrong-comic';
    expect((await source.loadComicInfo!('101')).error, isTrue);
  });

  test('Antbyw distinguishes real empty searches from blocked HTML', () async {
    final source = await load('antbyw.js');
    final empty = await source.searchPageData!.loadPage!('none', 1, []);
    expect(empty.success, isTrue, reason: empty.errorMessage);
    expect(empty.data, isEmpty);
    expect(empty.subData, 1);
  });

  for (final entry in [
    ('tuku.js', '101', '1000'),
    ('biqumh.js', 'fixture', '11'),
    ('antbyw.js', '101', '11')
  ]) {
    test(
        '${entry.$1} caches cover/pages and reopens them offline with stable download IDs',
        () async {
      await CacheManager().clear();
      final source = await load(entry.$1);
      final info = (await source.loadComicInfo!(entry.$2)).data;
      final pages = (await source.loadComicPages!(entry.$2, entry.$3)).data;
      final cover =
          await ImageManager().getCustomThumbnail(info.cover, source.key).last;
      final original = await ImageManager()
          .getCustomImage(pages.last, entry.$2, entry.$3, source.key)
          .last;
      final downloaded = CustomDownloadedItem(
          null,
          [0],
          info.chapters,
          '${source.key}${entry.$2}',
          info.title,
          '',
          [],
          source.key,
          source.name,
          info.cover,
          entry.$2);
      final restored = CustomDownloadedItem.fromJson(
          jsonDecode(jsonEncode(downloaded.toJson())) as Map<String, dynamic>);
      expect(restored.chapters, info.chapters);
      expect(restored.comicId, entry.$2);
      expect(restored.sourceKey, source.key);
      expect(restored.downloadedEps, [0]);
      final file = File('${root.path}/${source.key}-offline.png');
      await original.getFile().copy(file.path);
      ComicSource.sources.clear();
      JsEngine().runCode('ComicSource.sources = {};');
      adapter.mode = 'offline';
      final requestCount = adapter.requests.length;
      final cached = await ImageManager()
          .getCustomImage(pages.last, entry.$2, entry.$3, source.key)
          .last;
      final cachedCover =
          await ImageManager().getCustomThumbnail(info.cover, source.key).last;
      expect(await cachedCover.getFile().readAsBytes(),
          await cover.getFile().readAsBytes());
      expect(await cached.getFile().readAsBytes(), adapter.png);
      for (final bytes in [
        await cached.getFile().readAsBytes(),
        await cachedCover.getFile().readAsBytes(),
        await file.readAsBytes()
      ]) {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        expect(frame.image.width, 8);
        expect(frame.image.height, 12);
        frame.image.dispose();
        codec.dispose();
      }
      expect(adapter.requests.length, requestCount);
      expect(ImageManager.haveTask, isFalse);
    });

    for (final mode in ['bad-html', 'http-error']) {
      test('${entry.$1} rejects $mode in all entry points', () async {
        final source = await load(entry.$1);
        await source.loadComicInfo!(entry.$2);
        adapter.mode = mode;
        expect((await source.loadComicInfo!(entry.$2)).error, isTrue);
        expect(
            (await source.loadComicPages!(entry.$2, entry.$3)).error, isTrue);
        expect(
            (await source.explorePages.single.loadMultiPart!()).error, isTrue);
        expect((await source.searchPageData!.loadPage!('fixture', 1, [])).error,
            isTrue);
      });
    }

    test('${entry.$1} rejects image hosts outside its CDNs', () async {
      final source = await load(entry.$1);
      await expectLater(
          source.getImageLoadingConfig!(
              'https://other.test/page.jpg', entry.$2, entry.$3),
          throwsA(anything));
      expect(
          () =>
              source.getThumbnailLoadingConfig!('https://other.test/cover.jpg'),
          throwsA(anything));
    });
  }
}

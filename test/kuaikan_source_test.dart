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

class _KuaikanAdapter implements HttpClientAdapter {
  String mode = 'normal';
  final requests = <Uri>[];
  final png = image.encodePng(image.Image(width: 8, height: 12));

  Map<String, dynamic> card(int id) => {
        'id': id,
        'title': 'Fixture $id',
        'vertical_image_url': 'https://hs1-f2.v3mh.com/cover.jpg'
      };

  Map<String, dynamic> chapter(int id) => {
        'id': id,
        'title': 'Chapter $id',
        'locked_code': 200,
        'locked': false,
        'need_vip': false,
        'is_pay_comic': false,
        'is_vip_exclusive': false,
        'is_free': true
      };

  String state(Map<String, dynamic> data) {
    final body = jsonEncode({
      'data': [data]
    });
    String script = 'window.__NUXT__=(function(a,b,c){a[0]="Tag";'
        'b.nickname="Author";return $body}(Array(1),{},void 0));';
    script = switch (mode) {
      'call' => script.replaceFirst('return ', 'run();return '),
      'prototype' => script.replaceFirst('a[0]', 'b.__proto__'),
      'bad-argument' => script.replaceFirst('Array(1)', 'Array(100000000)'),
      'unknown-ref' => script.replaceFirst('return ', 'return unknown;'),
      'trailing-code' => '$script run();',
      'sparse-images' => script.replaceFirst(
          '"comic_images":[', '"comic_images":Array(1),"discard":['),
      _ => script,
    };
    return '<html><script>$script</script>'
        '${mode == 'duplicate-state' ? '<script>$script</script>' : ''}'
        '<script>throw new Error("Site code must not execute");</script></html>';
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options.uri);
    if (mode == 'offline') throw StateError('No network offline');
    expect(options.headers['Referer'], 'https://www.kuaikanmanhua.com/');
    if (options.uri.host.endsWith('.v3mh.com')) {
      return ResponseBody.fromBytes(png, 200, headers: {
        'content-type': ['image/png']
      });
    }
    expect(options.uri.host, 'www.kuaikanmanhua.com');
    if (mode == 'http-error') return ResponseBody.fromString('Blocked', 403);
    if (mode == 'error-page') {
      return ResponseBody.fromString('<html><title>error</title></html>', 200);
    }
    final path = options.uri.path;
    Map<String, dynamic> data;
    if (path == '/') {
      data = {
        'popularityList': [card(101)],
        'hotData': {
          'title': 'Hot',
          'list': [card(102)]
        },
        'recommendData': {
          'title': 'Recommended',
          'list': [card(103)]
        }
      };
    } else if (path.startsWith('/sou/')) {
      final empty = path.endsWith('/none');
      data = {
        'code': mode == 'business-error' ? 3504 : 200,
        'searchValue': mode == 'wrong-search' ? 'other' : path.substring(5),
        'topicSource': empty ? 'rcmd' : 'recall',
        'allTopics': [for (var i = 101; i < 125; i++) card(i)],
        'topicList': [card(101)]
      };
    } else if (path == '/web/topic/101/') {
      final chapters = [for (var i = 11; i < 123; i++) chapter(i)];
      if (mode == 'incomplete') chapters.removeLast();
      if (mode == 'duplicate-chapter') chapters[1] = chapters[0];
      if (mode == 'directory-paid') chapters[0]['is_pay_comic'] = true;
      if (mode == 'directory-vip') chapters[0]['need_vip'] = true;
      if (mode == 'directory-locked') chapters[0]['locked'] = true;
      if (mode == 'missing-access') chapters[0].remove('locked');
      chapters.last['need_vip'] = true;
      chapters.last['locked'] = true;
      chapters.last['locked_code'] = 10105;
      data = {
        'res': {
          'code': mode == 'business-error' ? 3504 : 200,
          'data': {
            'topic_info': {
              ...card(mode == 'wrong-directory' ? 999 : 101),
              'description': 'Description',
              'comics_count': 112,
              'comics': chapters
            }
          }
        },
        'comics': [chapter(11)]
      };
    } else if (path == '/web/comic/11/') {
      final pages = [
        for (var i = 1; i <= (mode == 'legacy-images' ? 65 : 48); i++)
          {
            'width': 1280,
            'height': mode == 'dimensions' ? 0 : 1000,
            'url':
                'https://hs1-p1.v3mh.com/image/c11/$i.w640.jpg?sign=keep&t=1',
            'url1280': mode == 'external-image'
                ? 'https://other.test/$i.jpg'
                : 'https://hs1-p1.v3mh.com/image/${mode == 'legacy-images' ? '160129' : 'c${mode == 'wrong-image' ? 12 : 11}'}/'
                    '${[
                    'duplicate-image',
                    'signed-duplicate'
                  ].contains(mode) ? 1 : i}.w1280.jpg?sign=keep&t=${mode == 'signed-duplicate' ? i : 1}'
          }
      ];
      final ep = chapter(mode == 'wrong-episode' ? 12 : 11);
      if (mode == 'reader-paid') ep['is_pay_comic'] = true;
      if (mode == 'reader-vip') ep['is_vip_exclusive'] = true;
      if (mode == 'reader-locked') ep['locked_code'] = 10105;
      if (mode == 'reader-not-free') ep['is_free'] = false;
      data = {
        'res': {
          'code': mode == 'reader-business-error' ? 3504 : 200,
          'data': {
            'comic_info': {
              ...ep,
              'comic_images': mode == 'empty-images' ? [] : pages
            },
            'topic_info': {'id': mode == 'wrong-reader' ? 999 : 101}
          }
        },
        'comicInfo': {'comicImages': pages.take(2).toList()},
        'nextComicInfo': chapter(12)
      };
    } else {
      throw StateError('Unexpected path: ${options.uri}');
    }
    return ResponseBody.fromString(state(data), 200, headers: {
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
  late _KuaikanAdapter adapter;
  late SingleInstanceCookieJar cookieJar;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-kuaikan-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    await Directory('${root.path}/comic_source').create();
    cookieJar = SingleInstanceCookieJar('${root.path}/cookies.db');
    adapter = _KuaikanAdapter();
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

  Future<ComicSource> load() async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    final source = await ComicSourceParser().parse(
        await File('test/fixtures/remote_sources/kuaikan.js').readAsString(),
        'fixture/kuaikan.js');
    source.data.clear();
    ComicSource.sources.add(source);
    SourceNetworkPolicy.instance.configure(source.key,
        const SourceNetworkConfig(minInterval: Duration.zero, maxRetries: 0));
    return source;
  }

  test('Kuaikan uses complete raw directory and all 48 signed pages in QuickJS',
      () async {
    final source = await load();
    final report = await ComicSourceContract.verify(
        source: source,
        comicId: '101',
        episode: '11',
        searchKeyword: 'fixture',
        maxPages: 2);
    expect(report.isValid, isTrue, reason: report.violations.join('\n'));
    final info = (await source.loadComicInfo!('101')).data;
    expect(info.chapters, hasLength(112));
    expect(info.chapters!.keys.first, '11');
    expect(info.chapters!.values.last, contains('VIP'));
    expect(info.chaptersComplete, isTrue);
    final pages = await source.loadComicPages!('101', '11');
    expect(pages.success, isTrue, reason: pages.errorMessage);
    expect(pages.data, [
      for (var i = 1; i <= 48; i++)
        'https://hs1-p1.v3mh.com/image/c11/$i.w1280.jpg?sign=keep&t=1'
    ]);
    expect(adapter.requests.any((u) => u.path == '/web/comic/12/'), isFalse);
    expect((await source.explorePages.single.loadMultiPart!()).success, isTrue);
    expect(source.account, isNull);
    expect(source.version, '1.0.0');
  });

  test(
      'Kuaikan supports legacy dated CDN paths after validating reader identity',
      () async {
    final source = await load();
    adapter.mode = 'legacy-images';
    final pages = await source.loadComicPages!('101', '11');
    expect(pages.success, isTrue, reason: pages.errorMessage);
    expect(pages.data, hasLength(65));
    expect(pages.data.last,
        'https://hs1-p1.v3mh.com/image/160129/65.w1280.jpg?sign=keep&t=1');
  });

  test(
      'Kuaikan returns all search results, no fake pagination or fallback recommendations',
      () async {
    final source = await load();
    final search = await source.searchPageData!.loadPage!('fixture', 1, []);
    expect(search.data, hasLength(24));
    expect(search.subData, 1);
    final count = adapter.requests.length;
    expect((await source.searchPageData!.loadPage!('fixture', 2, [])).data,
        isEmpty);
    expect(adapter.requests, hasLength(count));
    expect(
        (await source.searchPageData!.loadPage!('none', 1, [])).data, isEmpty);
  });

  for (final mode in [
    'http-error',
    'error-page',
    'call',
    'prototype',
    'bad-argument',
    'unknown-ref',
    'trailing-code',
    'duplicate-state',
    'business-error',
    'wrong-directory',
    'incomplete',
    'duplicate-chapter'
  ]) {
    test('Kuaikan rejects $mode directory without executing site code',
        () async {
      final source = await load();
      adapter.mode = mode;
      expect((await source.loadComicInfo!('101')).error, isTrue);
    });
  }

  for (final mode in [
    'directory-paid',
    'directory-vip',
    'directory-locked',
    'missing-access'
  ]) {
    test('Kuaikan refreshes $mode and never requests restricted reader',
        () async {
      final source = await load();
      await source.loadComicInfo!('101');
      adapter.mode = mode;
      expect((await source.loadComicPages!('101', '11')).error, isTrue);
      expect(adapter.requests.any((u) => u.path == '/web/comic/11/'), isFalse);
    });
  }

  for (final mode in [
    'wrong-reader',
    'wrong-episode',
    'reader-paid',
    'reader-vip',
    'reader-locked',
    'reader-not-free',
    'reader-business-error',
    'empty-images',
    'dimensions',
    'external-image',
    'wrong-image',
    'duplicate-image',
    'signed-duplicate',
    'sparse-images'
  ]) {
    test('Kuaikan rejects $mode rather than partial or unrelated images',
        () async {
      final source = await load();
      adapter.mode = mode;
      final result = await source.loadComicPages!('101', '11');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    });
  }

  test('Kuaikan rejects unknown and invalid IDs without reader requests',
      () async {
    final source = await load();
    expect((await source.loadComicPages!('101', '999')).error, isTrue);
    final count = adapter.requests.length;
    expect((await source.loadComicPages!('../other', '11')).error, isTrue);
    expect(adapter.requests, hasLength(count));
  });

  for (final mode in ['business-error', 'wrong-search']) {
    test('Kuaikan rejects $mode search', () async {
      final source = await load();
      adapter.mode = mode;
      expect((await source.searchPageData!.loadPage!('fixture', 1, [])).error,
          isTrue);
    });
  }

  test('Kuaikan image hooks reject other hosts and chapter identities',
      () async {
    final source = await load();
    await expectLater(
        source.getImageLoadingConfig!(
            'https://other.test/image/c11/1.jpg', '101', '11'),
        throwsA(anything));
    await expectLater(
        source.getImageLoadingConfig!(
            'https://hs1-p1.v3mh.com/image/c12/1.jpg', '101', '11'),
        throwsA(anything));
    expect(
        () => source.getThumbnailLoadingConfig!('https://other.test/cover.jpg'),
        throwsA(anything));
  });

  test(
      'Kuaikan image and thumbnail cache, metadata and offline decode retain source identity',
      () async {
    final source = await load();
    final info = (await source.loadComicInfo!('101')).data;
    final urls = (await source.loadComicPages!('101', '11')).data;
    final progress = await ImageManager()
        .getCustomImage(urls.last, '101', '11', source.key)
        .last;
    expect(await progress.getFile().readAsBytes(), adapter.png);
    final thumb =
        await ImageManager().getCustomThumbnail(info.cover, source.key).last;
    expect(await thumb.getFile().readAsBytes(), adapter.png);
    final item = CustomDownloadedItem(null, [0], info.chapters, 'kuaikan101',
        info.title, '', [], source.key, source.name, info.cover, '101');
    final restored = CustomDownloadedItem.fromJson(
        jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>);
    expect(restored.sourceKey, 'kuaikan');
    expect(restored.chapters, hasLength(112));
    expect(restored.chapters!.keys.first, '11');
    expect(restored.downloadedEps, [0]);
    ComicSource.sources.clear();
    adapter.mode = 'offline';
    final count = adapter.requests.length;
    final cached = await ImageManager()
        .getCustomImage(urls.last, '101', '11', source.key)
        .last;
    final codec =
        await ui.instantiateImageCodec(await cached.getFile().readAsBytes());
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 8);
    expect(frame.image.height, 12);
    frame.image.dispose();
    codec.dispose();
    expect(adapter.requests, hasLength(count));
    expect(ImageManager.haveTask, isFalse);
  });
}

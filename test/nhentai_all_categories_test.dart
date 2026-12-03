import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/nhentai.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/category_comics_page.dart';
import 'package:pica_comic/pages/category_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnusedCookieJar implements SingleInstanceCookieJar {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AllAdapter implements HttpClientAdapter {
  bool htmlFallback = false;
  int? failurePage;
  final requests = <RequestOptions>[];
  Map<String, dynamic> payload = {
    'result': [
      {
        'id': 123,
        'english_title': 'Gallery',
        'thumbnail': 'galleries/456/thumb.jpg',
        'tag_ids': [29963],
      },
    ],
    'num_pages': 7,
  };

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    final api = options.uri.path.contains('/api/');
    final page = options.uri.queryParameters['page'] ?? '1';
    if (int.parse(page) == failurePage) {
      return ResponseBody.fromString(
          '{"error":"fixture page unavailable"}', 503,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          });
    }
    final embedded = jsonEncode({
      'body': jsonEncode({
        'result': [
          {
            'id': 200,
            'tag_ids': [29963]
          },
        ],
      }),
    });
    return ResponseBody.fromString(
      !htmlFallback
          ? jsonEncode(payload)
          : api
              ? '{"error":"fixture API unavailable"}'
              : '<script data-sveltekit-fetched>$embedded</script>'
                  '<div class="container index-container index-popular">'
                  '<div class="gallery"><a href="/g/100/">'
                  '<img src="popular.jpg"></a><div class="caption">Popular</div>'
                  '</div>'
                  '</div><div class="container index-container">'
                  '<div class="gallery"><a href="/g/200/">'
                  '<img src="thumb.jpg"></a><div class="caption">Page $page</div>'
                  '</div></div><section class="pagination">'
                  '<a class="last" href="/?page=12">Last</a></section>',
      htmlFallback && api ? 503 : 200,
      headers: {
        Headers.contentTypeHeader: [
          !htmlFallback || api
              ? Headers.jsonContentType
              : 'text/html; charset=utf-8',
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  final network = NhentaiNetwork();
  late List<String> previousSettings, previousHistory;
  late List<ComicSource> previousSources;
  late SingleInstanceCookieJar? previousJar;
  late HttpOverrides? previousOverrides;
  late ProxyHttpOverrides? previousProxyOverrides;
  late GlobalKey<NavigatorState>? previousNavigatorKey;
  late _AllAdapter adapter;
  late Dio dio;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    previousSettings = List.of(appdata.settings);
    previousHistory = List.of(appdata.searchHistory);
    previousSources = ComicSource.sources;
    previousJar = network.cookieJar;
    previousOverrides = HttpOverrides.current;
    previousProxyOverrides = proxyHttpOverrides;
    previousNavigatorKey = App.mainNavigatorKey;
    adapter = _AllAdapter();
    dio = Dio()..httpClientAdapter = adapter;
    network.dio = dio;
    network.cookieJar = _UnusedCookieJar();
    ComicSource.sources = [nhentai];
    App.mainNavigatorKey = App.navigatorKey;
    appdata.settings[8] = '';
    appdata.settings[25] = '0';
    appdata.settings[50] = 'en';
    appdata.settings[58] = '0';
    appdata.settings[69] = '1';
    appdata.settings[91] = '0';
    appdata.settings[100] = '0';
    appdata.searchHistory = ['saved search'];
  });

  tearDown(() {
    nhentai.data.remove('multiTagDefaultExcludes');
    network.cookieJar = previousJar;
    appdata.settings = previousSettings;
    appdata.searchHistory = previousHistory;
    ComicSource.sources = previousSources;
    HttpOverrides.global = previousOverrides;
    proxyHttpOverrides = previousProxyOverrides;
    App.mainNavigatorKey = previousNavigatorKey;
    dio.close();
  });

  Future<Res<List<BaseComic>>> load(int page, [String sort = '']) =>
      nhentai.categoryComicsData!.load('全部', '/all/all', [sort], page);

  test('all category has its own route and retains the three language entries',
      () {
    final parts =
        nhentai.categoryData!.categories.whereType<FixedCategoryPart>();
    final all = parts.first;
    expect(all.categories, ['全部']);
    expect(all.categoryParams, ['/all/all']);
    expect(all.categoryType, 'category');
    final language = parts.singleWhere((part) => part.title == 'language');
    expect(language.categories, ['中文', '日本語', 'english']);
    expect(language.categoryParams,
        ['/language/chinese', '/language/japanese', '/language/english']);
  });

  for (final language in ['1', '2', '3']) {
    test('all categories ignore default language $language without changing it',
        () async {
      appdata.settings[69] = language;
      final result = await load(3);
      expect(result.success, isTrue);
      expect(result.data.single.id, '123');
      expect(result.subData, 7);
      expect(adapter.requests.single.uri.path, '/api/v2/galleries');
      expect(adapter.requests.single.uri.queryParameters, {'page': '3'});
      expect(appdata.settings[69], language);
      expect(appdata.searchHistory, ['saved search']);
    });
  }

  test('all preserves exclusions across pages and default language changes',
      () async {
    nhentai.data['multiTagDefaultExcludes'] = '-tag:"yaoi" -tag:"males only"';
    for (final page in [1, 2]) {
      appdata.settings[69] = page == 1 ? '1' : '3';
      final result = await load(page, '&sort=popular-month');
      expect(result.subData, 7);
      expect(adapter.requests.last.uri.path, '/api/v2/search');
      expect(adapter.requests.last.uri.queryParameters, {
        'query': '-tag:"yaoi" -tag:"males only"',
        'page': '$page',
        'sort': 'popular-month',
      });
    }
    expect(appdata.settings[69], '3');
    expect(appdata.searchHistory, ['saved search']);
  });

  for (final sort in [
    'popular-today',
    'popular-week',
    'popular-month',
    'popular'
  ]) {
    test('all popularity sort $sort uses a nonempty unrestricted query',
        () async {
      await load(2, '&sort=$sort');
      expect(adapter.requests.single.uri.path, '/api/v2/search');
      expect(adapter.requests.single.uri.queryParameters, {
        'query': ' ',
        'page': '2',
        'sort': sort,
      });
    });
  }

  test(
      'all latest HTML fallback excludes popular entries and retains pagination',
      () async {
    adapter.htmlFallback = true;
    final result = await load(2);
    expect(result.success, isTrue);
    expect(result.data.map((comic) => comic.id), ['200']);
    expect(result.subData, 12);
    expect(adapter.requests.map((request) => request.uri.path),
        ['/api/v2/galleries', '/']);
    expect(adapter.requests.last.uri.queryParameters, {'page': '2'});
  });

  test('all sorted HTML fallback preserves its unrestricted query', () async {
    adapter.htmlFallback = true;
    await load(3, '&sort=popular-week');
    expect(adapter.requests.last.uri.path, '/search/');
    expect(adapter.requests.last.uri.queryParameters,
        {'q': ' ', 'page': '3', 'sort': 'popular-week'});
  });

  test('all excluded HTML fallback preserves exclusions, sorting and page',
      () async {
    adapter.htmlFallback = true;
    nhentai.data['multiTagDefaultExcludes'] = '-tag:"yaoi"';
    final result = await load(4, '&sort=popular');
    expect(result.subData, 12);
    expect(adapter.requests.last.uri.queryParameters,
        {'q': '-tag:"yaoi"', 'page': '4', 'sort': 'popular'});
  });

  test('all empty results do not retry automatically or fabricate page counts',
      () async {
    adapter.payload = {'result': []};
    final result = await load(1);
    expect(result.success, isTrue);
    expect(result.data, isEmpty);
    expect(result.subData, isNull);
    expect(adapter.requests, hasLength(1));
  });

  test('all does not alter explicit language categories or normal search',
      () async {
    await load(1);
    await nhentai.categoryComicsData!
        .load('日本語', '/language/japanese', [''], 2);
    expect(adapter.requests.last.uri.queryParameters['query'],
        'language:japanese');
    await network.search('tag:glasses', 1);
    expect(adapter.requests.last.uri.queryParameters['query'],
        'tag:glasses language:chinese');
  });

  test(
      'all pagination keeps existing results on failure and retries the same page',
      () async {
    final logic = ComicsPageLogic<BaseComic>();
    addTearDown(logic.dispose);
    await logic.get(load);
    expect(logic.current, 1);
    expect(logic.comics, hasLength(1));
    adapter.failurePage = 2;
    await logic.loadNextPage(load);
    expect(logic.paginationError, isNotNull);
    expect(logic.current, 1);
    expect(logic.comics, hasLength(1));
    expect(logic.maxPage, 7);
    adapter.failurePage = null;
    await logic.retryNextPage(load);
    expect(logic.paginationError, isNull);
    expect(logic.current, 2);
    expect(logic.comics, hasLength(2));
    expect(
        adapter.requests.map((request) => request.uri.queryParameters['page']),
        ['1', '2', '2', '2']);
  });

  ComicSource renderSource(CategoryComicsLoader loader) => ComicSource.named(
        name: 'nhentai',
        key: 'nhentai',
        filePath: 'test',
        categoryData: nhentai.categoryData,
        categoryComicsData: CategoryComicsData.named(
            load: loader, options: nhentai.categoryComicsData!.options),
        comicTileBuilderOverride: (_, comic, __) => Text(comic.title),
      );

  testWidgets(
      'all category opens the original list and preserves sort controls',
      (tester) async {
    final requests = <(String?, List<String>, int)>[];
    ComicSource.sources = [
      renderSource((_, param, options, page) async {
        requests.add((param, List.of(options), page));
        return const Res([NhentaiComicBrief('Gallery', '', '123', '', [])],
            subData: 1);
      }),
    ];
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const Scaffold(body: CategoryPage('nhentai')),
    ));
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryComicsPage), findsOneWidget);
    expect(requests, hasLength(1));
    expect(requests.single.$1, '/all/all');
    expect(requests.single.$2, ['']);
    expect(requests.single.$3, 1);
    expect(find.text('Gallery'), findsOneWidget);
    await tester.tap(find.text('热门 | 所有时间'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(requests.last.$1, '/all/all');
    expect(requests.last.$2, ['&sort=popular']);
    expect(requests.last.$3, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('all sort changes discard a late response from the previous list',
      (tester) async {
    final slow = Completer<Res<List<NhentaiComicBrief>>>();
    ComicSource.sources = [
      renderSource((_, __, options, ___) => options.single.isEmpty
          ? slow.future
          : Future.value(const Res(
              [NhentaiComicBrief('New sorting', '', '200', '', [])],
              subData: 1))),
    ];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const CategoryComicsPage(
          category: '全部', param: '/all/all', categoryKey: 'nhentai'),
    ));
    await tester.pump();
    await tester.tap(find.text('热门 | 所有时间'));
    await tester.pumpAndSettle();
    expect(find.text('New sorting'), findsOneWidget);
    slow.complete(const Res(
        [NhentaiComicBrief('Stale sorting', '', '100', '', [])],
        subData: 1));
    await tester.pumpAndSettle();
    expect(find.text('New sorting'), findsOneWidget);
    expect(find.text('Stale sorting'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}

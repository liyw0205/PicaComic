import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/built_in/missav.dart' as built_in;
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/catalog_cache.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/list_filter.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'support/missav_webview_fixture.dart';

class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter(this.respond);
  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      respond(options);
  @override
  void close({bool force = false}) {}
}

class _FavoritesNetwork extends MissAvNetwork {
  _FavoritesNetwork(ComicSource source,
      {this.videos = const [
        MissAvVideoBrief(id: 'ssis-001', title: 'Saved fixture', cover: '')
      ]})
      : super.forTesting(source: source, dioFactory: (options) => Dio(options));
  final List<MissAvVideoBrief> videos;
  int removals = 0;
  @override
  Future<Res<List<MissAvVideoBrief>>> getList(String path, int page,
          {Map<String, String> query = const {},
          CancelToken? cancelToken}) async =>
      Res(videos, subData: 1);
  @override
  Future<Res<bool>> mutateFavorite(String id, bool add) async {
    expect(add, isFalse);
    removals++;
    return const Res(true);
  }
}

class _SearchFavoritesNetwork extends _FavoritesNetwork {
  _SearchFavoritesNetwork(super.source);
  int requests = 0;

  @override
  Future<Res<List<MissAvVideoBrief>>> getList(String path, int page,
      {Map<String, String> query = const {}, CancelToken? cancelToken}) async {
    requests++;
    return const Res([
      MissAvVideoBrief(
          id: 'ssis-002',
          title: 'Zeta favorite',
          cover: '',
          previewUrl: 'https://cdn.example/preview.gif',
          previewMimeType: 'image/gif'),
      MissAvVideoBrief(id: 'ssis-001', title: 'Alpha favorite', cover: ''),
    ], subData: 1);
  }
}

class _CatalogNetwork extends MissAvNetwork {
  _CatalogNetwork(ComicSource source)
      : super.forTesting(source: source, dioFactory: (options) => Dio(options));
  int requests = 0;
  @override
  Future<Res<MissAvCatalog>> getCatalog(String kind,
      {String? url, CancelToken? cancelToken}) async {
    requests++;
    if (requests > 1) return const Res.error('HTTP 502');
    return const Res(MissAvCatalog([
      MissAvLink('Studio Example', 'https://missav.ai/cn/makers/Studio-Example',
          kind: 'makers')
    ]));
  }
}

class _FilteredNetwork extends _FavoritesNetwork {
  _FilteredNetwork(super.source);
  int requests = 0;

  @override
  Future<Res<List<MissAvVideoBrief>>> getList(String path, int page,
      {Map<String, String> query = const {}, CancelToken? cancelToken}) async {
    requests++;
    return page == 1
        ? const Res([
            MissAvVideoBrief(
                id: 'ssis-001', title: 'Short', cover: '', duration: '20:00'),
            MissAvVideoBrief(
                id: 'ssis-002', title: 'Long', cover: '', duration: '2:30:00'),
            MissAvVideoBrief(id: 'ssis-003', title: 'Unknown', cover: ''),
          ], subData: 2)
        : const Res([
            MissAvVideoBrief(
                id: 'ssis-004',
                title: 'Next long',
                cover: '',
                duration: '2:10:00'),
          ], subData: 2);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late ComicSource source;
  late InAppWebViewPlatform? previousWebViewPlatform;
  late Directory favDir;
  late LocalFavoritesManager favStore;
  LocalFavoritesManager? prevFavStore;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    previousWebViewPlatform = InAppWebViewPlatform.instance;
    InAppWebViewPlatform.instance = MissAvTestWebViewPlatform();
    previousData = appdata;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
  });

  Future<void> initLocalFavorites() async {
    favDir = await Directory.systemTemp.createTemp('missav-fav-test-');
    prevFavStore = LocalFavoritesManager.cache;
    favStore = LocalFavoritesManager();
    await favStore.init(
        databasePath: '${favDir.path}/local_favorite.db', importLegacy: false);
    favStore.createFolder('本地收藏');
    addTearDown(() async {
      favStore.close();
      if (prevFavStore != null) LocalFavoritesManager.cache = prevFavStore;
      if (favDir.existsSync()) await favDir.delete(recursive: true);
    });
  }

  tearDown(() {
    if (previousWebViewPlatform != null) {
      InAppWebViewPlatform.instance = previousWebViewPlatform;
    }
    ComicSource.sources = previousSources;
    appdata = previousData;
  });

  testWidgets('independent MissAV favorites opts into first-party rendering',
      (tester) async {
    late MissAvBrowsePage page;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      page = built_in.missav.favoriteData!.overridePageBuilder!(context)
          as MissAvBrowsePage;
      return const SizedBox();
    })));
    expect(page.rendered, isTrue);
    expect(page.path, MissAvNetwork.favoritePath);
  });

  testWidgets('catalog is local-first and failed refresh keeps visible links',
      (tester) async {
    final network = _CatalogNetwork(source);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvCategoryPage(network: network)));
    await tester.pumpAndSettle();
    expect(network.requests, 0);
    expect(find.text('虚拟现实 / Virtual reality'), findsOneWidget);
    expect(
        find.ancestor(
            of: find.text('虚拟现实 / Virtual reality'),
            matching: find.byType(VideoSourceTagChip)),
        findsOneWidget);

    await tester.tap(find.text('制作商'));
    await tester.pumpAndSettle();
    expect(network.requests, 0);
    expect(find.text('Prestige'), findsOneWidget);

    // Refresh icon removed from MissAV category header; pull-to-refresh is used.
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(network.requests, 1);
    expect(find.text('Studio Example'), findsOneWidget);
    expect(find.text('Prestige'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(network.requests, 2);
    expect(find.text('Studio Example'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(1280, 800)]) {
    testWidgets('framed catalog fits $size with large text', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final network = _CatalogNetwork(source);
      source.data[MissAvCatalogCache.storageKey] = {
        'version': 1,
        'entries': {
          for (final kind in ['genres', 'makers', 'actresses'])
            '$kind:cn:1': {
              'savedAt': DateTime.now().millisecondsSinceEpoch,
              'links': [
                {
                  'name': 'VeryLongUnbrokenCatalogLabelForLayoutRegression',
                  'url': 'https://missav.ai/cn/$kind/long-label',
                },
              ],
            },
        },
      };
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!),
          home: MissAvCategoryPage(network: network)));
      await tester.pumpAndSettle();
      for (final kind in ['题材', '制作商', '演员']) {
        await tester.tap(find.text(kind));
        await tester.pumpAndSettle();
        expect(find.byType(VideoSourceTagChip), findsWidgets);
        expect(tester.takeException(), isNull);
        for (final button in find.byType(VideoSourceTagChip).evaluate()) {
          final rect = tester.getRect(find.byWidget(button.widget));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(size.width));
          expect(rect.height, greaterThanOrEqualTo(48));
        }
      }
      expect(network.requests, 0);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'comic detail does not query favorite state before an explicit add',
      (tester) async {
    var favoriteStateRequests = 0;
    const coverUrl = 'https://images.example.test/cover.jpg';
    const previewUrl = 'https://images.example.test/preview.gif';
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(16, 9);
    picture.dispose();
    final previewRecorder = ui.PictureRecorder();
    ui.Canvas(previewRecorder).drawColor(Colors.green, ui.BlendMode.src);
    final previewPicture = previewRecorder.endRecording();
    final previewImage = await previewPicture.toImage(16, 9);
    previewPicture.dispose();
    PaintingBinding.instance.imageCache.putIfAbsent(
        const CachedImageProvider(coverUrl),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image))));
    PaintingBinding.instance.imageCache.putIfAbsent(
        const CachedImageProvider(previewUrl),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: previewImage))));
    addTearDown(() {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
    await tester.runAsync(initLocalFavorites);
    var favoriteWrites = 0;
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              return ResponseBody.fromString('''
            <meta property="og:title" content="Fixture title">
            <div x-data="{ url: '/api/items/item-123/view' }"></div>
          ''', 200);
            }
            if (request.uri.path.endsWith('/view')) favoriteStateRequests++;
            if (request.method == 'POST') {
              favoriteWrites++;
              return ResponseBody.fromString('', 201);
            }
            return ResponseBody.fromString('', 200);
          }));

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvVideoPage(
            id: 'https://missav.ai/dm26/en/ssis-001',
            cover: coverUrl,
            previewUrl: previewUrl,
            previewMimeType: 'image/gif',
            network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('Fixture title'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.byKey(const Key('missav-play')), findsOneWidget);
    expect(find.byKey(const Key('missav-cover-preview')), findsOneWidget);
    final cover =
        tester.widget<GestureDetector>(find.byKey(const Key('missav-cover')));
    expect(cover.onTap, isNotNull);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is BaseComicPage<MissAvVideo>),
        findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) => widget is VideoDetailShellPage),
        findsOneWidget);
    expect(favoriteStateRequests, 0);
    await tester.ensureVisible(find.byKey(const Key('missav-favorite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('missav-favorite')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // Tapping Favorite opens the shared sheet and performs no network call by itself.
    expect(find.byType(FavoriteComicWidget), findsOneWidget);
    expect(find.text('网络'), findsOneWidget);
    expect(find.text('本地'), findsOneWidget);
    expect(favoriteStateRequests, 0);
    expect(favoriteWrites, 0);

    // Explicit add inside the sheet performs the network favorite without querying state.
    await tester.tap(find.widgetWithText(Button, '收藏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(favoriteWrites, 1);
    expect(favoriteStateRequests, 0);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.ensureVisible(find.byKey(const Key('missav-cover')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byKey(const Key('missav-cover-preview')));
    await tester.pump();
    expect(find.byKey(const Key('missav-cover-gif-preview')), findsOneWidget);
    expect(find.byKey(const Key('missav-play')), findsOneWidget);
    expect(find.byType(ShowImagePageWithHero), findsNothing);
    await tester.tap(find.byKey(const Key('missav-cover')));
    await tester.pumpAndSettle();
    expect(find.byType(ShowImagePageWithHero), findsOneWidget);
    expect(
        tester
            .widget<ShowImagePageWithHero>(find.byType(ShowImagePageWithHero))
            .headers?['Referer'],
        'https://missav.ai/');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('browse reports a disabled source instead of a permanent spinner',
      (tester) async {
    appdata.appSettings.setComicSourceEnabled(missavKey, false);
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter(
              (_) => throw StateError('request must not start')));

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MissAvBrowseBody(path: '/en/saved', network: network))));
    await tester.pump();
    await tester.pump();

    expect(find.text('漫画源已关闭或已变更'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('source favorite override bypasses the old generic loader',
      (tester) async {
    final data = FavoriteData(
        key: 'test',
        title: 'Test',
        multiFolder: false,
        loadComic: (_, [folder]) => throw StateError('legacy loader called'),
        overridePageBuilder: (_) => const Text('Specialized favorites'));
    await tester.pumpWidget(MaterialApp(home: NetworkFavoritePage(data)));
    expect(find.text('Specialized favorites'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite management confirms removal without opening detail',
      (tester) async {
    final network = _FavoritesNetwork(source);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: MissAvBrowseBody(path: '/cn/saved', network: network))));
    await tester.pumpAndSettle();
    final remove = find.byKey(const ValueKey('missav-remove-ssis-001'));
    expect(remove, findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(network.removals, 0);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '取消收藏'));
    await tester.pumpAndSettle();
    expect(network.removals, 1);
    expect(find.text('Saved fixture'), findsNothing);
    expect(find.byType(MissAvVideoPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite search and sort are local and export scope is visible',
      (tester) async {
    final network = _SearchFavoritesNetwork(source);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: MissAvBrowseBody(path: '/cn/saved', network: network))));
    await tester.pumpAndSettle();
    expect(network.requests, 1);
    expect(find.byTooltip('收藏操作'), findsOneWidget);
    expect(find.byTooltip('时长筛选'), findsNothing);
    expect(find.byTooltip('播放记录筛选'), findsNothing);
    expect(
        find.byKey(const ValueKey('missav-preview-ssis-002')), findsOneWidget);

    final search = find.byKey(const Key('missav-favorite-search'));
    await tester.enterText(search, 'Zeta');
    await tester.pumpAndSettle();
    expect(find.text('Zeta favorite'), findsOneWidget);
    expect(find.text('Alpha favorite'), findsNothing);

    await tester.enterText(search, '');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收藏排序'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标题降序'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Zeta favorite')).dx,
        lessThan(tester.getTopLeft(find.text('Alpha favorite')).dx));
    expect(network.requests, 1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('normal browse lists have no favorite removal controls',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MissAvBrowseBody(
                path: '/cn/genres/VR', network: _FavoritesNetwork(source)))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('missav-remove-ssis-001')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final path in ['/cn/new']) {
    testWidgets(
        'duration and playback filters only use loaded local data at $path',
        (tester) async {
      source.data['missavPlaybackCheckpoints'] = {
        'version': 1,
        'entries': {
          'ssis-001': {
            'positionMs': 30000,
            'durationMs': 1200000,
            'savedAt': DateTime.now().millisecondsSinceEpoch,
            'played': true,
          },
        },
      };
      final network = _FilteredNetwork(source);
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home:
              Scaffold(body: MissAvBrowseBody(path: path, network: network))));
      await tester.pumpAndSettle();
      expect(network.requests, 1);
      await tester.tap(find.byTooltip('时长筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(
          CheckedPopupMenuItem<MissAvDurationFilter>, '30 分钟以内'));
      await tester.pumpAndSettle();
      expect(find.text('Short'), findsOneWidget);
      expect(find.text('Long'), findsNothing);
      expect(find.text('Unknown'), findsNothing);
      await tester.tap(find.byTooltip('播放记录筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(
          CheckedPopupMenuItem<MissAvPlaybackFilter>, '无播放记录'));
      await tester.pumpAndSettle();
      expect(find.text('Short'), findsNothing);
      expect(find.text('没有符合筛选的影片'), findsOneWidget);
      expect(network.requests, 1);
      await tester.tap(find.byTooltip('清除本地筛选'));
      await tester.pumpAndSettle();
      expect(find.text('Short'), findsOneWidget);
      expect(find.text('Unknown'), findsOneWidget);
      await tester.tap(find.byTooltip('时长筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(
          CheckedPopupMenuItem<MissAvDurationFilter>, '120 分钟以上'));
      await tester.pumpAndSettle();
      expect(find.text('Long'), findsOneWidget);
      final more = find.byKey(const Key('missav-load-more'));
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(network.requests, 2);
      expect(find.text('Next long'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(1280, 800)
  ]) {
    testWidgets('local filter toolbar and menus fit $size with large text',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (_, child) => MediaQuery(
              data: MediaQueryData(
                  size: size, textScaler: const TextScaler.linear(1.6)),
              child: child!),
          home: Scaffold(
              body: MissAvBrowseBody(
                  path: '/cn/new', network: _FavoritesNetwork(source)))));
      await tester.pumpAndSettle();
      expect(find.byTooltip('时长筛选'), findsOneWidget);
      await tester.tap(find.byTooltip('时长筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(
          CheckedPopupMenuItem<MissAvDurationFilter>, '时长未知'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放记录筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(
          CheckedPopupMenuItem<MissAvPlaybackFilter>, '有播放记录'));
      await tester.pumpAndSettle();
      expect(find.text('没有符合筛选的影片'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final width in [320.0, 1280.0]) {
    testWidgets('home navigation opens from a compact menu at width $width',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      appdata.appSettings.setComicSourceEnabled(missavKey, false);
      final network = MissAvNetwork.forTesting(
          source: source, dioFactory: (options) => Dio(options));
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: child!),
          home: MissAvBrowsePage(network: network)));
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byKey(const Key('missav-navigation-menu')), findsOneWidget);
      expect(find.textContaining('已加载'), findsNothing);
      await tester.tap(find.byKey(const Key('missav-navigation-menu')));
      await tester.pumpAndSettle();
      expect(find.text('主页'), findsWidgets);
      // Inline items are shown outside; popup only shows remaining items.
      expect(find.text('最近更新'), findsOneWidget);
      final gridTexts = find.byType(GridView);
      expect(find.descendant(of: gridTexts, matching: find.text('最近更新')),
          findsNothing);
      expect(find.descendant(of: gridTexts, matching: find.text('无码流出')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('recent updates retains the home browser request channel',
      (tester) async {
    appdata.appSettings.setComicSourceEnabled(missavKey, false);
    final network = MissAvNetwork.forTesting(
        source: source, dioFactory: (options) => Dio(options));
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvBrowsePage(network: network)));
    await tester.pumpAndSettle();
    // 最近更新 is directly visible as an inline tab; tapping it switches section.
    expect(find.text('最近更新'), findsOneWidget);
    await tester.tap(find.text('最近更新'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    final body = tester.widget<MissAvBrowseBody>(find.byType(MissAvBrowseBody));
    expect(body.path, '/cn/new');
    expect(body.rendered, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-home list filters scroll without a duplicate title',
      (tester) async {
    final network = _FavoritesNetwork(source,
        videos: List.generate(
            30,
            (index) => MissAvVideoBrief(
                id: 'ssis-${index + 1}', title: 'Video $index', cover: '')));
    await tester.pumpWidget(
        MaterialApp(home: MissAvBrowsePage(path: '/cn/new', network: network)));
    await tester.pumpAndSettle();
    expect(find.text('MissAV'), findsNothing);
    expect(find.byType(VideoBrowseShell<MissAvVideoBrief>), findsOneWidget);
    expect(find.byKey(const Key('missav-sort')).hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('missav-sort')).hitTestable(), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('missav-sort')).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets(
        'shared video detail fits $size with large text and working tags',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final network = MissAvNetwork.forTesting(
          source: source,
          dioFactory: (options) => Dio(options)
            ..httpClientAdapter = _FixtureAdapter((request) {
              if (request.uri.path.endsWith('/ssis-001'))
                return ResponseBody.fromString('''
              <meta property="og:title" content="Fixture title with a long descriptive name">
              <div x-data="{ url: '/api/items/item-123/view' }"></div>
              <a href="/cn/genres/VR">Virtual reality</a>''', 200);
              return ResponseBody.fromString('<main></main>', 200);
            }));
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: child!),
          home: MissAvVideoPage(id: 'ssis-001', network: network)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('missav-play')), findsOneWidget);
      expect(find.byKey(const Key('missav-download')), findsOneWidget);
      expect(find.byKey(const Key('missav-appbar-download')), findsOneWidget);
      expect(find.byKey(const Key('missav-share')), findsOneWidget);
      await tester.scrollUntilVisible(find.text('信息'), 250,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('信息'), findsOneWidget);
      expect(find.text('题材 / Genres'), findsOneWidget);
      final tag = find.text('Virtual reality');
      final previousPlatform = InAppWebViewPlatform.instance;
      InAppWebViewPlatform.instance = MissAvTestWebViewPlatform();
      addTearDown(() {
        if (previousPlatform != null)
          InAppWebViewPlatform.instance = previousPlatform;
      });
      await tester.ensureVisible(tag);
      await tester.tap(tag);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MissAvBrowsePage), findsOneWidget);
      expect(
          tester
              .widget<MissAvBrowsePage>(find.byType(MissAvBrowsePage))
              .rendered,
          isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('login reloads a detail that previously required authentication',
      (tester) async {
    var authenticated = false;
    var detailRequests = 0;
    source = ComicSource.named(
        name: 'MissAV',
        key: missavKey,
        filePath: 'built-in',
        account: AccountConfig.named(logout: () {}, loginActions: [
          AccountLoginAction(
              title: 'Login', onLogin: (_) async => authenticated = true),
        ]));
    ComicSource.sources = [source];
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              detailRequests++;
              return ResponseBody.fromString(
                  authenticated
                      ? '''<meta property="og:title" content="Authenticated detail">
                        <div x-data="{ url: '/api/items/item-123/view' }"></div>'''
                      : 'Unauthorized',
                  authenticated ? 200 : 401);
            }
            return ResponseBody.fromString(
                jsonEncode({'user': <String, Object?>{}, 'saved': false}), 200);
          }));

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    expect(detailRequests, 1);
    expect(find.text('登录状态已失效，请前往「账号管理」重新登录'), findsOneWidget);
    expect(find.text('去账号管理登录'), findsOneWidget);

    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();

    expect(detailRequests, 2);
    expect(find.text('Authenticated detail'), findsOneWidget);
    expect(find.text('去账号管理登录'), findsNothing);
    expect(find.text('收藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh cannot invalidate an in-flight favorite mutation',
      (tester) async {
    final write = Completer<ResponseBody>();
    var detailRequests = 0;
    var writes = 0;
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              detailRequests++;
              return ResponseBody.fromString('''
                <meta property="og:title" content="Fixture title">
                <div x-data="{ url: '/api/items/item-123/view' }"></div>
              ''', 200);
            }
            if (request.method == 'POST') {
              writes++;
              return write.future;
            }
            return ResponseBody.fromString('', 200);
          }));

    await tester.runAsync(initLocalFavorites);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    final favorite = find.byKey(const Key('missav-favorite'));
    await tester.ensureVisible(favorite);
    await tester.pumpAndSettle();
    await tester.tap(favorite);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(FavoriteComicWidget), findsOneWidget);
    await tester.tap(find.widgetWithText(Button, '收藏'), warnIfMissed: false);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(writes, 1);
    expect(detailRequests, 1);

    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump(const Duration(milliseconds: 20));
    await refresh;
    final requestsAfterRefresh = detailRequests;
    write.complete(ResponseBody.fromString('', 201));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(requestsAfterRefresh, 1);
    expect(writes, 1);
    await tester.pumpAndSettle();
    if (find.byType(FavoriteComicWidget).evaluate().isNotEmpty) {
      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();
      await tester.pumpAndSettle();
    }
    expect(find.text('已收藏'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    expect(tester.takeException(), isNull);
  });
}

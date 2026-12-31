import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/favorite_cache.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/media.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/playback_store.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/missav/player_page.dart';
import 'package:pica_comic/pages/missav/rendered_detail.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/pages/missav/tile.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/missav_webview_fixture.dart';

class _SessionSource extends ComicSource {
  _SessionSource()
      : super.named(
            name: 'MissAV',
            key: missavKey,
            filePath: 'built-in',
            account: AccountConfig.named(logout: () {}));
  @override
  Future<void> saveData() async {}
}

class _SubtitleSelector extends FileSelectorPlatform {
  _SubtitleSelector(this.file, {this.pending});

  final XFile? file;
  final Future<XFile?>? pending;
  int calls = 0;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    calls++;
    if (pending != null) return await pending;
    return file;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late InAppWebViewPlatform? previousPlatform;
  late FileSelectorPlatform previousSelector;
  late MissAvTestWebViewPlatform platform;
  late MissAvNetwork network;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    previousData = appdata;
    previousSources = ComicSource.sources;
    previousPlatform = InAppWebViewPlatform.instance;
    previousSelector = FileSelectorPlatform.instance;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    final source = _SessionSource();
    ComicSource.sources = [source];
    network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options),
        browserSessions: MissAvBrowserSessions());
    platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
  });
  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    if (previousPlatform != null)
      InAppWebViewPlatform.instance = previousPlatform;
    FileSelectorPlatform.instance = previousSelector;
  });

  Future<void> open(WidgetTester tester, {String path = '/cn'}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: MissAvBrowseBody(
                path: path, rendered: true, network: network))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  Future<void> poll(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pump();
    }
  }

  Future<void> openPlayerOptions(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }

  Future<void> openRecommendations(WidgetTester tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(16, 9);
    picture.dispose();
    final ratio = tester.view.devicePixelRatio;
    final extent = tester.view.physicalSize.width / ratio - 32;
    final columns = (extent / 180).floor().clamp(1, 6);
    final width = (extent - 16 * (columns - 1)) / columns;
    final key = await ResizeImage(
            const CachedImageProvider('https://cdn.example/cover.jpg'),
            width: (width * ratio).round(),
            policy: ResizeImagePolicy.fit)
        .obtainKey(ImageConfiguration.empty);
    PaintingBinding.instance.imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image))));
    addTearDown(() {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: CustomScrollView(slivers: [
          MissAvBrowseBody(
              path: '/cn/ssis-001',
              rendered: true,
              asSliver: true,
              excludeVideoId: 'ssis-001',
              network: network),
        ]))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  const recommendationHtml = '''<article><div class="thumbnail group">
    <a href="/cn/ssis-002"><img src="https://cdn.example/cover.jpg"></a>
    </div><a href="/cn/ssis-002">Same detail recommendation</a></article>''';
  Map<String, Object?> ownRecSnapshot(
          {String html = '', bool more = false, bool loading = false}) =>
      {
        'url': 'https://missav.ai/cn/ssis-001',
        'ready': 'complete',
        'cards': html.isEmpty ? 1 : (html.split('thumbnail group').length - 1),
        'hasListHost': true,
        'loading': loading,
        'more': more,
        'html': html.isEmpty ? recommendationHtml : html,
      };

  testWidgets('recommendations ignore shared connections and use own browser',
      (tester) async {
    var sharedCalls = 0;
    network.browserSessions!.attach(MissAvBrowserConnection(
        owner: Object(),
        source: network.source!,
        detailVideoId: 'ssis-001',
        isCurrent: () => true,
        readRecommendations: (_, __) async {
          sharedCalls++;
          return {'html': '', 'challenge': true};
        },
        fetch: (_) async => throw StateError('Unexpected fetch')));
    platform.controller.snapshot = ownRecSnapshot();
    await openRecommendations(tester);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2300)));
    await poll(tester, 6);
    expect(sharedCalls, 0,
        reason:
            'detail recommendations must never borrow another page browser');
    expect(find.text('Same detail recommendation'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  });

  Future<void> waitRecReady(WidgetTester tester) async {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4200)));
    await poll(tester, 8);
  }

  testWidgets(
      'own recommendation browser retries after transient challenge snapshot',
      (tester) async {
    var calls = 0;
    platform.controller.javascriptResult = (source) {
      calls++;
      if (calls == 1) return jsonEncode({'challenge': true});
      return jsonEncode(ownRecSnapshot());
    };
    await openRecommendations(tester);
    await waitRecReady(tester);
    expect(find.text('Same detail recommendation'), findsOneWidget);
    expect(find.textContaining('Cloudflare'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('own recommendation browser shows load-more and handles tap',
      (tester) async {
    platform.controller.snapshot = ownRecSnapshot(more: true);
    await openRecommendations(tester);
    await waitRecReady(tester);
    expect(find.text('Same detail recommendation'), findsOneWidget);
    expect(find.byTooltip('加载更多推荐'), findsOneWidget);
    await tester.tap(find.byTooltip('加载更多推荐'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
  });

  testWidgets('completed empty own recommendations display without a timeout',
      (tester) async {
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'ready': 'complete',
      'cards': 0,
      'hasListHost': true,
      'loading': false,
      'empty': true,
      'more': false,
      'html': '',
    };
    await openRecommendations(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 9)));
    await poll(tester, 4);
    expect(find.text('暂无推荐'), findsOneWidget);
    expect(find.textContaining('超时'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('browse keeps reading after an incomplete first list snapshot',
      (tester) async {
    var reads = 0;
    platform.controller.javascriptResult = (source) {
      if (source != missAvBrowseSnapshot) {
        return jsonEncode(platform.controller.snapshot);
      }
      reads++;
      return jsonEncode({
        'url': 'https://missav.ai/cn',
        'ready': 'complete',
        'cards': 1,
        'html': reads < 5
            ? '<article>Unrecognized card</article>'
            : recommendationHtml,
        'loading': false,
        'hasListHost': true,
        'more': false,
      });
    };
    await open(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 8);
    expect(reads, greaterThanOrEqualTo(5));
    expect(find.text('Same detail recommendation'), findsOneWidget);
    expect(find.text('无法解析影片列表'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('recommendations skip skeleton cards and fall back to tag feed',
      (tester) async {
    // Skeleton cards rendered from 29 empty placeholder {} items have
    // href="javascript:;" — they must not count as real cards.
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'ready': 'complete',
      'cards': 0,
      'hasListHost': true,
      'loading': false,
      'more': false,
      'html':
          '<div class="thumbnail group"><a href="javascript:;">undefined</a></div>',
    };
    var fallbackCalls = 0;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: CustomScrollView(slivers: [
          MissAvBrowseBody(
              path: '/cn/ssis-001',
              rendered: true,
              asSliver: true,
              excludeVideoId: 'ssis-001',
              network: network,
              fallbackTags: const [
                MissAvLink('VR', 'https://missav.ai/cn/genres/vr',
                    kind: 'genres')
              ],
              fallbackListLoader: (path, page) async {
                fallbackCalls++;
                return Res<List<MissAvVideoBrief>>([
                  MissAvVideoBrief(
                      id: 'ssis-777', title: 'Tag Related Video', cover: '')
                ]);
              })
        ]))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    // Advance past the 9s Recommbee grace period on wall clock.
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 10)));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(fallbackCalls, greaterThanOrEqualTo(1));
    expect(find.text('Tag Related Video'), findsOneWidget);
    expect(find.textContaining('超时'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'own recommendation browser is opacity-hidden behind Flutter list',
      (tester) async {
    platform.controller.snapshot = {'pending': true};
    await openRecommendations(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    final browsers = find.byType(InAppWebView);
    expect(browsers, findsOneWidget);
    final opacity = find.ancestor(of: browsers, matching: find.byType(Opacity));
    expect(opacity, findsWidgets);
    final opacityWidget = tester.widget<Opacity>(opacity.first);
    expect(opacityWidget.opacity, 0,
        reason: 'native WebView must never paint over recommendation cards');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('history detail starts with native browser rather than Dio',
      (tester) async {
    expect(network.browserSessions!.forSource(network.source!), isNull);
    await tester.pumpWidget(
        MaterialApp(home: MissAvVideoPage(id: 'ssis-001', network: network)));
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
    expect(find.byType(MissAvRenderedDetail), findsOneWidget);
    expect(platform.creations, 1);
    expect(platform.controller.requests, isEmpty);
    final shield = find.ancestor(
        of: find.byKey(const Key('fixture-browser')),
        matching: find.byType(IgnorePointer));
    expect(tester.widget<IgnorePointer>(shield.first).ignoring, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rendered detail retains verified transport for detail actions',
      (tester) async {
    MissAvVideo? video;
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'html': '<meta property="og:title" content="Rendered detail">',
    };
    await tester.pumpWidget(MaterialApp(
        home: MissAvRenderedDetail(
            id: 'https://missav.ai/en/ssis-001',
            network: network,
            onDetail: (value) => video = value,
            onError: (error) => fail(error))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(video?.brief.title, 'Rendered detail');
    final connection = network.browserSessions!.forSource(network.source!);
    expect(connection, isNotNull);
    expect(connection!.readMedia, isNotNull);
    expect(connection.readRecommendations, isNotNull);
    expect(platform.creations, 1);
    await tester.pumpWidget(const SizedBox());
    expect(network.browserSessions!.forSource(network.source!), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'detail challenge releases its browser for independent verification',
      (tester) async {
    platform.controller.snapshot = {'challenge': true};
    await tester.pumpWidget(
        MaterialApp(home: MissAvVideoPage(id: 'ssis-001', network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    final native = tester.widget<InAppWebView>(find.byType(InAppWebView));
    expect(
        RegExp(native
                .platform.params.initialSettings!.regexToAllowSyncUrlLoading!)
            .hasMatch(
                'https://missav.ai/cdn-cgi/challenge-platform/h/g/flow/x'),
        isTrue);
    await poll(tester, 6);
    expect(find.byType(MissAvRenderedDetail), findsNothing);
    expect(find.byKey(const Key('fixture-browser')), findsNothing);
    expect(find.text('需要进行Cloudflare验证'), findsOneWidget);
    expect(platform.controller.stops, greaterThan(0));
    final error = tester.widget<NetworkError>(find.byType(NetworkError));
    expect(CloudflareException.fromString(error.message)?.url,
        'https://missav.ai/cn/ssis-001');
    expect(network.browserSessions!.forSource(network.source!), isNull);
    platform.controller.snapshot = {'pending': true};
    final reads = platform.controller.evaluations.length;
    await poll(tester, 40);
    expect(platform.controller.evaluations, hasLength(reads));
    expect(platform.creations, 1);
    expect(platform.controller.navigations, isEmpty);
    error.retry!();
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
    expect(platform.creations, 2);
    expect(find.byType(MissAvRenderedDetail), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  test('download reuses the mounted detail media address', () async {
    var reads = 0;
    network.browserSessions!.attach(MissAvBrowserConnection(
        owner: Object(),
        source: network.source!,
        isCurrent: () => network.available,
        readMedia: (id) async {
          expect(id, 'ssis-001');
          reads++;
          return 'https://cdn.example/current/playlist.m3u8';
        },
        fetch: (_) async =>
            throw StateError('No extra HTTP request expected')));
    expect(
        await resolveMissAvMedia(
            network, 'https://missav.ai/cn/ssis-001', CancelToken()),
        'https://cdn.example/current/playlist.m3u8');
    expect(reads, 1);
    expect(platform.creations, 0);
  });

  test('cancelled media resolution does not start another browser', () async {
    final token = CancelToken()..cancel();
    await expectLater(
        resolveMissAvMedia(network, 'https://missav.ai/cn/ssis-001', token),
        throwsStateError);
    expect(platform.creations, 0);
  });

  testWidgets(
      'detail recommendations show initial cards and refresh via own browser',
      (tester) async {
    platform.controller.snapshot = ownRecSnapshot();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomScrollView(slivers: [
      const SliverToBoxAdapter(child: Text('Detail fixture')),
      MissAvBrowseBody(
          path: '/cn/ssis-001',
          rendered: true,
          asSliver: true,
          excludeVideoId: 'ssis-001',
          network: network,
          initialVideos: const [
            MissAvVideoBrief(id: 'ssis-001', title: 'Self', cover: ''),
            MissAvVideoBrief(
                id: 'ssis-002', title: 'Initial recommendation', cover: ''),
          ]),
    ]))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    final grid = tester.widget<MissAvGrid>(find.byType(MissAvGrid));
    expect(grid.videos.map((v) => v.id), contains('ssis-002'));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2300)));
    await poll(tester, 6);
    expect(find.text('Same detail recommendation'), findsOneWidget);
    expect(find.textContaining('超时'), findsNothing);
    expect(find.textContaining('CloudflareException'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('standalone favorites starts its own first-party browser',
      (tester) async {
    network.source!.data['account'] = 'web';
    expect(network.browserSessions!.forSource(network.source!), isNull);
    await tester.pumpWidget(MaterialApp(
        home: MissAvBrowsePage(
            path: '/cn/saved', rendered: true, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(platform.creations, 1);
    expect(find.byKey(const Key('fixture-browser')), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rendered favorites checks the document before local login flags',
      (tester) async {
    expect(network.source!.isLogin, isFalse);
    await tester.pumpWidget(MaterialApp(
        home: MissAvBrowsePage(
            path: '/cn/saved', rendered: true, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(platform.creations, 1);
    expect(find.text('Login expired'), findsNothing);
    expect(find.byTooltip('重置站点会话'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('fresh private favorite snapshot avoids a redundant page load',
      (tester) async {
    network.source!.data['account'] = 'web';
    await MissAvFavoriteCache(network.source!).write('/cn/saved', [
      const MissAvVideoBrief(
          id: 'ssis-001', title: 'Cached favorite', cover: '')
    ]);
    await tester.pumpWidget(MaterialApp(
        home: MissAvBrowsePage(
            path: '/cn/saved', rendered: true, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(find.text('Cached favorite'), findsOneWidget);
    expect(platform.creations, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'playback marker needs advancing media and survives a later pause',
      (tester) async {
    final snapshot = platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'initialized': true,
      'ready': true,
      'paused': true,
      'currentTime': 5.0,
      'duration': 1000,
      'width': 1280,
      'height': 720,
    };
    const video = MissAvVideo(
        brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
        url: 'https://missav.ai/cn/ssis-001');
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvPlayerPage(video: video, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
    }
    final store = MissAvPlaybackStore(network.source!);
    expect(store.readCheckpoint('ssis-001')?.played, isNot(true));
    expect(find.byTooltip('前进 10 秒'), findsNothing,
        reason: 'seek controls live in Plyr, not in the title bar');
    snapshot['seekRevision'] = 1;
    snapshot['currentTime'] = 500.0;
    snapshot['paused'] = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(store.readCheckpoint('ssis-001')?.played, isNot(true));
    snapshot['currentTime'] = 501.0;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(store.readCheckpoint('ssis-001')!.played, isTrue);
    snapshot['paused'] = true;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(store.readCheckpoint('ssis-001')!.played, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(1280, 800)]) {
    testWidgets('compact player title and settings menu fit $size',
        (tester) async {
      platform.controller.snapshot = {
        'url': 'https://missav.ai/cn/ssis-001',
        'initialized': true,
        'ready': true,
        'paused': true,
      };
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final title = List.filled(30, 'Long video title').join(' ');
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(
              splashFactory: NoSplash.splashFactory,
              appBarTheme:
                  const AppBarTheme(titleTextStyle: TextStyle(fontSize: 20))),
          home: MissAvPlayerPage(
              video: MissAvVideo(
                  brief:
                      MissAvVideoBrief(id: 'ssis-001', title: title, cover: ''),
                  url: 'https://missav.ai/cn/ssis-001'),
              network: network)));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      final label = tester.widget<Text>(find.text(title));
      expect(label.style?.fontSize, 16);
      expect(label.maxLines, 2);
      expect(label.overflow, TextOverflow.ellipsis);
      expect(find.byTooltip('更多'), findsOneWidget);
      expect(find.byTooltip('播放设置'), findsNothing);
      expect(find.byTooltip('字幕设置'), findsNothing);
      await openPlayerOptions(tester, '播放设置');
      expect(find.text('播放速度'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  for (final checkpoint in [0, 5000, 120000, 970000, 980000, 1000000]) {
    testWidgets('checkpoint $checkpoint restores playback without a prompt',
        (tester) async {
      await MissAvPlaybackStore(network.source!)
          .saveCheckpoint('ssis-001', checkpoint.toDouble(), 1000000);
      final snapshot = platform.controller.snapshot = {
        'url': 'https://missav.ai/cn/ssis-001',
        'initialized': true,
        'ready': true,
        'paused': false,
        'currentTime': 4,
        'duration': 1000,
        'qualities': [480, 720],
        'width': 1280,
        'height': 720,
      };
      final seeks = <double>[];
      platform.controller.javascriptResult = (source) {
        final command =
            RegExp(r'\)\("(seekTo|play|pause)",(.*)\)$').firstMatch(source);
        if (command == null) return null;
        if (command[1] == 'seekTo') {
          final position = (jsonDecode(command[2]!) as num).toDouble();
          seeks.add(position);
          snapshot['currentTime'] = position;
        } else {
          snapshot['paused'] = command[1] == 'pause';
        }
        return true;
      };
      const video = MissAvVideo(
          brief: MissAvVideoBrief(
              id: 'ssis-001', title: 'Playback fixture', cover: ''),
          url: 'https://missav.ai/cn/ssis-001');
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: MissAvPlayerPage(video: video, network: network)));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      final expected = switch (checkpoint) {
        5000 => 5.0,
        120000 => 120.0,
        970000 => 970.0,
        980000 => 980.0,
        _ => 0.0,
      };
      expect(find.text('继续播放？'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(snapshot['currentTime'], expected);
      expect(snapshot['paused'], isFalse);
      expect(
          MissAvPlaybackStore(network.source!)
              .readCheckpoint('ssis-001')!
              .positionMs,
          expected * 1000);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(seeks, [expected], reason: 'do not restore again on each poll');
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('HLS applies shared audio before play and remembers menu mute',
      (tester) async {
    final preferences = await VideoPlayerPreferences.load();
    preferences.saveVolume(0.35);
    preferences.saveSpeed(0.5);
    const video = MissAvVideo(
        brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
        url: 'https://missav.ai/cn/ssis-001');
    final engine = FlutterQjs();
    addTearDown(() {
      engine.close();
      engine.port.close();
    });
    engine.evaluate('''
      const location={origin:'https://missav.ai',href:'https://missav.ai/cn/ssis-001'};
      const source='https://media.test/fixture.m3u8';
      const performance={getEntriesByType:()=>[]};
      const URL=class {constructor(){this.protocol='https:';}};
      const window={addEventListener(){}};
      const document={title:'Player',readyState:'complete',querySelectorAll:()=>[],
        documentElement:{style:{setProperty(){}}},
        querySelector:selector=>selector==='video.player'?media:null,
        createElement:()=>({remove(){}}),head:{appendChild(){}},addEventListener(){}};
      const starts=[];
      const media={volume:1,muted:false,paused:false,readyState:4,duration:100,pause(){},
        style:{},addEventListener(){},getBoundingClientRect:()=>({width:640,height:360}),
        closest:()=>null,canPlayType:()=>true,play(){starts.push([this.muted,this.volume]);}};
    ''');
    platform.controller.javascriptResult = (source) => engine.evaluate(source);
    Future<void> start() async {
      await tester.pumpWidget(
          MaterialApp(home: MissAvPlayerPage(video: video, network: network)));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
    }

    await start();
    expect(engine.evaluate('media.playbackRate'), 0.5);
    expect(engine.evaluate('media.volume'), 0.35);
    await openPlayerOptions(tester, '静音');
    expect(engine.evaluate('media.muted'), true);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await (await SharedPreferences.getInstance()).reload();
    engine.evaluate(
        'delete window.__picaMissAvPlayer;media.muted=false;media.volume=1;starts.length=0;');
    await start();
    expect(jsonDecode(engine.evaluate('JSON.stringify(starts)') as String),
        allOf(isNotEmpty, everyElement(equals([true, 0.35]))),
        reason: 'both autoplay and checkpoint resume must start muted');
    await openPlayerOptions(tester, '取消静音');
    expect(engine.evaluate('media.muted'), false);
    expect((await VideoPlayerPreferences.load()).volume, 0.35);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('player episode controls and buffering follow real media intent',
      (tester) async {
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'initialized': true,
      'ready': true,
      'paused': false,
      'duration': 1000,
    };
    String? pageUi;
    platform.controller.javascriptResult = (source) {
      if (source.startsWith('(() => {\n  const gate=')) pageUi = source;
      return null;
    };
    const video = MissAvVideo(
        brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
        url: 'https://missav.ai/cn/ssis-001',
        links: [
          MissAvLink('Series', '/cn/series/series', kind: 'series')
        ],
        recommendations: [
          MissAvVideoBrief(id: 'ssis-002', title: 'Unordered', cover: '')
        ]);
    await tester.pumpWidget(
        MaterialApp(home: MissAvPlayerPage(video: video, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(pageUi, isNotNull);
    final engine = FlutterQjs();
    try {
      final result = jsonDecode(engine.evaluate('''(() => {
        const listeners={};
        const element=()=>({attrs:{},styles:{},disabled:false,
          setAttribute(key,value){this.attrs[key]=value;},
          getAttribute(key){return this.attrs[key]||null;},
          style:{setProperty(key,value){this.owner.styles[key]=value;},
            removeProperty(key){delete this.owner.styles[key];}}});
        const node=()=>{const value=element();value.style.owner=value;return value;};
        const children=[];
        for(const offset of ['-10','10']){
          const value=node();value.attrs['data-pica-seek']=offset;
          value.replaceWith=next=>{children[children.indexOf(value)]=next;};children.push(value);
        }
        const play=node(),overlay=node(),volume=node(),classes=new Set();
        const svgIcon={style:{visibility:''}};
        overlay.querySelector=()=>svgIcon;
        const bar={querySelector(selector){
          if(selector==='.plyr__volume')return volume;
          return children.find(child=>selector.includes('data-pica-seek="'+child.attrs['data-pica-seek']+'"') ||
            selector.includes('data-plyr="'+child.attrs['data-plyr']+'"'))||null;
        }};
        const created=[], headAppends=[], hostChildren=[];
        const head={appendChild(el){headAppends.push(el);return el;}};
        const host={querySelector:selector=>selector.startsWith(':scope > .pica-missav-buffer-spinner')?(hostChildren[0]||null):bar,
          querySelectorAll:selector=>selector==='.plyr__control--overlaid'?[overlay]:[play],
          appendChild(el){hostChildren.push(el);return el;},
          classList:{toggle(name,on){if(on)classes.add(name);else classes.delete(name);}},
          contains(){return true;}};
        const video={readyState:4,paused:false,closest:()=>host,
          addEventListener(event,fn){(listeners[event]??=[]).push(fn);}};
        const state={video,controlsVisible:true,
          renderControls(){}};
        const window={__picaMissAvPlayer:state,__picaMissAvDocumentState:()=>({})};
        const document={head,getElementById:()=>null,createElement:()=>{
          const el=node();
          el.remove=()=>{const i=hostChildren.indexOf(el);if(i>=0)hostChildren.splice(i,1);};
          el.style={cssText:'',setProperty(k,v){el.styles[k]=v;}};
          el.innerHTML='';
          created.push(el);
          return el;
        }};
        const emit=event=>{for(const fn of listeners[event]||[])fn();};
        $pageUi;
        const episodes=children.map(child=>({name:child.attrs['data-pica-episode'],
          disabled:child.disabled,label:child.attrs['aria-label'],seek:child.attrs['data-pica-seek']||null}));
        const initial={label:play.attrs['aria-label']};
        video.readyState=2;emit('waiting');
        const waiting={label:play.attrs['aria-label'],pressed:play.attrs['aria-pressed']};
        const overlayWaiting=overlay.styles.display;
        const spinnerCount=hostChildren.length;
        $pageUi;
        const spinnerStable=hostChildren.length;
        emit('stalled');
        const stalled=true;
        video.paused=true;emit('pause');
        const paused={label:play.attrs['aria-label'],pressed:play.attrs['aria-pressed']};
        video.readyState=4;emit('canplay');
        const readyPaused={label:play.attrs['aria-label']};
        video.paused=false;emit('playing');emit('play');
        const playing={label:play.attrs['aria-label'],playing:classes.has('plyr--playing')};
        $pageUi;
        return JSON.stringify({episodes,initial,waiting,stalled,paused,readyPaused,playing,
          overlayWaiting,overlayPlaying:overlay.styles.display||null,
          spinnerCount,spinnerStable,bufferingClasses:[...classes],
          volume:volume.styles,count:children.length});
      })()''') as String) as Map;
      expect(result['episodes'], [
        {'name': 'previous', 'disabled': true, 'label': '上一集', 'seek': null},
        {'name': 'next', 'disabled': true, 'label': '下一集', 'seek': null},
      ]);
      expect(result['initial'], {'label': '暂停'});
      expect(result['waiting'], {'label': '暂停', 'pressed': 'true'});
      expect(result['stalled'], isTrue);
      expect(result['overlayWaiting'], isNull);
      expect(result['spinnerCount'], 1);
      expect(result['spinnerStable'], 1);
      expect(
          result['bufferingClasses'], isNot(contains('pica-missav-buffering')));
      expect(result['overlayPlaying'], isNull);
      expect(result['paused'], {'label': '播放', 'pressed': 'false'});
      expect(result['readyPaused'], {'label': '播放'});
      expect(result['playing'], {'label': '暂停', 'playing': true});
      expect(result['volume']['max-width'], '120px');
      expect(result['volume']['min-width'], '96px');
      expect(result['count'], 2,
          reason: 'repeated probes must not add controls');
    } finally {
      engine.close();
      engine.port.close();
    }
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'fullscreen restores normal orientation after using a saved preference',
      (tester) async {
    final previousTarget = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousTarget;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await MissAvPlaybackStore(network.source!).savePreferences(
        const MissAvPlaybackPreferences(fullscreenOrientation: 'portrait'));
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'initialized': true,
      'ready': true,
      'paused': true,
      'duration': 1000,
    };
    const video = MissAvVideo(
        brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
        url: 'https://missav.ai/cn/ssis-001');
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvPlayerPage(video: video, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全屏'));
    await tester.pumpAndSettle();
    final orientations = calls.where(
        (call) => call.method == 'SystemChrome.setPreferredOrientations');
    expect(orientations.last.arguments,
        ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(orientations.last.arguments,
        DeviceOrientation.values.map((value) => value.toString()).toList());
    expect(find.byType(AppBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    debugDefaultTargetPlatformOverride = previousTarget;
    expect(tester.takeException(), isNull);
  });

  testWidgets('local SRT subtitles follow playback time and adjustable offset',
      (tester) async {
    final selector = _SubtitleSelector(XFile.fromData(
        utf8.encode('00:00:01,000 --> 00:00:02,000\nLocal subtitle\n\n'
            '00:00:03,000 --> 00:00:03,500\nShort subtitle'),
        path: '/tmp/captions.srt',
        name: 'captions.srt'));
    FileSelectorPlatform.instance = selector;
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'initialized': true,
      'ready': true,
      'paused': false,
      'currentTime': 1.5,
      'duration': 100,
      'qualities': [720],
    };
    const video = MissAvVideo(
        brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
        url: 'https://missav.ai/cn/ssis-001');
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvPlayerPage(video: video, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('加载本地字幕'));
    await tester.pumpAndSettle();

    expect(selector.calls, 1);
    expect(find.text('Local subtitle'), findsOneWidget);
    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('提前 0.5 秒 (-0.5 秒)'));
    await tester.pump();
    expect(find.byKey(const Key('missav-subtitle-overlay')), findsNothing);

    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('延后 0.5 秒 (+0.0 秒)'));
    await tester.pump();
    expect(find.text('Local subtitle'), findsOneWidget);

    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('放大字幕 (24)'));
    await tester.pump();
    final overlay =
        tester.widget<Text>(find.byKey(const Key('missav-subtitle-overlay')));
    expect(overlay.style!.fontSize, 26);
    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('延后 0.5 秒 (+0.5 秒)'));
    await tester.pumpAndSettle();
    for (final option in ['1.50x', '720p', '竖屏']) {
      await openPlayerOptions(tester, '播放设置');
      final target = option == '竖屏'
          ? find.widgetWithText(CheckedPopupMenuItem<String>, option)
          : find.text(option);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      final saved = MissAvPlaybackStore(network.source!).readPreferences();
      expect(saved.subtitleOffsetMs, 500, reason: option);
      expect(saved.subtitleFontSize, 26, reason: option);
      if (option == '竖屏') {
        expect(saved.fullscreenOrientation, 'portrait');
      }
    }
    platform.controller.snapshot['currentTime'] = 3;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byKey(const Key('missav-subtitle-overlay')), findsNothing);
    platform.controller.snapshot['currentTime'] = 3.75;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.text('Short subtitle'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全屏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('字幕设置'), findsNothing);
    await openPlayerOptions(tester, '字幕设置');
    await tester.tap(find.text('移除字幕'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('missav-subtitle-overlay')), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  for (final leavePage in [false, true]) {
    testWidgets(
        'subtitle picker safely handles ${leavePage ? 'a late selection' : 'cancellation'}',
        (tester) async {
      final pending = Completer<XFile?>();
      final selector = _SubtitleSelector(null, pending: pending.future);
      FileSelectorPlatform.instance = selector;
      platform.controller.snapshot = {
        'url': 'https://missav.ai/cn/ssis-001',
        'initialized': true,
        'ready': true,
        'paused': true,
        'currentTime': 0,
        'duration': 100,
      };
      const video = MissAvVideo(
          brief: MissAvVideoBrief(id: 'ssis-001', title: 'Player', cover: ''),
          url: 'https://missav.ai/cn/ssis-001');
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: MissAvPlayerPage(video: video, network: network)));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await openPlayerOptions(tester, '字幕设置');
      await tester.tap(find.text('加载本地字幕'));
      await tester.pumpAndSettle();
      expect(selector.calls, 1);
      if (leavePage) await tester.pumpWidget(const SizedBox());
      pending.complete(leavePage
          ? XFile.fromData(
              utf8.encode('00:00:00,000 --> 00:00:01,000\nLate subtitle'),
              path: '/tmp/late.srt')
          : null);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('missav-subtitle-overlay')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'logout removes old browsers and rebuilds an anonymous favorites page',
      (tester) async {
    network.source!.data['account'] = 'web';
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvBrowsePage(
            path: '/cn/saved', rendered: true, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(platform.creations, 1);
    final pending = network.logout(clearNativeCookies: (_, __) async => []);
    await tester.pump();
    await pending;
    await tester.pump();
    expect(find.byKey(const Key('fixture-browser')), findsNothing);
    expect(find.byTooltip('收藏操作'), findsOneWidget);
    expect(find.text('网页登录'), findsNothing);
    await tester.tap(find.byTooltip('收藏操作'));
    await tester.pumpAndSettle();
    expect(find.text('网页登录'), findsOneWidget);
    expect(network.source!.isLogin, isFalse);
    expect(find.text('漫画源已关闭或已变更'), findsNothing);
    expect(platform.creations, 1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  for (final path in ['/cn', '/cn/saved']) {
    testWidgets('$path challenge stops inline verification and waits for retry',
        (tester) async {
      platform.controller.snapshot = {
        'challenge': true,
        'url': 'https://missav.ai$path'
      };
      await open(tester, path: path);
      await poll(tester, 5);
      expect(find.byKey(const Key('fixture-browser')), findsNothing);
      expect(find.text('需要进行Cloudflare验证'), findsOneWidget);
      expect(platform.controller.stops, greaterThan(0));
      final error = tester.widget<NetworkError>(find.byType(NetworkError));
      expect(CloudflareException.fromString(error.message)?.url,
          'https://missav.ai$path');
      expect(platform.creations, 1);
      final reads = platform.controller.evaluations.length;
      await poll(tester, 40);
      expect(platform.controller.evaluations, hasLength(reads));
      expect(platform.creations, 1);
      expect(find.text('页面数据加载超时'), findsNothing);
      platform.controller.snapshot = {'pending': true};
      error.retry!();
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
      expect(platform.creations, 2);
      expect(find.byKey(const Key('fixture-browser')), findsOneWidget);
      expect(find.text('需要进行Cloudflare验证'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('HTTP 451 advises switching proxy route with retry available',
      (tester) async {
    platform.controller.snapshot = {'error': 'HTTP 451'};
    await open(tester);
    await poll(tester, 5);
    expect(find.textContaining('建议切换代理线路'), findsOneWidget);
    expect(find.textContaining('HTTP 451'), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'gateway failure is reported directly without a verification loop',
      (tester) async {
    platform.controller.snapshot = {'error': 'HTTP 502'};
    await open(tester);
    await poll(tester, 2);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('first detail request executes in the rendered list browser',
      (tester) async {
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn',
      'ready': 'interactive',
      'cards': 0,
      'sdkReady': true,
      'html': '',
      'more': false
    };
    await open(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 4);
    final result = await network.getDetail('ssis-001');
    expect(result.error, isFalse);
    expect(result.data.brief.title, 'Browser detail');
    expect(platform.controller.requests, hasLength(1));
    expect(platform.controller.requests.single['method'], 'GET');
    expect(platform.controller.requests.single['url'],
        'https://missav.ai/cn/ssis-001');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  Future<void> openPlayer(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: MissAvPlayerPage(
            video: const MissAvVideo(
                brief: MissAvVideoBrief(
                    id: 'ssis-001', title: 'Fixture', cover: ''),
                url: 'https://missav.ai/cn/ssis-001'),
            network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  testWidgets(
      'player challenge releases its browser and waits for verification',
      (tester) async {
    platform.controller.snapshot = {'challenge': true};
    await openPlayer(tester);
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('需要进行Cloudflare验证'), findsOneWidget);
    expect(find.byKey(const Key('fixture-browser')), findsNothing);
    expect(platform.controller.stops, greaterThan(0));
    final error = tester.widget<NetworkError>(find.byType(NetworkError));
    expect(CloudflareException.fromString(error.message)?.url,
        'https://missav.ai/cn/ssis-001');
    expect(platform.creations, 1);
    final reads = platform.controller.evaluations.length;
    await poll(tester, 40);
    expect(platform.controller.evaluations, hasLength(reads));
    expect(platform.creations, 1);
    platform.controller.snapshot = {'initialized': true, 'ready': false};
    error.retry!();
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    expect(platform.creations, 2);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('player 502 is an HTTP failure, not a verification prompt',
      (tester) async {
    platform.controller.snapshot = {'error': 'HTTP 502'};
    await openPlayer(tester);
    await poll(tester, 2);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

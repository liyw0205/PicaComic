import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/favorite_cache.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/playback_store.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/missav/player_page.dart';
import 'package:pica_comic/pages/missav/tile.dart';
import 'package:pica_comic/tools/translations.dart';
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

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: MissAvBrowseBody(
                path: '/cn', rendered: true, network: network))));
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

  testWidgets(
      'detail recommendations use dynamic cards in the outer scroll view',
      (tester) async {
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
    expect(platform.creations, 1);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byTooltip('时长筛选'), findsNothing);
    final grid = tester.widget<MissAvGrid>(find.byType(MissAvGrid));
    expect(grid.videos.map((v) => v.id), ['ssis-002']);
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/ssis-001',
      'ready': 'complete',
      'cards': 0,
      'html': '',
      'sdkReady': true,
      'more': false,
    };
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 4);
    expect(find.text('暂无推荐'), findsOneWidget);
    expect(platform.creations, 1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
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
    await tester.tap(find.byTooltip('前进 10 秒'));
    await tester.pump();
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

  for (final resume in [true, false]) {
    testWidgets('resume choice $resume uses an absolute local seek command',
        (tester) async {
      await MissAvPlaybackStore(network.source!)
          .saveCheckpoint('ssis-001', 120000, 1000000);
      platform.controller.snapshot = {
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

      expect(find.text('继续播放？'), findsOneWidget);
      expect(
          platform.controller.evaluations
              .any((source) => source.contains('("pause",null)')),
          isTrue);
      await tester.tap(find.text(resume ? '继续播放' : '从头播放'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(
          platform.controller.evaluations.any((source) =>
              source.contains(resume ? '("seekTo",120.0)' : '("seekTo",0.0)')),
          isTrue);
      expect(find.text('继续播放？'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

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
    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载本地字幕'));
    await tester.pumpAndSettle();

    expect(selector.calls, 1);
    expect(find.text('Local subtitle'), findsOneWidget);
    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提前 0.5 秒 (-0.5 秒)'));
    await tester.pump();
    expect(find.byKey(const Key('missav-subtitle-overlay')), findsNothing);

    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('延后 0.5 秒 (+0.0 秒)'));
    await tester.pump();
    expect(find.text('Local subtitle'), findsOneWidget);

    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放大字幕 (24)'));
    await tester.pump();
    final overlay =
        tester.widget<Text>(find.byKey(const Key('missav-subtitle-overlay')));
    expect(overlay.style!.fontSize, 26);
    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('延后 0.5 秒 (+0.5 秒)'));
    await tester.pumpAndSettle();
    for (final option in ['1.50x', '720p', '竖屏']) {
      await tester.tap(find.byTooltip('播放设置'));
      await tester.pumpAndSettle();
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
    expect(find.byTooltip('字幕设置'), findsOneWidget);
    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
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
      await tester.tap(find.byTooltip('字幕设置'));
      await tester.pumpAndSettle();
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

  testWidgets('verification stays in the same interactive browser and recovers',
      (tester) async {
    platform.controller.snapshot = {
      'challenge': true,
      'url': 'https://missav.ai/cn'
    };
    await open(tester);
    await poll(tester, 5);
    final shield = find.ancestor(
        of: find.byKey(const Key('fixture-browser')),
        matching: find.byType(IgnorePointer));
    expect(tester.widget<IgnorePointer>(shield.first).ignoring, isFalse);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    expect(platform.creations, 1);
    await poll(tester, 40);
    expect(find.text('页面数据加载超时'), findsNothing);
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn',
      'ready': 'interactive',
      'cards': 0,
      'sdkReady': true,
      'html': '',
      'more': false
    };
    await poll(tester, 1);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 8);
    expect(find.text('没有结果'), findsOneWidget);
    expect(platform.creations, 1);
    expect(tester.widget<IgnorePointer>(shield.first).ignoring, isTrue);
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

  testWidgets('player verification keeps its browser and exposes it to input',
      (tester) async {
    platform.controller.snapshot = {'challenge': true};
    await openPlayer(tester);
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    expect(platform.creations, 1);
    platform.controller.snapshot = {'initialized': true, 'ready': false};
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(platform.creations, 1);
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

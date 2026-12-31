import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';
import 'package:pica_comic/pages/history_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';

class _Favorites extends LocalFavoritesManager {
  _Favorites() : super.create();
  @override
  Future<void> addComic(String folder, FavoriteItem comic,
          [int? order, bool downloadCover = true]) =>
      super.addComic(folder, comic, order, false);
}

class _PendingWatchStore extends R34WatchStore {
  _PendingWatchStore() : super('unused');
  final pending = Completer<R34WatchState?>();
  @override
  Future<R34WatchState?> read(String id) => pending.future;
}

void main() {
  late Directory dataRoot;
  late Directory root;
  late DownloadManager manager;
  late HistoryManager history;
  late _Favorites favorites;
  late R34WatchStore store;
  late FakeR34Network network;
  late FakeR34Platform platform;
  late List<String> oldSettings;
  late List<ComicSource> oldSources;
  late String? oldDownloadPath;
  late VideoPlayerPlatform oldPlatform;
  late GlobalKey<NavigatorState>? oldNavigator;
  late LocalFavoritesManager? oldFavorites;
  late HistoryManager? oldHistory;
  final players = <R34Playback>[];

  setUpAll(() async {
    dataRoot = await Directory.systemTemp.createTemp('r34-detail-data-');
    App.dataPath = dataRoot.path;
    final translations =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = translations.map((key, value) =>
        MapEntry(key as String, Map<String, String>.from(value as Map)));
  });
  tearDownAll(() => dataRoot.delete(recursive: true));

  setUp(() async {
    root = await dataRoot.createTemp('case-');
    oldSettings = List.of(appdata.settings);
    appdata.settings[45] = '';
    appdata.settings[50] = 'cn';
    oldSources = ComicSource.sources;
    ComicSource.sources = [];
    oldNavigator = App.mainNavigatorKey;
    oldFavorites = LocalFavoritesManager.cache;
    favorites = _Favorites();
    LocalFavoritesManager.cache = favorites;
    await favorites.init(
        databasePath: '${root.path}/favorites.db', importLegacy: false);
    favorites.createFolder('视频');
    oldHistory = HistoryManager.cache;
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    manager = DownloadManager();
    oldDownloadPath = manager.path;
    await manager.dispose();
    manager.path = root.path;
    appdata.settings[22] = root.path;
    await manager.init();
    // Keep fixture queue additions paused behind an already active head.
    manager.isDownloading = true;
    network = FakeR34Network();
    platform = FakeR34Platform();
    oldPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    store = R34WatchStore('${root.path}/playback.json');
    await File('${root.path}/video.mp4').writeAsBytes([1, 2, 3]);
  });

  tearDown(() async {
    for (final player in players) {
      await player.close();
      player.dispose();
    }
    players.clear();
    await DataMaintenance.waitForIdle();
    await manager.dispose();
    manager.path = oldDownloadPath;
    history.close();
    favorites.close();
    HistoryManager.cache = oldHistory;
    LocalFavoritesManager.cache = oldFavorites;
    appdata.settings = oldSettings;
    ComicSource.sources = oldSources;
    App.mainNavigatorKey = oldNavigator;
    VideoPlayerPlatform.instance = oldPlatform;
    hideAllMessages();
    await root.delete(recursive: true);
  });

  R34Playback buildPlayer(R34WatchState? saved) {
    final player = R34Playback(
        id: '42/fixture',
        localFile: '${root.path}/video.mp4',
        localQuality: '720p',
        initialPosition: saved?.position ?? Duration.zero,
        initialQuality: saved?.quality ?? '',
        initialSpeed: saved?.speed ?? 1,
        allowNetwork: false,
        platform: platform);
    players.add(player);
    return player;
  }

  void detailTest(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      await tester.runAsync(() async {
        try {
          await body(tester);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await Future<void>.delayed(Duration.zero);
        }
      });
    });
  }

  Future<void> mount(WidgetTester tester,
      {R34VideoPage? page,
      bool wait = true,
      bool nestedNavigator = false}) async {
    final detail = page ??
        R34VideoPage(
            id: '42/fixture',
            network: network,
            store: store,
            playbackBuilder: buildPlayer);
    final nestedKey = GlobalKey<NavigatorState>();
    final observer = NaviObserver();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (_, child) => OverlayWidget(child!),
        home: nestedNavigator
            ? NaviPane(
                paneItems: [
                    PaneItemEntry(
                        label: 'Explore',
                        icon: Icons.explore_outlined,
                        activeIcon: Icons.explore)
                  ],
                paneActions: const [],
                observer: observer,
                pageBuilder: (_) => Navigator(
                    key: nestedKey,
                    observers: [observer],
                    onGenerateRoute: (_) =>
                        MaterialPageRoute<void>(builder: (_) => detail)))
            : detail));
    App.mainNavigatorKey = nestedNavigator ? nestedKey : App.navigatorKey;
    if (wait) {
      await waitFor(() =>
          history.count(browsing: true) > 0 ||
          find.byKey(const Key('r34-detail-retry')).evaluate().isNotEmpty);
      await tester.pump();
      await tester.pumpAndSettle();
    }
  }

  ButtonStyleButton detailButton(WidgetTester tester, String action) =>
      tester.widget<ButtonStyleButton>(find.descendant(
          of: find.byKey(Key('r34-detail-$action')),
          matching: find.bySubtype<ButtonStyleButton>()));

  Future<R34DownloadedVideo> seedDownload() async {
    final local = R34DownloadedVideo(fixtureVideo(), '720p', 1);
    final directory = Directory('${root.path}/downloaded');
    await directory.create();
    await File('${directory.path}/video.mp4').writeAsBytes([1, 2, 3]);
    final db = sqlite3.open('${root.path}/download.db');
    db.execute('insert into download values (?, ?, ?, ?, ?, ?, ?)', [
      local.id,
      local.name,
      local.subTitle,
      1,
      'downloaded',
      1.0,
      jsonEncode(local.toJson()),
    ]);
    db.dispose();
    return (await manager.getComicOrNull(local.id))! as R34DownloadedVideo;
  }

  detailTest('successful detail is browsing only and selects default 1080p',
      (tester) async {
    network.loader = () async => Res(R34Video(
        id: '42/fixture',
        title: 'Fixture video',
        poster: '',
        sources: fixtureVideo().sources,
        duration: '12:34',
        views: '100',
        added: 'today',
        uploader: const R34Link('Uploader', '/uploader/test'),
        artists: const [R34Link('Artist', '/artist/test')],
        categories: const [R34Link('Category', '/category/test')],
        tags: const [R34Link('Tag', '/tag/test')]));
    await mount(tester);
    expect(find.text('Fixture video'), findsOneWidget);
    expect(find.byType(CustomScrollView), findsOneWidget);
    for (final label in ['Uploader', 'Artist', 'Category', 'Tag']) {
      await tester.scrollUntilVisible(find.text(label), 160,
          scrollable: find.byType(Scrollable).first);
      expect(find.text(label), findsOneWidget);
    }
    expect(history.count(), 0);
    expect(history.getPage(browsing: true).single.target,
        'rule34video:42/fixture');
    final quality = tester.widget<DropdownButton<String>>(
        find.byKey(const Key('r34-download-quality')));
    expect(quality.value, '1080p');
  });

  detailTest('failed details retry without creating premature browsing history',
      (tester) async {
    network.loader = () async => const Res.error('offline');
    await mount(tester, wait: false);
    await waitFor(() => network.requests == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('视频加载失败'), findsOneWidget);
    expect(history.count(browsing: true), 0);
    network.loader = null;
    await tester.tap(find.byKey(const Key('r34-detail-retry')));
    await waitFor(() => history.count(browsing: true) == 1);
    await tester.pumpAndSettle();
    expect(find.text('Fixture video'), findsOneWidget);
  });

  detailTest('disposed detail cancels its request and ignores late metadata',
      (tester) async {
    final gate = Completer<Res<R34Video>>();
    network.loader = () => gate.future;
    await mount(tester, wait: false);
    await waitFor(() => network.requests == 1);
    await tester.pumpWidget(const SizedBox());
    expect(network.tokens.single.isCancelled, isTrue);
    gate.complete(Res(fixtureVideo()));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(history.count(browsing: true), 0);
  });

  detailTest('refresh failure preserves the current detail and browsing record',
      (tester) async {
    await mount(tester);
    network.loader = () async => const Res.error('offline');
    await tester.tap(find.byTooltip('刷新'));
    await waitFor(() => network.requests == 2);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('Fixture video'), findsOneWidget);
    expect(find.text('视频加载失败'), findsOneWidget);
    expect(history.count(), 0);
    expect(history.count(browsing: true), 1);
  });

  detailTest(
      'local detail works with the source disabled and never requests the site',
      (tester) async {
    final local = await seedDownload();
    await mount(tester,
        page: R34VideoPage(
            id: local.video.id,
            cover: 'https://rule34video.com/uncached-offline-cover.jpg',
            network: network,
            downloaded: local,
            allowNetwork: false,
            store: store));
    expect(find.text('Fixture video'), findsOneWidget);
    expect(network.requests, 0);
    expect(find.byType(AnimatedImage), findsNothing);
    expect(detailButton(tester, 'download').onPressed, isNull);
    expect(history.count(), 0);
  });

  detailTest(
      'off-on activation cannot revive a pending detail or browsing record',
      (tester) async {
    final source = ComicSource.builtIn
        .firstWhere((source) => source.key == rule34videoKey);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
    ComicSource.sources = [source];
    final pending = Completer<Res<String>>();
    var calls = 0;
    final client = Rule34VideoNetwork.forSource(source, pageLoader: (_, __) {
      calls++;
      return pending.future;
    });
    await mount(tester,
        wait: false,
        page: R34VideoPage(id: '42/fixture', network: client, store: store));
    await waitFor(() => calls == 1);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
    pending.complete(const Res('''<h1 class="title_video">Stale fixture</h1>
<script>var flashvars = { video_url: 'https://media.test/video.mp4',
video_url_text: '720p', preview_url: '' };</script>'''));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('Stale fixture'), findsNothing);
    expect(history.count(browsing: true), 0);
    expect(find.text(Rule34VideoNetwork.unavailableMessage), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-detail-retry')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(history.count(browsing: true), 0);
  });

  detailTest(
      'favorite dialog uses the original local folder and persists metadata',
      (tester) async {
    network.loader = () async => Res(R34Video(
        id: '42/fixture',
        title: 'Fixture video',
        poster: '',
        sources: fixtureVideo().sources,
        duration: '02:00',
        artists: const [R34Link('Artist', '/artist/fixture/')],
        tags: const [R34Link('Tag', '/tags/fixture/')]));
    await mount(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('r34-detail-favorite')));
    await tester.pumpAndSettle();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(find.byType(FavoriteComicWidget), findsOneWidget);
    await tester.tap(find.text('视频'));
    await tester.pumpAndSettle();
    final button = tester.widget<Button>(find.byType(Button).last);
    button.onPressed();
    await waitFor(() => favorites.getAllComics('视频').isNotEmpty);
    await DataMaintenance.waitForIdle();
    final rows = favorites.getAllComics('视频');
    expect(rows.single.type.key, rule34videoSourceId);
    expect(rows.single.target, '42/fixture');
    expect(rows.single.author, 'Artist');
    expect(rows.single.tags, ['Artist', 'Tag']);
    expect(rows.single.toDownloadId(), 'rule34video-42');
    expect(history.count(), 0);
  });

  detailTest(
      'download controls enqueue one original video task with selected quality',
      (tester) async {
    await mount(tester);
    expect(find.byKey(const Key('r34-appbar-download')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('r34-detail-download')));
    final quality = tester.widget<DropdownButton<String>>(
        find.byKey(const Key('r34-download-quality')));
    quality.onChanged!('720p');
    await tester.pump();
    await tester.tap(find.byKey(const Key('r34-detail-download')));
    await tester.tap(find.byKey(const Key('r34-detail-download')));
    await manager.persistQueueForTesting();
    expect(manager.downloading, hasLength(1));
    final task = manager.downloading.single as R34VideoDownloadingItem;
    expect(task.id, 'rule34video-42');
    expect(task.quality, '720p');
    expect(jsonEncode(task.toMap()), isNot(contains('token=secret')));
  });

  detailTest('R34DetailContent download() forwards and related list paginates',
      (tester) async {
    R34VideoBrief brief(int n) => R34VideoBrief(
        title: 'Related $n',
        cover: '',
        id: '$n/brief',
        duration: '01:00',
        info: '');
    network.loader = () async => Res(R34Video(
        id: '42/fixture',
        title: 'Fixture video',
        poster: '',
        sources: fixtureVideo().sources,
        categories: const [R34Link('Category', '/category/test')]));
    network.listLoader = (path, page) async {
      if (page == 1) {
        // 24 items incl. current video (id 42/fixture) to verify exclusion.
        final items = [
          const R34VideoBrief(
              title: 'Self',
              cover: '',
              id: '42/self',
              duration: '01:00',
              info: ''),
          for (var i = 1; i < 24; i++) brief(i)
        ];
        return Res(items, subData: 2);
      }
      return Res([for (var i = 24; i <= 26; i++) brief(i)], subData: 2);
    };
    await mount(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    await waitFor(() => find.text('相关推荐').evaluate().isNotEmpty);
    await tester.pump();
    // First page has 24 items minus self -> 23 unique items.
    final grid = find.byType(SliverGrid);
    expect(grid, findsOneWidget);
    final gridWidget = tester.widget<SliverGrid>(grid);
    final delegate = gridWidget.delegate as SliverChildBuilderDelegate;
    expect(delegate.childCount, 23);
    expect(find.text('Self'), findsNothing);
    // Scroll to the very bottom so the load-more footer is laid out and tappable.
    for (var i = 0; i < 8; i++) {
      await tester.drag(find.byType(CustomScrollView).first,
          const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const Key('r34-related-more')).evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('r34-related-more')),
        warnIfMissed: false);
    await waitFor(() => network.listPages.contains(2));
    await tester.pumpAndSettle();
    expect(network.listPaths.first, '/category/test');

    // Verify BaseComicPage.download() is no longer an empty shell.
    final detailWidget = tester.widget<BaseComicPage>(find.byWidgetPredicate(
        (w) => w is BaseComicPage, description: 'BaseComicPage'));
    detailWidget.download();
    detailWidget.read(null);
    await waitFor(() => manager.downloading.isNotEmpty);
    expect(manager.downloading.single.id, 'rule34video-42');
  });

  detailTest(
      'obsolete widget click after preference read cannot create a player',
      (tester) async {
    await mount(tester);
    final waiting = _PendingWatchStore();
    final check = Completer<bool>();
    var created = false, opened = false;
    final opening = openR34VideoPlayer(App.globalContext!, fixtureVideo(),
        store: waiting,
        isCurrent: () => check.future,
        onOpened: () => opened = true,
        playbackBuilder: (saved) {
          created = true;
          return buildPlayer(saved);
        });
    waiting.pending.complete(null);
    check.complete(false);
    await opening;
    await tester.pump();
    expect(created, isFalse);
    expect(opened, isFalse);
    expect(find.byType(R34PlayerPage), findsNothing);
    expect(R34PlayerPageState.active, isNull);
  });

  detailTest('resume opens only one player and persists progress when popped',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const saved = R34WatchState(
        id: '42/fixture',
        position: Duration(seconds: 20),
        duration: Duration(seconds: 120),
        quality: '720p',
        speed: 1.5);
    await store.save(saved, store.claim(saved.id));
    await mount(tester, nestedNavigator: true);
    expect(find.text('继续播放 00:20'), findsOneWidget);
    final play = detailButton(tester, 'play').onPressed!;
    play();
    play();
    await waitFor(() => players.isNotEmpty);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(
        () => players.single.value.isInitialized && !players.single.loading);
    await tester.pumpAndSettle();
    expect(platform.seeks.first.$2.inSeconds, 20);
    expect(platform.speeds.last.$2, 1.5);
    final videoRect =
        tester.getRect(find.byKey(const ValueKey('native-player-1')));
    final gestureRect =
        tester.getRect(find.byKey(const Key('r34-video-gestures')));
    final videoTap = Offset(gestureRect.left + 8, gestureRect.top + 8);
    await tester.tapAt(videoTap);
    // The gesture arena waits for the double-tap timeout before accepting a single tap.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.byKey(const Key('r34-seek')), findsNothing);
    expect(tester.getRect(find.byKey(const ValueKey('native-player-1'))),
        videoRect,
        reason: 'hiding the overlay must not resize the video');
    await tester.tapAt(videoTap);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.byKey(const Key('r34-seek')), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('native-player-1'))),
        videoRect,
        reason: 'showing the overlay must not shift the video upward');
    await tester.tap(find.byKey(const Key('r34-fullscreen')));
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    final frame = tester.getRect(find.byType(R34PlayerPage));
    expect(frame, const Rect.fromLTWH(0, 0, 844, 390));
    expect(platform.sources, hasLength(1),
        reason: 'entering fullscreen preserves the native playback session');
    await tester.binding.handlePopRoute();
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.byType(R34PlayerPage), findsOneWidget,
        reason: 'the first back action only exits fullscreen');
    platform.positions[1] = const Duration(seconds: 25);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await waitFor(() => players.single.hasPlayed);
    await tester.pump();
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(NaviPane), findsOneWidget);
    await waitFor(() => history.count() == 1);
    await waitFor(() => platform.disposed.contains(1));
    expect((await store.read('42/fixture'))!.position.inSeconds, 25);
    for (var attempt = 0; attempt < 100; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await tester.pump();
      if (detailButton(tester, 'play').onPressed != null) {
        break;
      }
    }
    expect(detailButton(tester, 'play').onPressed, isNotNull);
    await tester.pumpAndSettle();
    expect(find.text('继续播放 00:25'), findsOneWidget);
    expect(find.byType(R34PlayerPage), findsNothing);
  });

  detailTest(
      'download completed item opens native local playback instead of comic reader',
      (tester) async {
    final local = await seedDownload();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(body: SizedBox())));
    App.mainNavigatorKey = App.navigatorKey;
    final opening = local.read();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(() => platform.played.isNotEmpty);
    await tester.pumpAndSettle();
    expect(platform.sources.single.sourceType, DataSourceType.file);
    expect(platform.sources.single.uri,
        Uri.file(local.filePath(root.path)).toString());
    expect(history.count(), 0);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await opening;
  });

  detailTest(
      'history reopens downloaded video while its source remains disabled',
      (tester) async {
    final local = await seedDownload();
    final visit = History.fromModel(model: local.video, ep: 0, page: 0);
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(body: SizedBox())));
    App.mainNavigatorKey = App.navigatorKey;
    final opening = toComicPageWithHistory(App.globalContext!, visit);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(() => history.count(browsing: true) == 1);
    await tester.pumpAndSettle();
    final page = tester.widget<R34VideoPage>(find.byType(R34VideoPage));
    expect(page.allowNetwork, isFalse);
    expect(page.downloaded!.id, local.id);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await opening;
  });

  detailTest('favorite opens the downloaded video while its source is disabled',
      (tester) async {
    final local = await seedDownload();
    final favorite = FavoriteItem.custom(local.video.toBrief());
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        home: const Scaffold(body: SizedBox())));
    App.mainNavigatorKey = App.navigatorKey;
    expect(favorite.available, isFalse);
    final opening = LocalFavoriteTile(favorite, '视频', () {}, true).readComic();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(() => platform.played.isNotEmpty);
    await tester.pumpAndSettle();
    expect(platform.sources.single.sourceType, DataSourceType.file);
    expect(find.byType(R34PlayerPage), findsOneWidget);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await opening;
  });

  test(
      'favorite downloads use the stable video ID without needing source registration',
      () async {
    final favorite = FavoriteItem.custom(fixtureVideo().toBrief());
    expect(favorite.available, isFalse);
    expect(favorite.type.name, 'Rule34Video');
    favorite.addDownload();
    await manager.persistQueueForTesting();
    final task = manager.downloading.single as R34VideoDownloadingItem;
    expect(task.id, favorite.toDownloadId());
    expect(task.quality, '1080p');
  });

  for (final size in [
    const Size(320, 740),
    const Size(844, 390),
    const Size(1280, 800)
  ]) {
    detailTest('detail controls fit large text at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const saved = R34WatchState(
          id: '42/fixture',
          position: Duration(seconds: 20),
          duration: Duration(seconds: 120),
          quality: '720p',
          speed: 1);
      await store.save(saved, store.claim(saved.id));
      await mount(tester,
          page: R34VideoPage(id: '42/fixture', network: network, store: store));
      await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!),
          home:
              R34VideoPage(id: '42/fixture', network: network, store: store)));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('继续播放 00:20'), findsOneWidget);
      final controls = [
        for (final action in ['play', 'download', 'favorite', 'share'])
          tester.getRect(find.byKey(Key('r34-detail-$action'))),
      ];
      final [play, download, favorite, share] = controls;
      for (final rect in controls) {
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(size.width));
        expect(rect.width, closeTo(play.width, 0.01));
        expect(rect.height, greaterThanOrEqualTo(kMinInteractiveDimension));
      }
      expect(download.top, play.top);
      expect(download.bottom, play.bottom);
      expect(download.left, greaterThan(play.right));
      expect(share.top, favorite.top);
      if (size.width == 320) {
        expect(favorite.top, greaterThan(play.bottom));
        expect(favorite.left, play.left);
        expect(share.left, download.left);
      } else {
        expect(favorite.top, play.top);
        expect(favorite.left, greaterThan(download.right));
        expect(share.left, greaterThan(favorite.right));
      }
    });
  }
}

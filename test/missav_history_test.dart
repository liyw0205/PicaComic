import 'dart:io';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/playback_store.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/history_page.dart';
import 'package:pica_comic/pages/missav/player_page.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/tools/translations.dart';

import 'support/missav_webview_fixture.dart';

const _video = MissAvVideo(
    brief: MissAvVideoBrief(
        id: 'ssis-001',
        title: 'History fixture',
        cover: '',
        info: 'Fixture studio'),
    url: 'https://missav.ai/cn/ssis-001');

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
  @override
  Future<void> saveData() async {}
}

class _Network extends MissAvNetwork {
  _Network(ComicSource source)
      : super.forTesting(source: source, dioFactory: (options) => Dio(options));
  bool failDetail = false;
  @override
  Future<Res<MissAvVideo>> getDetail(String id,
          {CancelToken? cancelToken, bool alternateNames = false}) async =>
      failDetail ? const Res.error('HTTP 502') : const Res(_video);
}

class _History extends HistoryManager {
  _History() : super.create();
  bool captureWrites = true;
  final browsing = <History>[], watched = <History>[];
  @override
  Future<void> addBrowsingHistory(History item) async {
    if (captureWrites) {
      browsing.add(item);
    } else {
      await super.addBrowsingHistory(item);
    }
  }

  @override
  Future<void> addHistory(History item) async {
    if (captureWrites) {
      watched.add(item);
    } else {
      await super.addHistory(item);
    }
  }
}

class _Images extends Fake implements ImageManager {
  final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
  @override
  Stream<DownloadProgress> getImage(String url,
          [Map<String, String>? headers]) =>
      Stream.value(DownloadProgress(1, 1, url, '', png));
  @override
  Stream<DownloadProgress> getCustomThumbnail(String url, String sourceKey,
          [Map<String, String>? headers]) =>
      getImage(url, headers);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late Directory dataRoot;
  late _History history;
  late HistoryManager? previousHistory;
  late List<ComicSource> previousSources;
  late Appdata previousData;
  late InAppWebViewPlatform? previousPlatform;
  late MissAvTestWebViewPlatform platform;
  late _Network network;
  late ImageManager? previousImages;

  setUpAll(() async {
    dataRoot = await Directory.systemTemp.createTemp('missav-history-');
    App.dataPath = dataRoot.path;
  });
  tearDownAll(() => dataRoot.delete(recursive: true));

  setUp(() async {
    root = await dataRoot.createTemp('case-');
    previousHistory = HistoryManager.cache;
    previousSources = ComicSource.sources;
    previousData = appdata;
    previousPlatform = InAppWebViewPlatform.instance;
    previousImages = ImageManager.cache;
    ImageManager.cache = _Images();
    appdata = Appdata()..settings[45] = '';
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    final source = _Source()..data['userAgent'] = 'Fixture browser UA';
    ComicSource.sources = [source];
    network = _Network(source);
    history = _History();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = previousHistory;
    ComicSource.sources = previousSources;
    appdata = previousData;
    ImageManager.cache = previousImages;
    if (previousPlatform != null) {
      InAppWebViewPlatform.instance = previousPlatform;
    }
    await root.delete(recursive: true);
  });

  test(
      'MissAV history has a source-isolated stable target and no comic progress',
      () async {
    history.captureWrites = false;
    final item = History.fromModel(model: _video.brief, ep: 0, page: 0);
    await history.addHistory(History(HistoryType.picacg, DateTime.now(),
        'Other source', '', '', 2, 17, 'ssis-001'));
    await history.addHistory(item);
    await history.addHistory(item);
    await history.addBrowsingHistory(item);
    expect(item.target, 'missav:ssis-001');
    expect(item.type.name, 'MissAV');
    expect(item.subtitle, 'Fixture studio');
    expect(item.maxPage, isNull);
    expect(history.count(), 2);
    expect(history.count(browsing: true), 2);
    expect(history.findSync('ssis-001')!.page, 17);
    expect(missAvHistoryVideoId(item.target), 'ssis-001');
    expect(missAvHistoryVideoId('ssis-001'), 'ssis-001');
    for (final invalid in [
      'missav:../secret',
      'https://other.test/video',
      'missav:',
      'rule34video:42/video'
    ]) {
      expect(missAvHistoryVideoId(invalid), isNull);
    }
  });

  test('played history survives checkpoint eviction, expiry and restart',
      () async {
    history.captureWrites = false;
    final source = network.source!;
    final store = MissAvPlaybackStore(source);
    final old = DateTime.now().subtract(const Duration(days: 60));
    await history.addHistory(History(HistoryType(missavKey.hashCode), old,
        'Old played video', '', '', 0, 0, 'missav:ssis-001'));
    for (var i = 0; i <= MissAvPlaybackStore.maxEntries; i++) {
      await store.saveCheckpoint('video-$i', 20000, 100000, played: true);
    }
    expect(store.hasPlayed('ssis-001'), isTrue);
    expect(store.readCheckpoint('video-0'), isNull);
    await history.addBrowsingHistory(
        History.fromModel(model: _video.brief, ep: 0, page: 0));
    expect(store.hasPlayed('video-100'), isFalse);
    await history.addHistory(History(HistoryType.picacg, old, 'Wrong source',
        '', '', 0, 0, 'missav:wrong-source'));
    expect(store.hasPlayed('wrong-source'), isFalse);
    history.close();
    history = _History()..captureWrites = false;
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    expect(MissAvPlaybackStore(source).hasPlayed('ssis-001'), isTrue);
    source.data.remove(MissAvPlaybackStore.checkpointKey);
    expect(store.hasPlayed('ssis-001'), isTrue);
    await history.remove('missav:ssis-001');
    expect(store.hasPlayed('ssis-001'), isFalse);
  });

  test('legacy played checkpoints migrate once, including expired evidence',
      () async {
    history.captureWrites = false;
    final source = network.source!;
    final old = DateTime.now()
        .subtract(const Duration(days: 60))
        .millisecondsSinceEpoch;
    source.data[MissAvPlaybackStore.checkpointKey] = {
      'version': 1,
      'entries': {
        'ssis-001': {
          'positionMs': 20000,
          'durationMs': 100000,
          'savedAt': old,
          'played': true
        },
        'browse-only': {
          'positionMs': 20000,
          'durationMs': 100000,
          'savedAt': old
        },
        '../invalid': {
          'positionMs': 20000,
          'durationMs': 100000,
          'savedAt': old,
          'played': true
        },
      }
    };
    final store = MissAvPlaybackStore(source);
    await Future.wait(
        [store.migratePlayedHistory(), store.migratePlayedHistory()]);
    expect(store.hasPlayed('ssis-001'), isTrue);
    expect(store.hasPlayed('browse-only'), isFalse);
    expect(history.count(), 1);
    expect(
        history.findSync('missav:ssis-001')!.time.millisecondsSinceEpoch, old);
    expect(DataMaintenance.lastStats?.operation, 'history-batch-add');
    expect(DataMaintenance.lastStats?.syncRequests, 1);
    expect(store.readCheckpoint('ssis-001'), isNull);
    await history.clearHistory();
    await MissAvPlaybackStore(source).migratePlayedHistory();
    expect(store.hasPlayed('ssis-001'), isFalse);
    expect(history.count(), 0);
  });

  test('closed history is not queried or marked as migrated', () async {
    history.close();
    final store = MissAvPlaybackStore(network.source!);
    expect(store.hasPlayed('ssis-001'), isFalse);
    await store.migratePlayedHistory();
    expect(
        network.source!.data
            .containsKey(MissAvPlaybackStore.historyMigrationKey),
        isFalse);
  });

  testWidgets('detail forwards browsing only on each successful load',
      (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    await tester.pump();
    expect(history.watched, isEmpty);
    expect(history.browsing, hasLength(1));
    expect(history.browsing.single.target, 'missav:ssis-001');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
        MaterialApp(home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    await tester.pump();
    expect(history.browsing, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed detail does not create browsing history', (tester) async {
    network.failDetail = true;
    await tester.pumpWidget(
        MaterialApp(home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pump();
    expect(history.browsing, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'only advancing playback enters history, and pausing does not remove it',
      (tester) async {
    final snapshot = platform.controller.snapshot = {
      'url': _video.url,
      'initialized': true,
      'ready': true,
      'paused': true,
      'currentTime': 5.0,
      'duration': 1000,
      'width': 1280,
      'height': 720,
      'seekRevision': 0,
    };
    await tester.pumpWidget(
        MaterialApp(home: MissAvPlayerPage(video: _video, network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    Future<void> poll() async {
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.pump();
    }

    await poll();
    await poll();
    await poll();
    expect(history.watched, isEmpty);
    snapshot['paused'] = false;
    snapshot['currentTime'] = 500.0;
    snapshot['seekRevision'] = 1;
    await poll();
    expect(history.watched, isEmpty);
    snapshot['currentTime'] = 501.0;
    await poll();
    expect(history.watched, hasLength(1));
    snapshot['paused'] = true;
    await poll();
    expect(history.watched.single.target, 'missav:ssis-001');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'history opens MissAV detail using the raw ID instead of its stored prefix',
      (tester) async {
    final item = History.fromModel(model: _video.brief, ep: 0, page: 0);
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => toComicPageWithHistory(context, item),
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final detail = tester.widget<MissAvVideoPage>(find.byType(MissAvVideoPage));
    expect(detail.id, 'ssis-001');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('history thumbnails retain MissAV referer and browser user agent',
      (tester) async {
    await tester.runAsync(() async {
      history.captureWrites = false;
      await history.addBrowsingHistory(
          History.fromModel(model: _video.brief, ep: 0, page: 0));
      history.captureWrites = true;
    });
    await tester
        .pumpWidget(const MaterialApp(home: HistoryPage(browsing: true)));
    await tester.pumpAndSettle();
    final tile = tester
        .widget<VideoLandscapeListRow>(find.byType(VideoLandscapeListRow));
    expect(tile.coverUrl, isNotNull);
    expect(tile.headers?['Referer'], 'https://missav.ai/');
    expect(tile.headers?['User-Agent'], 'Fixture browser UA');
    await tester.pumpWidget(const SizedBox());
  });
}

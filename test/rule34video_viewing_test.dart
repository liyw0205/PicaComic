import 'dart:io';
import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
import 'package:pica_comic/pages/rule34video/series_session.dart';
import 'package:video_player/video_player.dart';

import 'support/rule34video_player_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory dataRoot;
  late HistoryManager history;
  late HistoryManager? previousHistory;
  late String previousSync;
  late R34WatchStore store;
  late R34Playback playback;
  late FakeR34Platform platform;
  final sessions = <R34ViewingSession>[];

  setUpAll(() async {
    dataRoot = await Directory.systemTemp.createTemp('r34-viewing-data-');
    App.dataPath = dataRoot.path;
  });

  tearDownAll(() => dataRoot.delete(recursive: true));

  setUp(() async {
    root = await dataRoot.createTemp('case-');
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    previousHistory = HistoryManager.cache;
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    store = R34WatchStore('${root.path}/playback.json');
    platform = FakeR34Platform();
    final file = File('${root.path}/video.mp4');
    await file.writeAsBytes([1, 2, 3]);
    playback = R34Playback(
        id: '42/fixture',
        localFile: file.path,
        localQuality: '720p',
        platform: platform,
        allowNetwork: false);
  });

  tearDown(() async {
    for (final session in sessions) {
      try {
        await session.close();
      } catch (_) {}
    }
    sessions.clear();
    await playback.close();
    playback.dispose();
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = previousHistory;
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  R34ViewingSession session() {
    final value = R34ViewingSession(fixtureVideo(), store, history);
    sessions.add(value);
    return value;
  }

  R34WatchState state({String id = '42/fixture', int seconds = 20}) =>
      R34WatchState(
          id: id,
          position: Duration(seconds: seconds),
          duration: const Duration(seconds: 120),
          quality: '720p',
          speed: 1.5);

  test(
      'state roundtrip preserves position quality speed without stream secrets',
      () async {
    final owner = store.claim('42/fixture');
    await store.save(state(), owner);
    final text = await File(store.path).readAsString();
    expect(text, isNot(contains('https://')));
    expect(text, isNot(contains('token')));
    final saved = await R34WatchStore(store.path).read('42/new-slug');
    expect(saved!.position, const Duration(seconds: 20));
    expect(saved.quality, '720p');
    expect(saved.speed, 1.5);
  });

  test('serialized writes retain unrelated videos and latest position',
      () async {
    final one = store.claim('42/fixture');
    final two = store.claim('43/next');
    await Future.wait([
      store.save(state(), one),
      store.save(state(id: '43/next'), two),
      store.save(state(seconds: 30), one),
    ]);
    final reopened = R34WatchStore(store.path);
    expect((await reopened.read('42/fixture'))!.position.inSeconds, 30);
    expect((await reopened.read('43/next'))!.position.inSeconds, 20);
  });

  test('persisted completed playback restarts while partial playback resumes',
      () async {
    final file = '${root.path}/video.mp4';
    for (final seconds in [120, 20]) {
      await store.save(state(seconds: seconds), store.claim('42/fixture'));
      final saved = await R34WatchStore(store.path).read('42/fixture');
      final engine = R34Playback(
          id: '42/fixture',
          localFile: file,
          allowNetwork: false,
          initialPosition: saved!.resumePosition,
          platform: platform);
      try {
        await engine.load();
        expect(engine.value.position.inSeconds, seconds == 120 ? 0 : 20);
        expect(engine.value.isPlaying, isTrue);
        expect(engine.value.isCompleted, isFalse);
      } finally {
        await engine.close();
        engine.dispose();
      }
    }
  });

  group('ordered series session', () {
    const episodes = [
      VideoEpisode(id: '42/fixture', title: 'One'),
      VideoEpisode(id: '43/next', title: 'Two'),
    ];
    late FakeR34Network network;
    late R34SeriesSession series;

    setUp(() {
      network = FakeR34Network();
      series = R34SeriesSession(
          video: fixtureVideo(),
          playback: playback,
          episodes: episodes,
          network: network,
          store: store,
          history: history,
          buildPlayback: (video, saved) => R34Playback(
              id: video.id,
              initialVideo: video,
              network: network,
              localFile: '${root.path}/video.mp4',
              allowNetwork: false,
              initialPosition: saved?.resumePosition ?? Duration.zero,
              platform: platform));
    });

    tearDown(() async {
      await series.close();
      series.dispose();
    });

    test('switch saves each episode and restarts a previously completed next',
        () async {
      await playback.load();
      await playback.seekTo(const Duration(seconds: 20));
      series.observe(playback);
      await store.save(
          state(id: '43/next', seconds: 120), store.claim('43/next'));
      network.loader = () async => Res(
          R34Video(id: '43/next', title: 'Two', poster: '', sources: const []));
      var changes = 0;
      series.addListener(() => changes++);
      await series.select(episodes.last);
      expect(series.video.id, '43/next');
      expect(network.requests, 1);
      expect(changes, 1);
      expect(platform.disposed, [1]);
      expect((await store.read('42/fixture'))!.position.inSeconds, 20);
      await series.playback.load();
      expect(series.playback.value.position, Duration.zero);
      await series.playback.seekTo(const Duration(seconds: 5));
      series.observe(series.playback);
      await series.close();
      expect((await store.read('43/next'))!.position.inSeconds, 5);
    });

    test('closing cancels an in-flight switch and ignores its late response',
        () async {
      await playback.load();
      final result = Completer<Res<R34Video>>();
      network.loader = () => result.future;
      final pending = series.select(episodes.last);
      await waitFor(() => network.tokens.isNotEmpty);
      final closing = series.close();
      expect(network.tokens.single.isCancelled, isTrue);
      result.complete(Res(R34Video(
          id: '43/next', title: 'Two', poster: '', sources: const [])));
      await pending;
      await closing;
      expect(series.video.id, '42/fixture');
      expect(platform.sources, hasLength(1));
      expect(platform.disposed, [1]);
    });

    test('failed episode keeps current player usable and rejects unrelated IDs',
        () async {
      await playback.load();
      await playback.seekTo(const Duration(seconds: 20));
      network.loader = () async => const Res.error('Temporary error');
      await expectLater(series.select(episodes.last), throwsStateError);
      expect(series.video.id, '42/fixture');
      expect(playback.value.isPlaying, isTrue);
      expect(playback.value.position.inSeconds, 20);
      await expectLater(
          series.select(const VideoEpisode(
              id: '44/recommendation', title: 'Not in series')),
          throwsArgumentError);
      expect(network.requests, 1);
    });

    test('failed retirement reclaims old watch state for later saves',
        () async {
      await series.close();
      series.dispose();
      playback = R34Playback(
          id: '42/fixture',
          localFile: '${root.path}/video.mp4',
          platform: platform,
          allowNetwork: false);
      series = R34SeriesSession(
          video: fixtureVideo(),
          playback: playback,
          episodes: episodes,
          network: network,
          store: store,
          history: history,
          buildPlayback: (video, saved) {
            File(store.path).deleteSync();
            Directory(store.path).createSync();
            return R34Playback(
                id: video.id,
                localFile: '${root.path}/video.mp4',
                allowNetwork: false,
                platform: platform);
          });
      await playback.load();
      await playback.seekTo(const Duration(seconds: 20));
      network.loader = () async => Res(
          R34Video(id: '43/next', title: 'Two', poster: '', sources: const []));
      await expectLater(
          series.select(episodes.last), throwsA(isA<FileSystemException>()));
      expect(series.video.id, '42/fixture');
      expect(playback.value.isPlaying, isTrue);
      await Directory(store.path).delete();
      await playback.seekTo(const Duration(seconds: 30));
      series.observe(playback);
      await series.saveForSwitch();
      expect(
          (await R34WatchStore(store.path).read('42/fixture'))!
              .position
              .inSeconds,
          30);
    });
  });

  test('bounded storage evicts the least recently saved item after reopen',
      () async {
    final small = R34WatchStore(store.path, limit: 2);
    for (final id in ['42/one', '43/two', '42/changed', '44/three']) {
      await small.save(state(id: id), small.claim(id));
    }
    final reopened = R34WatchStore(store.path, limit: 2);
    expect(await reopened.read('43/two'), isNull);
    expect((await reopened.read('42/one'))!.id, '42/changed');
    await reopened.save(state(id: '45/four'), reopened.claim('45/four'));
    expect(await R34WatchStore(store.path).read('42/one'), isNull);
  });

  test('malformed and oversized files are preserved and replaced by defaults',
      () async {
    for (final text in [
      '{broken',
      jsonEncode({'version': 99, 'items': []}),
      'x' * (1024 * 1024 + 1)
    ]) {
      await File(store.path).writeAsString(text);
      expect(await R34WatchStore(store.path).read('42/fixture'), isNull);
    }
    final preserved =
        await root.list().where((e) => e.path.contains('.corrupt.')).toList();
    expect(preserved, hasLength(3));
    await store.save(state(), store.claim('42/fixture'));
    expect(
        (await R34WatchStore(store.path).read('42/fixture'))!.quality, '720p');
  });

  test('invalid identities durations speeds and qualities are rejected', () {
    for (final patch in [
      {'id': '../secret'},
      {'id': '42/${'x' * 513}'},
      {'position': -1},
      {'duration': -1},
      {'position': 999999999},
      {'speed': double.nan},
      {'speed': 8},
      {'quality': 'x' * 33},
      {'position': '20'},
    ]) {
      expect(() => R34WatchState.fromJson({...state().toJson(), ...patch}),
          throwsFormatException);
    }
    expect(() => store.claim('42'), throwsFormatException);
  });

  test('failed atomic writes retain old state and allow a later retry',
      () async {
    final owner = store.claim('42/fixture');
    await store.save(state(), owner);
    await File(store.path).delete();
    await Directory(store.path).create();
    await expectLater(store.save(state(seconds: 50), owner),
        throwsA(isA<FileSystemException>()));
    expect((await store.read('42/fixture'))!.position.inSeconds, 20);
    await Directory(store.path).delete();
    await store.save(state(seconds: 50), owner);
    expect(
        (await R34WatchStore(store.path).read('42/fixture'))!
            .position
            .inSeconds,
        50);
  });

  test(
      'opening and seeking without actual playback do not create watched history',
      () async {
    final viewing = session();
    await playback.load(autoplay: false);
    await playback.seekTo(const Duration(seconds: 20));
    viewing.observe(playback);
    await viewing.close();
    expect(history.count(), 0);
    expect((await store.read('42/fixture'))!.position.inSeconds, 20);
  });

  test('native advancing playback writes real history with no comic page count',
      () async {
    final viewing = session();
    await playback.load();
    platform.positions[1] = const Duration(seconds: 3);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await waitFor(() => playback.hasPlayed);
    viewing.observe(playback);
    await viewing.close();
    final watched = history.findSync('rule34video:42/fixture')!;
    expect(watched.type, fixtureVideo().historyType);
    expect(watched.ep, 0);
    expect(watched.page, 0);
    expect(watched.maxPage, isNull);
    expect(watched.readEpisode, isEmpty);
    expect(history.count(browsing: true), 1);
    expect((await store.read('42/fixture'))!.position.inSeconds, 3);
  });

  test(
      'the first confirmed playback writes history without waiting for the flush timer',
      () async {
    final viewing = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 5),
        isInitialized: true,
        isPlaying: true);
    playback.hasPlayed = true;
    viewing.observe(playback);
    await Future<void>.delayed(Duration.zero);
    await DataMaintenance.waitForIdle();
    expect(history.findSync('rule34video:42/fixture'), isNotNull);
    expect(history.count(), 1);
    viewing.observe(playback);
    await viewing.flush();
    expect(history.count(), 1);
  });

  test('video history does not collide with another source using the raw ID',
      () async {
    await history.addHistory(History(HistoryType.picacg, DateTime.now(),
        'Comic', '', '', 2, 18, '42/fixture'));
    final viewing = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 5),
        isInitialized: true);
    playback.hasPlayed = true;
    viewing.observe(playback);
    await viewing.close();
    expect(history.count(), 2);
    expect(history.findSync('42/fixture')!.page, 18);
  });

  test(
      'a later player session rejects stale state and stale history from the old one',
      () async {
    final old = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 15),
        isInitialized: true);
    playback.hasPlayed = true;
    old.observe(playback);
    final latest = session();
    playback.value =
        playback.value.copyWith(position: const Duration(seconds: 50));
    latest.observe(playback);
    await latest.close();
    await old.close();
    expect((await store.read('42/fixture'))!.position.inSeconds, 50);
    expect(history.count(), 1);
  });

  test('closing while changing quality preserves the last ready snapshot',
      () async {
    final viewing = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 15),
        isInitialized: true);
    viewing.observe(playback);
    playback.loading = true;
    playback.value =
        playback.value.copyWith(position: Duration.zero, isInitialized: false);
    viewing.observe(playback);
    await viewing.close();
    expect((await store.read('42/fixture'))!.position.inSeconds, 15);
  });

  test('state file failures do not erase actual watched history', () async {
    final viewing = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 15),
        isInitialized: true);
    playback.hasPlayed = true;
    viewing.observe(playback);
    await store.read('42/fixture');
    await Directory(store.path).create();
    await expectLater(viewing.close(), throwsA(isA<FileSystemException>()));
    expect(history.count(), 1);
  });

  test('offline missing media never falls through to the website', () async {
    final network = FakeR34Network();
    final offline = R34Playback(
        id: '42/fixture',
        allowNetwork: false,
        platform: platform,
        network: network);
    await offline.load();
    expect(offline.value.hasError, isTrue);
    expect(network.requests, 0);
    offline.dispose();
    await offline.close();
  });

  test('private default store binds to application data path', () {
    final first = R34WatchStore.instance;
    expect(first.path, '${App.dataPath}/rule34video_playback.json');
    expect(R34WatchStore.instance, same(first));
  });

  test(
      'pausing flushes pending real playback without waiting for the periodic timer',
      () async {
    final viewing = session();
    playback.value = const VideoPlayerValue(
        duration: Duration(seconds: 120),
        position: Duration(seconds: 15),
        isInitialized: true,
        isPlaying: true);
    playback.hasPlayed = true;
    viewing.observe(playback);
    playback.value = playback.value.copyWith(isPlaying: false);
    viewing.observe(playback);
    await waitFor(() => history.count() == 1);
    expect((await store.read('42/fixture'))!.position.inSeconds, 15);
  });
}

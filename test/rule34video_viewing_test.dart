import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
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

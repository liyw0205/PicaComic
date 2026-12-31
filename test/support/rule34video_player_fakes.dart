import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

R34Video fixtureVideo() => R34Video(
        id: '42/fixture',
        title: 'Fixture video',
        poster: '',
        sources: const [
          R34VideoSource(
              '720p', 'https://media.test/video?quality=720&token=secret'),
          R34VideoSource(
              '1080p', 'https://media.test/video?quality=1080&token=secret'),
          R34VideoSource(
              '4K', 'https://media.test/video?quality=2160&token=secret'),
        ]);

class FakeR34Network extends Rule34VideoNetwork {
  FakeR34Network()
      : super.withLoader((_, __) async => const Res.error('Unused'));
  final tokens = <CancelToken>[];
  int requests = 0;
  Future<Res<R34Video>> Function()? loader;
  final listPaths = <String>[];
  final listPages = <int>[];
  Future<Res<List<R34VideoBrief>>> Function(String, int)? listLoader;

  @override
  Future<Res<R34Video>> getVideo(String id, {CancelToken? cancelToken}) {
    requests++;
    if (cancelToken != null) tokens.add(cancelToken);
    return loader?.call() ?? Future.value(Res(fixtureVideo()));
  }

  @override
  Future<Res<List<R34VideoBrief>>> getList(String path, int page,
      {R34Sort sort = R34Sort.latest, CancelToken? cancelToken}) {
    listPaths.add(path);
    listPages.add(page);
    if (cancelToken != null) tokens.add(cancelToken);
    return listLoader?.call(path, page) ??
        Future.value(const Res(<R34VideoBrief>[]));
  }
}

class FakeR34Platform extends VideoPlayerPlatform {
  int initializations = 0;
  int _next = 0;
  bool failInit = false;
  bool failCreate = false;
  bool failPlay = false;
  final sources = <DataSource>[];
  final disposed = <int>[];
  final played = <int>[];
  final paused = <int>[];
  final seeks = <(int, Duration)>[];
  final speeds = <(int, double)>[];
  final volumes = <(int, double)>[];
  final positions = <int, Duration>{};
  final events = <int, StreamController<VideoEvent>>{};
  Future<int?> Function()? createLoader;
  Future<void> Function(int)? disposeLoader;
  Future<Duration> Function(int)? positionLoader;
  Future<void> Function(int, Duration)? seekLoader;

  @override
  Future<void> init() async {
    initializations++;
    if (failInit) throw StateError('Init failed');
  }

  void prepare(int id, {bool initialized = true}) {
    events[id] = StreamController<VideoEvent>();
    positions[id] = Duration.zero;
    if (initialized) {
      events[id]!.add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 120),
          size: const Size(1920, 1080)));
    }
  }

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    sources.add(options.dataSource);
    if (failCreate) throw StateError('Native creation failed');
    if (createLoader != null) return createLoader!();
    final id = ++_next;
    prepare(id);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    await disposeLoader?.call(playerId);
    unawaited(events[playerId]?.close() ?? Future<void>.value());
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      volumes.add((playerId, volume));
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
      int playerId, bool value) async {}

  @override
  Future<void> play(int playerId) async {
    if (failPlay) throw StateError('Play failed with a private URL');
    played.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async => paused.add(playerId);

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add((playerId, position));
    await seekLoader?.call(playerId, position);
    positions[playerId] = position;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      speeds.add((playerId, speed));

  @override
  Future<Duration> getPosition(int playerId) async {
    if (positionLoader != null) return positionLoader!(playerId);
    return positions[playerId] ?? Duration.zero;
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => ColoredBox(
      key: ValueKey('native-player-${options.playerId}'), color: Colors.teal);
}

Future<void> waitFor(bool Function() ready) async {
  for (var count = 0; count < 100; count++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  throw StateError('Fixture did not reach the expected branch');
}

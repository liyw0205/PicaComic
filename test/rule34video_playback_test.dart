import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeR34Platform platform;
  late FakeR34Network network;
  late R34Playback playback;
  late Directory temporary;
  late File local;
  late List<Uri> targets;
  late List<R34StreamRelay> relays;

  setUp(() async {
    platform = FakeR34Platform();
    network = FakeR34Network();
    temporary = await Directory.systemTemp.createTemp('r34-playback-');
    local = File('${temporary.path}/video.mp4');
    await local.writeAsBytes([1, 2, 3]);
    targets = [];
    relays = [];
    playback = R34Playback(
        id: '42/fixture',
        network: network,
        platform: platform,
        relayFactory: (uri) async {
          targets.add(uri);
          final relay = await R34StreamRelay.start(uri,
              client: ProxyHttpOverrides(null).createHttpClient(null));
          relays.add(relay);
          return relay;
        });
  });

  tearDown(() async {
    await playback.close();
    playback.dispose();
    for (final relay in relays) {
      await relay.close();
    }
    await temporary.delete(recursive: true);
  });

  Future<void> useLocal(
      {Duration timeout = const Duration(seconds: 1),
      Duration position = Duration.zero,
      double speed = 1}) async {
    await playback.close();
    playback.dispose();
    playback = R34Playback(
        id: '42/fixture',
        localFile: local.path,
        localQuality: '720p',
        network: network,
        platform: platform,
        initialPosition: position,
        initialSpeed: speed,
        timeout: timeout);
  }

  test('network playback chooses at most 1080p and uses a private relay URI',
      () async {
    await playback.load();
    expect(playback.value.isInitialized, isTrue);
    expect(playback.value.isPlaying, isTrue);
    expect(playback.quality, '1080p');
    expect(targets.single.queryParameters['quality'], '1080');
    final source = platform.sources.single;
    expect(source.sourceType, DataSourceType.network);
    expect(Uri.parse(source.uri!).host, '127.0.0.1');
    expect(source.uri, isNot(contains('secret')));
    expect(playback.hasPlayed, isFalse);
    await playback.close();
    expect(platform.disposed, [1]);
  });

  test('metadata challenge retains verification entry and clears after retry',
      () async {
    network.loader = () async => Res.error(
        const CloudflareException('https://rule34video.com/video/42/fixture/')
            .toString());
    await playback.load();
    expect(playback.value.hasError, isTrue);
    expect(playback.challenge, isNotNull);
    expect(platform.sources, isEmpty);
    network.loader = null;
    await playback.load();
    expect(playback.challenge, isNull);
    expect(playback.value.isPlaying, isTrue);
  });

  test('local files open offline without metadata or relay requests', () async {
    await useLocal(position: const Duration(seconds: 12), speed: 1.5);
    network.loader = () async => const Res.error('Offline');
    await playback.load();
    expect(playback.isLocal, isTrue);
    expect(playback.quality, '720p');
    expect(network.requests, 0);
    expect(targets, isEmpty);
    expect(platform.sources.single.sourceType, DataSourceType.file);
    expect(platform.seeks.last.$2, const Duration(seconds: 12));
    expect(platform.speeds.last.$2, 1.5);
  });

  test('quality switches reparse URLs and preserve position speed and pause',
      () async {
    await playback.load();
    await playback.seekTo(const Duration(seconds: 45));
    await playback.setSpeed(1.5);
    await playback.setPlaying(false);
    await playback.load(quality: '720p');
    expect(network.requests, 2);
    expect(targets.last.queryParameters['quality'], '720');
    expect(platform.disposed, [1]);
    expect(playback.value.position, const Duration(seconds: 45));
    expect(playback.value.playbackSpeed, 1.5);
    expect(playback.value.isPlaying, isFalse);
    expect(platform.played, [1]);
    expect(platform.paused.last, 2);
  });

  test('failed native creation can close and retry without waiting forever',
      () async {
    await useLocal(timeout: const Duration(milliseconds: 80));
    platform.failCreate = true;
    await playback.load();
    expect(playback.value.hasError, isTrue);
    expect(playback.value.errorDescription, 'Playback failed');
    expect(platform.disposed, isEmpty);
    platform.failCreate = false;
    await playback.load();
    expect(playback.value.hasError, isFalse);
    expect(playback.value.isPlaying, isTrue);
    await playback.close().timeout(const Duration(milliseconds: 100));
    expect(platform.disposed, [1]);
  });

  test('native IDs returned after timeout are disposed without playing',
      () async {
    await useLocal(timeout: const Duration(milliseconds: 35));
    final native = Completer<int?>();
    platform.createLoader = () => native.future;
    await playback.load();
    expect(playback.value.hasError, isTrue);
    platform.prepare(7);
    native.complete(7);
    await waitFor(() => platform.disposed.contains(7));
    expect(platform.played, isEmpty);
    expect(playback.value.hasError, isTrue);
  });

  test('late old creation cannot overwrite the replacement player', () async {
    await useLocal();
    final native = Completer<int?>();
    platform.createLoader = () => native.future;
    final old = playback.load();
    await waitFor(() => platform.sources.isNotEmpty);
    platform.createLoader = null;
    await playback.load();
    platform.prepare(7);
    native.complete(7);
    await old;
    expect(platform.disposed, [7]);
    expect(platform.played, [1]);
    expect(playback.value.isPlaying, isTrue);
  });

  test('disposing during metadata cancels and ignores a late response',
      () async {
    final page = Completer<Res<R34Video>>();
    network.loader = () => page.future;
    final pending = playback.load();
    await waitFor(() => network.tokens.isNotEmpty);
    await playback.close();
    expect(network.tokens.single.isCancelled, isTrue);
    page.complete(Res(fixtureVideo()));
    await pending;
    expect(platform.sources, isEmpty);
    expect(targets, isEmpty);
  });

  test('native event errors release the handle and redact private diagnostics',
      () async {
    await useLocal();
    await playback.load();
    platform.events[1]!
        .addError(StateError('secret=https://private.test/?token=secret'));
    await waitFor(() => playback.value.hasError);
    await waitFor(() => platform.disposed.contains(1));
    expect(playback.value.errorDescription, 'Playback failed');
    expect(playback.value.isPlaying, isFalse);
  });

  test('native failure before initialized does not hang on readiness',
      () async {
    await useLocal();
    platform.createLoader = () async {
      platform.prepare(7, initialized: false);
      platform.events[7]!.addError(StateError('Decode failed'));
      return 7;
    };
    await playback.load().timeout(const Duration(milliseconds: 200));
    expect(playback.value.hasError, isTrue);
    expect(platform.disposed, [7]);
  });

  test('missing initialized event times out and disposes the native player',
      () async {
    await useLocal(timeout: const Duration(milliseconds: 30));
    platform.createLoader = () async {
      platform.prepare(7, initialized: false);
      return 7;
    };
    await playback.load();
    expect(playback.value.hasError, isTrue);
    expect(platform.disposed, [7]);
  });

  test('platform initialization failures can retry, successful init is shared',
      () async {
    await useLocal();
    platform.failInit = true;
    await playback.load();
    expect(playback.value.hasError, isTrue);
    platform.failInit = false;
    await playback.load();
    final other = R34Playback(
        id: '43/other',
        localFile: local.path,
        network: network,
        platform: platform);
    await other.load();
    expect(platform.initializations, 2);
    expect(playback.value.isInitialized, isTrue);
    await other.close();
    other.dispose();
  });

  test(
      'pause while initializing prevents autoplay and completed playback restarts',
      () async {
    await useLocal();
    final native = Completer<int?>();
    platform.createLoader = () => native.future;
    final pending = playback.load();
    await waitFor(() => platform.sources.isNotEmpty);
    await playback.setPlaying(false);
    platform.prepare(7);
    native.complete(7);
    await pending;
    expect(platform.played, isEmpty);
    platform.events[7]!.add(VideoEvent(eventType: VideoEventType.completed));
    await waitFor(() => playback.value.isCompleted);
    await playback.setPlaying(true);
    expect(playback.value.position, Duration.zero);
    expect(platform.played, [7]);
  });

  test('commands are serialized and seeking is clamped to media duration',
      () async {
    await useLocal();
    await playback.load();
    final seek = Completer<void>();
    platform.seekLoader = (_, position) =>
        position.inSeconds == 10 ? seek.future : Future.value();
    final first = playback.seekTo(const Duration(seconds: 10));
    final last = playback.seekTo(const Duration(seconds: 999));
    await waitFor(() => platform.seeks.last.$2.inSeconds == 10);
    expect(platform.seeks.where((s) => s.$2.inSeconds == 120), isEmpty);
    seek.complete();
    await first;
    await last;
    expect(playback.value.position, const Duration(seconds: 120));
    await playback.seekTo(const Duration(seconds: -2));
    expect(playback.value.position, Duration.zero);
    await expectLater(playback.setSpeed(double.nan), throwsArgumentError);
  });

  test('stale position polling cannot undo a later seek', () async {
    await useLocal();
    await playback.load();
    final position = Completer<Duration>();
    platform.positionLoader = (_) => position.future;
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await playback.seekTo(const Duration(seconds: 30));
    position.complete(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(playback.value.position, const Duration(seconds: 30));
  });

  test('watching starts only after native position advances while playing',
      () async {
    await useLocal();
    await playback.load();
    expect(playback.hasPlayed, isFalse);
    platform.positions[1] = const Duration(seconds: 1);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    expect(playback.hasPlayed, isTrue);
  });

  test('native command failure cannot leave playing state true', () async {
    await useLocal();
    platform.failPlay = true;
    await playback.load();
    expect(playback.value.hasError, isTrue);
    expect(playback.value.isPlaying, isFalse);
    expect(playback.value.errorDescription, 'Playback failed');
  });

  test('invalid video identities fail before any native request', () {
    expect(() => R34Playback(id: '../other'), throwsArgumentError);
    expect(platform.sources, isEmpty);
  });

  test(
      'invalid initialized metadata fails and closes without double completion',
      () async {
    await useLocal();
    platform.createLoader = () async {
      platform.prepare(7, initialized: false);
      platform.events[7]!.add(VideoEvent(
          eventType: VideoEventType.initialized, duration: Duration.zero));
      return 7;
    };
    await playback.load();
    expect(playback.value.hasError, isTrue);
    expect(platform.disposed, [7]);
  });

  test('missing or empty local video falls back to fresh online metadata',
      () async {
    await playback.close();
    playback.dispose();
    await local.writeAsBytes([]);
    playback = R34Playback(
        id: '42/fixture',
        localFile: local.path,
        network: network,
        platform: platform,
        relayFactory: (uri) async {
          final relay = await R34StreamRelay.start(uri,
              client: ProxyHttpOverrides(null).createHttpClient(null));
          relays.add(relay);
          return relay;
        });
    await playback.load();
    expect(playback.isLocal, isFalse);
    expect(network.requests, 1);
    await local.delete();
    await playback.load();
    expect(playback.isLocal, isFalse);
    expect(network.requests, 2);
  });

  test('closing remains bounded even when native disposal stalls', () async {
    await useLocal(timeout: const Duration(milliseconds: 35));
    await playback.load();
    final disposed = Completer<void>();
    platform.disposeLoader = (_) => disposed.future;
    await playback.close().timeout(const Duration(milliseconds: 100));
    expect(platform.disposed, [1]);
    disposed.complete();
  });

  test(
      'a relay returned after source timeout is closed without native creation',
      () async {
    await playback.close();
    playback.dispose();
    final opening = Completer<R34StreamRelay>();
    playback = R34Playback(
        id: '42/fixture',
        network: network,
        platform: platform,
        relayFactory: (_) => opening.future,
        timeout: const Duration(milliseconds: 40));
    await playback.load();
    expect(playback.value.hasError, isTrue);
    final relay = await R34StreamRelay.start(
        Uri.parse('https://media.test/video'),
        client: ProxyHttpOverrides(null).createHttpClient(null));
    relays.add(relay);
    final address = relay.uri;
    opening.complete(relay);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final client = ProxyHttpOverrides(null).createHttpClient(null);
    try {
      await expectLater(
          client.getUrl(address), throwsA(isA<SocketException>()));
    } finally {
      client.close(force: true);
    }
    expect(platform.sources, isEmpty);
  });
}

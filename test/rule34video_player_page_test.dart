import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';
import 'package:pica_comic/pages/missav/offline_player.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';

void main() {
  late Directory temporary;
  late FakeR34Platform platform;
  late FakeR34Network network;
  late R34Playback playback;
  late String oldLocale;
  late List<MethodCall> systemCalls;

  setUpAll(() async {
    final json =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = json.map((key, value) =>
        MapEntry(key as String, Map<String, String>.from(value as Map)));
    const fontDirectory = String.fromEnvironment('R34_CAPTURE_FONT_DIR');
    if (fontDirectory.isNotEmpty) {
      for (final (family, name) in [
        ('Roboto', 'Roboto-Regular.ttf'),
        ('MaterialIcons', 'MaterialIcons-Regular.otf')
      ]) {
        final loader = FontLoader(family)
          ..addFont(File('$fontDirectory/$name')
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)));
        await loader.load();
      }
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    platform = FakeR34Platform();
    network = FakeR34Network();
    temporary = await Directory.systemTemp.createTemp('r34-player-page-');
    final file = File('${temporary.path}/video.mp4');
    await file.writeAsBytes([1, 2, 3]);
    playback = R34Playback(
        id: '42/fixture',
        localFile: file.path,
        localQuality: '720p',
        platform: platform,
        network: network);
    oldLocale = appdata.settings[50];
    appdata.settings[50] = 'cn';
    systemCalls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      systemCalls.add(call);
      return null;
    });
  });

  tearDown(() async {
    appdata.settings[50] = oldLocale;
    debugDefaultTargetPlatformOverride = null;
    await playback.close();
    playback.dispose();
    await temporary.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  void playerTest(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      await tester.runAsync(() async {
        try {
          await body(tester);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await playback.close();
          await Future<void>.delayed(Duration.zero);
          debugDefaultTargetPlatformOverride = null;
        }
      });
    });
  }

  Future<void> open(WidgetTester tester,
      {Future<bool> Function()? opener,
      R34Video? video,
      ValueChanged<R34Playback>? onProgress,
      List<VideoEpisode> episodes = const [],
      Future<void> Function(VideoEpisode)? onEpisodeSelected,
      double textScale = 1,
      bool wait = true}) async {
    await tester.pumpWidget(RepaintBoundary(
        key: const Key('capture'),
        child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(splashFactory: NoSplash.splashFactory),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!),
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        key: const Key('open-player'),
                        child: const Text('Detail'),
                        onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => R34PlayerPage(
                                    video: video ?? fixtureVideo(),
                                    playback: playback,
                                    episodes: episodes,
                                    onEpisodeSelected: onEpisodeSelected,
                                    externalOpener: opener,
                                    onProgress: onProgress)))))))));
    await tester.tap(find.byKey(const Key('open-player')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    if (wait) {
      await waitFor(
          () => playback.value.isInitialized || playback.value.hasError);
      await waitFor(() => !playback.loading);
    }
    await tester.pump();
    if (wait) await tester.pumpAndSettle();
  }

  playerTest(
      'offline player does not request a remote poster on native failure',
      (tester) async {
    await playback.close();
    playback.dispose();
    playback = R34Playback(
        id: '42/fixture',
        localFile: '${temporary.path}/video.mp4',
        allowNetwork: false,
        network: network,
        platform: platform);
    platform.failCreate = true;
    const url = 'https://media.test/offline-poster';
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(16, 9);
    picture.dispose();
    PaintingBinding.instance.imageCache.putIfAbsent(
        const CachedImageProvider(url),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image))));
    try {
      await open(tester,
          video: R34Video(
              id: '42/fixture', title: 'Offline', poster: url, sources: []));
      expect(playback.value.hasError, isTrue);
      expect(find.byType(AnimatedImage), findsNothing);
      expect(network.requests, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    }
  });

  playerTest('pause seek and speed controls reach the native platform',
      (tester) async {
    await open(tester);
    expect(find.byKey(const ValueKey('native-player-1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-play-pause')));
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(playback.value.isPlaying, isFalse);
    final surface = tester.getRect(find.byKey(const Key('r34-video-gestures')));
    await tester.tapAt(Offset(surface.right - 24, surface.center.dy));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await tester.tapAt(Offset(surface.right - 24, surface.center.dy));
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(playback.value.position.inSeconds, 10);
    await tester.tap(find.byKey(const Key('r34-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('倍速'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('r34-speed-1.5')));
    await Future<void>.delayed(Duration.zero);
    await tester.pumpAndSettle();
    expect(platform.speeds.last.$2, 1.5);
    final slider = tester.widget<Slider>(find.byKey(const Key('r34-seek')));
    slider.onChanged!(30000);
    slider.onChangeEnd!(30000);
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(playback.value.position.inSeconds, 30);
  });

  playerTest(
      'progress bar tap seeks absolutely while long press drags from current position',
      (tester) async {
    await open(tester);
    final sliderFinder = find.byKey(const Key('r34-seek'));
    final rect = tester.getRect(sliderFinder);
    await playback.seekTo(const Duration(seconds: 60));
    await tester.pump();
    var before = platform.seeks.length;
    await tester.tapAt(Offset(rect.left + rect.width * 0.25, rect.center.dy));
    await tester.pump();
    await waitFor(() => platform.seeks.length > before);
    expect(platform.seeks.last.$2.inSeconds, closeTo(30, 1));

    await playback.seekTo(const Duration(seconds: 60));
    await tester.pump();
    before = platform.seeks.length;
    final gesture = await tester.startGesture(
        Offset(rect.left + rect.width * 0.8, rect.center.dy));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await tester.pump();
    expect(platform.seeks.length, before,
        reason: 'holding the bar must not jump to the pressed position');
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(60000, 500));
    await gesture.moveBy(Offset(rect.width * 0.2, 0));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(84000, 2000));
    await gesture.up();
    await tester.pump();
    await waitFor(() => platform.seeks.length > before);
    expect(platform.seeks.last.$2.inSeconds, closeTo(84, 2));
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(84000, 2000));
  });

  playerTest(
      'long press speed scrubs from the held position and restores the speed',
      (tester) async {
    await open(tester);
    await playback.seekTo(const Duration(seconds: 60));
    await tester.pump();
    final surface = tester.getRect(find.byKey(const Key('r34-video-gestures')));
    final seeksBefore = platform.seeks.length;
    final speedsBefore = platform.speeds.length;
    final gesture = await tester.startGesture(
        Offset(surface.left + 20, surface.center.dy));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await tester.pump();
    expect(platform.speeds.last.$2, 2);
    await gesture.moveBy(Offset(surface.width * 0.25, 0));
    await tester.pump();
    expect(tester.widget<Slider>(find.byKey(const Key('r34-seek'))).value,
        closeTo(90000, 2500));
    await gesture.up();
    await tester.pump();
    await waitFor(() => platform.seeks.length > seeksBefore);
    expect(platform.seeks.last.$2.inSeconds, closeTo(90, 2));
    await waitFor(() => platform.speeds.length > speedsBefore + 1);
    expect(platform.speeds.last.$2, closeTo(1, 0.01));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.0x'), findsNothing);
  });

  playerTest(
      'menu mute and speed survive reopening, unmute restores the slider',
      (tester) async {
    await open(tester);
    final slider =
        tester.widget<Slider>(find.byKey(const Key('r34-volume-slider')));
    slider.onChanged!(0.35);
    slider.onChangeEnd!(0.35);
    await tester.pump();
    Future<void> choose(String label) async {
      await tester.tap(find.byKey(const Key('r34-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await choose('静音');
    await choose('倍速');
    await tester.tap(find.byKey(const Key('r34-speed-1.5')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await playback.close();
    await (await SharedPreferences.getInstance()).reload();
    playback = R34Playback(
        id: '42/fixture',
        directStream: true,
        network: network,
        initialSpeed: 0.75,
        platform: platform);
    await open(tester);
    expect(playback.value.playbackSpeed, 1.5);
    expect(playback.value.volume, 0);
    expect(platform.volumes.where((v) => v.$1 == 2).map((v) => v.$2),
        allOf(isNotEmpty, everyElement(0)));
    await tester.tap(find.byKey(const Key('r34-volume')));
    await tester.pumpAndSettle();
    expect(playback.value.volume, 0.35);
    await choose('静音');
    await choose('取消静音');
    expect(platform.volumes.last.$2, 0.35);
    await choose('静音');
    await tester.pumpWidget(const SizedBox());
    await playback.close();
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    await tester.pumpWidget(MaterialApp(
        home: MissAvOfflinePlayer(
            path: '${temporary.path}/video.mp4', title: 'Offline')));
    await waitFor(() => platform.played.contains(3));
    await tester.pump();
    expect(platform.volumes.last.$2, 0);
    expect(platform.speeds.last.$2, 1.5);
    await tester.tap(find.byTooltip('取消静音'));
    await tester.pump();
    expect(platform.volumes.last.$2, 0.35);
  });

  playerTest('buffering hides the center toggle without changing play intent',
      (tester) async {
    await open(tester);
    platform.events[1]!
        .add(VideoEvent(eventType: VideoEventType.bufferingStart));
    platform.events[1]!.add(VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate, isPlaying: false));
    await waitFor(
        () => playback.value.isBuffering && !playback.value.isPlaying);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
    expect(find.byKey(const Key('r34-center-play-pause')), findsNothing);
    expect(find.byKey(const Key('r34-bottom-loading')), findsOneWidget);
    expect(find.byKey(const Key('r34-bottom-loading')), findsOneWidget);
    expect(playback.wantsPlaying, isTrue);
    await tester.tap(find.byKey(const Key('r34-play-pause')));
    await Future<void>.delayed(Duration.zero);
    expect(playback.wantsPlaying, isFalse);
    expect(platform.paused, [1]);
  });

  playerTest('ordered episodes open upwards and completion advances once',
      (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final selected = <String>[];
    await open(tester, episodes: const [
      VideoEpisode(id: '41/first', title: 'Episode one'),
      VideoEpisode(id: '42/fixture', title: 'Episode two'),
      VideoEpisode(id: '43/next', title: 'Episode three'),
    ], onEpisodeSelected: (episode) async {
      selected.add(episode.id);
    });
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('r34-previous-episode')));
    await tester.pump();
    expect(selected, ['41/first']);
    selected.clear();
    // Left buttons order: previous, play/pause, next; episodes to the left of fullscreen.
    expect(tester.getCenter(find.byKey(const Key('r34-previous-episode'))).dx,
        lessThan(tester.getCenter(find.byKey(const Key('r34-play-pause'))).dx));
    expect(
        tester.getCenter(find.byKey(const Key('r34-play-pause'))).dx,
        lessThan(
            tester.getCenter(find.byKey(const Key('r34-next-episode'))).dx));
    expect(
        tester.getCenter(find.byTooltip('选集')).dx,
        greaterThan(
            tester.getCenter(find.byKey(const Key('r34-fullscreen'))).dx));

    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    // Half-screen bottom sheet: shows current item (disabled) and next item.
    final current = find.byKey(const Key('r34-episode-42/fixture'));
    expect(current, findsOneWidget);
    expect(
        find.descendant(
            of: current, matching: find.byIcon(Icons.play_circle_filled)),
        findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('r34-episode-43/next')));
    await tester.tap(find.byKey(const Key('r34-episode-43/next')));
    await tester.pumpAndSettle();
    expect(selected, ['43/next']);
    selected.clear();
    platform.events[1]!.add(VideoEvent(eventType: VideoEventType.completed));
    await waitFor(() => selected.isNotEmpty);
    platform.events[1]!.add(VideoEvent(eventType: VideoEventType.bufferingEnd));
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(selected, ['43/next']);
  });

  playerTest('sources without a series cannot navigate recommendations',
      (tester) async {
    await open(tester);
    expect(
        tester
            .widget<IconButton>(find.byKey(const Key('r34-previous-episode')))
            .onPressed,
        isNull);
    expect(
        tester
            .widget<IconButton>(find.byKey(const Key('r34-next-episode')))
            .onPressed,
        isNull);
    expect(find.byTooltip('选集'), findsNothing);
  });

  playerTest('double tap zooms in and double tap again resets to fit',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    final surface = tester.getRect(find.byKey(const Key('r34-video-gestures')));
    final point = Offset(surface.center.dx + 70, surface.center.dy);
    double scale() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    Future<void> doubleTapAt(Offset position) async {
      await tester.tapAt(position);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await tester.pump();
      await tester.tapAt(position);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();
    }

    expect(scale(), closeTo(1, 0.01));
    await doubleTapAt(point);
    expect(scale(), closeTo(2, 0.05));

    await doubleTapAt(point);
    expect(scale(), closeTo(1, 0.01));
    expect(tester.takeException(), isNull);
  });

  playerTest('fullscreen landscape episode picker uses bottom drawer panel',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final selected = <String>[];
    await open(tester, episodes: const [
      VideoEpisode(id: '42/fixture', title: 'Episode one'),
      VideoEpisode(id: '43/next', title: 'Episode two'),
      VideoEpisode(id: '44/next', title: 'Episode three'),
    ], onEpisodeSelected: (episode) async {
      selected.add(episode.id);
    });
    await tester.tap(find.byKey(const Key('r34-fullscreen')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();

    final panel = find.byKey(const Key('r34-episodes-landscape-panel'));
    expect(panel, findsOneWidget);
    final sheet = tester.getRect(find.byType(BottomSheet));
    expect(sheet.bottom, closeTo(390, 1));
    expect(sheet.height, lessThanOrEqualTo(390));
    await tester.tap(find.byKey(const Key('r34-episode-43/next')));
    await tester.pumpAndSettle();
    expect(selected, ['43/next']);
    expect(panel, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 740), const Size(844, 390)]) {
    playerTest('half-screen episode sheet fits with enlarged text at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await open(tester,
          textScale: 2,
          episodes: const [
            VideoEpisode(
                id: '42/fixture',
                title:
                    'Episode two with a long title wrapping over several lines of text'),
            VideoEpisode(
                id: '43/next',
                title:
                    'Episode three with a long title wrapping over several lines of text'),
          ],
          onEpisodeSelected: (_) async {});
      await tester.tap(find.byTooltip('选集'));
      await tester.pumpAndSettle();
      expect(find.textContaining('选集（共'), findsOneWidget);
      expect(find.byKey(const Key('r34-episodes-close')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('r34-episode-43/next')));
      expect(tester.takeException(), isNull);
      // Close button dismisses the sheet.
      await tester.tap(find.byKey(const Key('r34-episodes-close')));
      await tester.pumpAndSettle();
      expect(find.textContaining('选集（共'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  playerTest(
      'failed episode request resumes original intent only in foreground',
      (tester) async {
    final result = Completer<void>();
    await open(tester, episodes: const [
      VideoEpisode(id: '42/fixture', title: 'One'),
      VideoEpisode(id: '43/next', title: 'Two'),
    ], onEpisodeSelected: (_) async {
      await playback.setPlaying(false);
      await result.future;
    });
    await tester.tap(find.byKey(const Key('r34-next-episode')));
    await Future<void>.delayed(Duration.zero);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    result.completeError(StateError('Temporary error'));
    await Future<void>.delayed(Duration.zero);
    expect(playback.value.isPlaying, isFalse);
    expect(platform.played, [1]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(playback.value.isPlaying, isTrue);
    expect(platform.played, [1, 1]);
  });

  playerTest('fullscreen back exits fullscreen first and restores system UI',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    await tester.tap(find.byKey(const Key('r34-fullscreen')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await Future<void>.delayed(Duration.zero);
    expect(find.byType(AppBar), findsNothing);
    final fullscreenVideo =
        tester.getRect(find.byKey(const ValueKey('native-player-1')));
    expect(fullscreenVideo.left, lessThanOrEqualTo(0));
    expect(fullscreenVideo.top, lessThanOrEqualTo(0));
    expect(fullscreenVideo.right, greaterThanOrEqualTo(844));
    expect(fullscreenVideo.bottom, greaterThanOrEqualTo(390),
        reason:
            'fullscreen crops the video to cover the complete landscape view');
    expect(
        systemCalls.any((call) =>
            call.method == 'SystemChrome.setEnabledSystemUIMode' &&
            call.arguments.toString().contains('immersiveSticky')),
        isTrue,
        reason:
            'fullscreen hides the system bars after the orientation change');
    final viewer =
        tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.scaleEnabled, isTrue);
    expect(viewer.maxScale, 5.0);
    expect(
        systemCalls
            .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
            .last
            .arguments,
        [
          'DeviceOrientation.landscapeLeft',
          'DeviceOrientation.landscapeRight'
        ]);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await Future<void>.delayed(Duration.zero);
    expect(find.byType(R34PlayerPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(R34PlayerPage), findsNothing);
    expect(platform.disposed, [1]);
    final orientations = systemCalls
        .where((c) => c.method == 'SystemChrome.setPreferredOrientations');
    expect(orientations.last.arguments,
        DeviceOrientation.values.map((v) => v.toString()).toList());
  });

  playerTest('background pauses and only resumes previously playing media',
      (tester) async {
    await open(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await Future<void>.delayed(Duration.zero);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(playback.value.isPlaying, isTrue);
    await playback.setPlaying(false);
    final played = platform.played.length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(platform.played.length, played);
    expect(playback.value.isPlaying, isFalse);
  });

  playerTest('failed native creation exposes retry and can recover',
      (tester) async {
    platform.failCreate = true;
    await open(tester);
    expect(find.text('视频播放失败'), findsOneWidget);
    platform.failCreate = false;
    await tester.tap(find.byKey(const Key('r34-player-retry')));
    await waitFor(() => playback.value.isInitialized && !playback.loading);
    await tester.pump();
    expect(find.byKey(const ValueKey('native-player-1')), findsOneWidget);
    expect(find.text('视频播放失败'), findsNothing);
  });

  playerTest('external opening is deduplicated and does not resume on return',
      (tester) async {
    final opened = Completer<bool>();
    var calls = 0;
    await open(tester, opener: () {
      calls++;
      return opened.future;
    });
    await tester.tap(find.byKey(const Key('r34-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('r34-external-open')));
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    expect(playback.value.isPlaying, isFalse);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('r34-more')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<PopupMenuItem<String>>(
                find.byKey(const Key('r34-external-open')))
            .enabled,
        isFalse);
    opened.complete(false);
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
    expect(
        find.descendant(
            of: find.byType(R34PlayerPage), matching: find.text('链接打开失败')),
        findsOneWidget);
  });

  playerTest('popping while native creation waits releases its late ID',
      (tester) async {
    final creation = Completer<int?>();
    platform.createLoader = () => creation.future;
    await open(tester, wait: false);
    await waitFor(() => platform.sources.isNotEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    platform.prepare(7);
    creation.complete(7);
    await waitFor(() => platform.disposed.contains(7));
    expect(platform.played, isEmpty);
    expect(tester.takeException(), isNull);
  });

  playerTest('quality control reparses and keeps the current position',
      (tester) async {
    await playback.close();
    playback.dispose();
    playback = R34Playback(
        id: '42/fixture',
        platform: platform,
        network: network,
        relayFactory: (uri) => R34StreamRelay.start(uri,
            client: ProxyHttpOverrides(null).createHttpClient(null)));
    await open(tester);
    await playback.seekTo(const Duration(seconds: 30));
    await tester.tap(find.byKey(const Key('r34-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('视频清晰度'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('r34-quality-720p')));
    await waitFor(() => network.requests == 2 && !playback.loading);
    await tester.pumpAndSettle();
    expect(playback.quality, '720p');
    expect(playback.value.position.inSeconds, 30);
    expect(platform.disposed, [1]);
    await tester.pumpWidget(const SizedBox());
    await playback.close();
    playback = R34Playback(
        id: '42/fixture',
        directStream: true,
        initialVideo: fixtureVideo(),
        initialQuality: '4K',
        network: network,
        platform: platform);
    await open(tester);
    expect(playback.quality, '720p');
    expect(network.requests, 2, reason: 'the supplied video is reused');
  });

  for (final size in [
    const Size(320, 740),
    const Size(844, 390),
    const Size(1280, 800)
  ]) {
    playerTest('player geometry and pixels at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      appdata.settings[50] = 'en';
      await open(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final frame =
          tester.getRect(find.byKey(const ValueKey('native-player-1')));
      final controls = tester.getRect(find.byKey(const Key('r34-seek')));
      final volume = tester.getRect(find.byKey(const Key('r34-volume-slider')));
      void checkVolumeRow({required bool fullscreen}) {
        final forward = tester.getRect(find.byIcon(Icons.skip_next));
        final mute = tester.getRect(find.byKey(const Key('r34-volume')));
        final slider =
            tester.getRect(find.byKey(const Key('r34-volume-slider')));
        final toggle = tester.getRect(find.byKey(const Key('r34-fullscreen')));
        expect(forward.right, lessThanOrEqualTo(mute.left));
        expect(mute.right, lessThanOrEqualTo(slider.left));
        expect(slider.right, lessThanOrEqualTo(toggle.left));
        expect(slider.center.dy, closeTo(forward.center.dy, 1));
        expect(slider.center.dy, closeTo(mute.center.dy, 1));
        expect(slider.width, greaterThan(slider.height));
        expect(slider.width, fullscreen ? 100 : (size.width == 320 ? 66 : 108));
        if (!fullscreen)
          expect(toggle.left - slider.right, greaterThanOrEqualTo(8));
        expect(toggle.right, lessThanOrEqualTo(size.width));
      }

      expect(frame.width / frame.height, closeTo(16 / 9, 0.01));
      if (size.width > size.height) {
        expect(frame.bottom, greaterThanOrEqualTo(controls.top));
      } else {
        expect(frame.bottom, lessThanOrEqualTo(controls.top));
      }
      expect(volume.top, greaterThan(controls.bottom));
      checkVolumeRow(fullscreen: false);
      expect(frame.left, greaterThanOrEqualTo(0));
      expect(frame.right, lessThanOrEqualTo(size.width));
      final title =
          tester.renderObject<RenderParagraph>(find.text(fixtureVideo().title));
      expect(title.text.style?.color, Colors.black);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('capture')));
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        // The center is covered by the translucent play button while paused.
        // Sample the visible frame away from that overlay to verify its pixels.
        final offset = ((frame.center.dy.floor()) * image.width +
                (frame.left + 24).floor()) *
            4;
        expect(pixels.getUint8(offset + 1), greaterThan(100));
        expect(pixels.getUint8(offset + 2), greaterThan(100));
        final appBar = tester.getRect(find.byType(AppBar));
        final titleBackground = ((appBar.top + 4).floor() * image.width +
                appBar.center.dx.floor()) *
            4;
        for (var channel = 0; channel < 3; channel++) {
          expect(pixels.getUint8(titleBackground + channel), 255);
        }
        if (const bool.fromEnvironment('R34_PLAYER_CAPTURE')) {
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          final file = File(
              '.ai-memory/20261213/r34-player-volume-title-${size.width.toInt()}.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(png.buffer.asUint8List());
        }
      } finally {
        image.dispose();
      }
      await tester.tapAt(volume.center);
      await tester.pump();
      expect(playback.value.volume, closeTo(0.5, 0.15));
      await tester.tap(find.byKey(const Key('r34-fullscreen')));
      await tester.pump();
      checkVolumeRow(fullscreen: true);
      expect(tester.takeException(), isNull);
      await tester
          .tapAt(tester.getCenter(find.byKey(const Key('r34-volume-slider'))));
      await tester.pump();
      expect(playback.value.volume, closeTo(0.5, 0.15));
    });
  }
}

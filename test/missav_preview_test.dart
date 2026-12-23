import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/missav/tile.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';

class _PreviewPlatform extends FakeR34Platform {
  bool _mixWithOthers = false;
  final mixing = <int, bool>{};
  final running = <int>{};

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {
    _mixWithOthers = mixWithOthers;
  }

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final mixWithOthers = _mixWithOthers;
    final id = await super.createWithOptions(options);
    if (id != null) mixing[id] = mixWithOthers;
    return id;
  }

  @override
  Future<void> play(int playerId) async {
    await super.play(playerId);
    // Native audio-focus loss can stop frames without updating Dart's button.
    if (mixing[playerId] != true) running.clear();
    running.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {
    running.remove(playerId);
    await super.pause(playerId);
  }

  @override
  Future<void> dispose(int playerId) async {
    running.remove(playerId);
    await super.dispose(playerId);
  }

  void advance(Duration duration) {
    for (final id in running) {
      positions[id] = positions[id]! + duration;
    }
  }
}

class _PreviewImages implements ImageManager {
  final pixel = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==');
  final gif = _animatedGif();

  static Uint8List _animatedGif() {
    final encoder = img.GifEncoder();
    final palette = img.PaletteUint8(2, 3)
      ..setRgb(0, 255, 0, 0)
      ..setRgb(1, 0, 255, 0);
    for (final index in [0, 1]) {
      final frame = img.Image(width: 1, height: 1, palette: palette)
        ..setPixelIndex(0, 0, index);
      encoder.addFrame(frame, duration: 10);
    }
    return encoder.finish()!;
  }

  @override
  Stream<DownloadProgress> getImage(String url,
      [Map<String, String>? headers]) async* {
    yield DownloadProgress(1, 1, url, '', url.endsWith('.gif') ? gif : pixel);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpUntilPreview(
    WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 20));
  }
  throw StateError('Preview fixture did not reach the expected branch');
}

Future<void> _waitForPreview(bool Function() ready) async {
  for (var attempt = 0; attempt < 1000; attempt++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('Preview fixture did not reach the expected branch');
}

Future<List<int>?> _gifPixel(WidgetTester tester, String id) async {
  final images = find.descendant(
      of: find.byKey(ValueKey('missav-video-$id')),
      matching: find.byType(RawImage));
  if (images.evaluate().isEmpty) return null;
  final image = tester.widget<RawImage>(images.first).image;
  if (image == null) return null;
  final bytes = await tester
      .runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba));
  if (bytes == null) return null;
  return bytes.buffer.asUint8List(bytes.offsetInBytes, 4).toList();
}

Future<void> _expectGifFrames(WidgetTester tester, List<String> ids) async {
  final pixels = {for (final id in ids) id: <String>{}};
  for (var attempt = 0; attempt < 40; attempt++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
    await tester.pump(const Duration(milliseconds: 50));
    for (final id in ids) {
      final pixel = await _gifPixel(tester, id);
      if (pixel != null) pixels[id]!.add(pixel.join(','));
    }
    if (pixels.values.every((frames) => frames.length >= 2)) return;
  }
  for (final entry in pixels.entries) {
    expect(entry.value, hasLength(2),
        reason: '${entry.key} must keep rendering different frame pixels');
  }
}

void main() {
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late VideoPlayerPlatform previousPlatform;
  late ImageManager? previousImages;
  late _PreviewPlatform platform;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    previousPlatform = VideoPlayerPlatform.instance;
    previousImages = ImageManager.cache;
    appdata = Appdata();
    ImageManager.cache = _PreviewImages();
    ComicSource.sources = [
      ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in')
        ..data['userAgent'] = 'Preview fixture UA'
    ];
    platform = _PreviewPlatform();
    VideoPlayerPlatform.instance = platform;
  });

  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    VideoPlayerPlatform.instance = previousPlatform;
    ImageManager.cache = previousImages;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  const videos = [
    MissAvVideoBrief(
        id: 'ssis-001',
        title: 'First',
        cover: '',
        previewUrl: 'https://cdn.example/preview.mp4'),
    MissAvVideoBrief(
        id: 'ssis-002',
        title: 'Second',
        cover: '',
        previewUrl: 'https://cdn.example/preview.webm'),
  ];

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(
            body: CustomScrollView(slivers: [
          MissAvGrid(videos: videos),
          SliverToBoxAdapter(child: SizedBox(height: 1200))
        ]))));
    await tester.pump();
  }

  Future<void> toggle(WidgetTester tester, String id) async {
    await tester.tap(find.byKey(ValueKey('missav-preview-$id')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> stop(WidgetTester tester) async {
    final expected = platform.sources.length;
    final pending = stopMissAvPreview();
    // Stream cancellation crosses the plugin's real and widget-test clocks.
    await tester.runAsync(
        () => _waitForPreview(() => platform.disposed.length == expected));
    await tester.pump();
    await pending;
  }

  testWidgets(
      'previews play together and stopping one leaves the other playing',
      (tester) async {
    await open(tester);
    expect(platform.sources, isEmpty);
    await toggle(tester, 'ssis-001');
    expect(
        platform.sources.single.httpHeaders['Referer'], 'https://missav.ai/');
    expect(platform.sources.single.httpHeaders.containsKey('Cookie'), isFalse);
    expect(platform.played, [1]);
    await toggle(tester, 'ssis-002');
    expect(find.byTooltip('停止预览'), findsNWidgets(2));
    await _pumpUntilPreview(tester, () => platform.sources.length == 2);
    expect(platform.sources, hasLength(2));
    expect(tester.takeException(), isNull);
    expect(platform.disposed, isEmpty);
    expect(platform.played, [1, 2]);
    expect(platform.mixing, {1: true, 2: true});
    expect(platform.running, {1, 2});
    final before = Map<int, Duration>.of(platform.positions);
    platform.advance(const Duration(seconds: 1));
    for (final id in [1, 2]) {
      expect(platform.positions[id], before[id]! + const Duration(seconds: 1));
    }
    await toggle(tester, 'ssis-001');
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(1)));
    expect(platform.disposed, contains(1));
    expect(platform.disposed, isNot(contains(2)));
    expect(platform.running, {2});
    final secondPosition = platform.positions[2]!;
    platform.advance(const Duration(seconds: 1));
    expect(platform.positions[2], secondPosition + const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(2)));
    expect(platform.disposed, contains(2));
  });

  testWidgets('scrolling keeps the preview playing without a detail navigation',
      (tester) async {
    await open(tester);
    await toggle(tester, 'ssis-001');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(platform.disposed, isEmpty);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 250));
    await tester.pumpAndSettle();
    expect(find.byTooltip('停止预览'), findsOneWidget);
    expect(platform.played, [1]);
    await tester.pumpWidget(const SizedBox());
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(1)));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'two-column preview has a compact visual and full-size tap target',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await open(tester);
    expect(
        tester.getSize(find.byKey(const ValueKey('missav-preview-ssis-001'))),
        const Size(48, 48));
    expect(
        tester.getSize(
            find.byKey(const ValueKey('missav-preview-visual-ssis-001'))),
        const Size(24, 24));
    await toggle(tester, 'ssis-001');
    expect(platform.played, [1]);
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await stop(tester);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'refresh-style reset discards preview state without restarting it',
      (tester) async {
    await open(tester);
    await toggle(tester, 'ssis-001');
    await toggle(tester, 'ssis-002');
    await stop(tester);
    await tester.pump();
    expect(find.byTooltip('停止预览'), findsNothing);
    expect(find.byTooltip('播放预览'), findsNWidgets(2));
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(1)));
    await open(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(platform.sources, hasLength(2));
    expect(platform.played, [1, 2]);
    expect(platform.disposed, containsAll([1, 2]));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed preview keeps the card available and can retry',
      (tester) async {
    await open(tester);
    platform.failPlay = true;
    await toggle(tester, 'ssis-001');
    expect(find.byTooltip('停止预览'), findsNothing);
    expect(find.text('First'), findsOneWidget);
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(1)));
    expect(platform.disposed, contains(1));
    platform.failPlay = false;
    await toggle(tester, 'ssis-001');
    expect(platform.played, [2]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('GIF preview uses image decoding without a video controller',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: CustomScrollView(slivers: [
          MissAvGrid(videos: MissAvParser.videoList('''
            <article data-pica-preview="https://cdn.example/preview.gif"
                data-pica-preview-type="image/gif">
              <div><a class="thumbnail group" href="/cn/ssis-003" title="GIF fixture">
                <img src="https://cdn.example/cover.jpg">
              </a></div>
              <a href="/cn/ssis-003">GIF fixture</a>
            </article>
          '''))
        ]))));
    await tester.pump();
    await toggle(tester, 'ssis-003');
    expect(platform.sources, isEmpty);
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await _expectGifFrames(tester, ['ssis-003']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('multiple GIFs keep playing independently', (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(
            body: CustomScrollView(slivers: [
          MissAvGrid(videos: [
            MissAvVideoBrief(
                id: 'ssis-003',
                title: 'First GIF',
                cover: '',
                previewUrl: 'https://cdn.example/first.gif'),
            MissAvVideoBrief(
                id: 'ssis-004',
                title: 'Second GIF',
                cover: '',
                previewUrl: 'https://cdn.example/second.gif'),
          ]),
        ]))));
    await toggle(tester, 'ssis-003');
    await _expectGifFrames(tester, ['ssis-003']);
    await toggle(tester, 'ssis-004');
    expect(find.byTooltip('停止预览'), findsNWidgets(2));
    expect(platform.sources, isEmpty);
    await _expectGifFrames(tester, ['ssis-003', 'ssis-004']);
    await toggle(tester, 'ssis-003');
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await _expectGifFrames(tester, ['ssis-004']);
    await stop(tester);
    await tester.pump();
    expect(find.byTooltip('停止预览'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('previews in separate grids are not mutually exclusive',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: CustomScrollView(slivers: [
          MissAvGrid(videos: [videos[0]]),
          MissAvGrid(videos: [videos[1]]),
        ]))));
    await toggle(tester, 'ssis-001');
    await toggle(tester, 'ssis-002');
    expect(find.byTooltip('停止预览'), findsNWidgets(2));
    expect(platform.played, [1, 2]);
    expect(platform.disposed, isEmpty);
    expect(platform.running, {1, 2});
    await stop(tester);
    await tester.pump();
    expect(platform.disposed, containsAll([1, 2]));
    await tester.pumpWidget(const SizedBox());
  });
}

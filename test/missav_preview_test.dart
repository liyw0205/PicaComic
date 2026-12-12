import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/missav/tile.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/rule34video_player_fakes.dart';

class _PreviewImages implements ImageManager {
  final pixel = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==');

  @override
  Stream<DownloadProgress> getImage(String url,
      [Map<String, String>? headers]) async* {
    yield DownloadProgress(1, 1, url, '', pixel);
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

void main() {
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late VideoPlayerPlatform previousPlatform;
  late ImageManager? previousImages;
  late FakeR34Platform platform;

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
    platform = FakeR34Platform();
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
    await toggle(tester, 'ssis-001');
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await tester
        .runAsync(() => _waitForPreview(() => platform.disposed.contains(1)));
    expect(platform.disposed, contains(1));
    expect(platform.disposed, isNot(contains(2)));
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

  testWidgets('preview restores the full-size visual and tap target',
      (tester) async {
    await open(tester);
    expect(
        tester.getSize(find.byKey(const ValueKey('missav-preview-ssis-001'))),
        const Size(48, 48));
    expect(
        tester.getSize(
            find.byKey(const ValueKey('missav-preview-visual-ssis-001'))),
        const Size(48, 48));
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
        home: const Scaffold(
            body: CustomScrollView(slivers: [
          MissAvGrid(videos: [
            MissAvVideoBrief(
                id: 'ssis-003',
                title: 'GIF fixture',
                cover: '',
                previewUrl: 'https://cdn.example/preview.gif',
                previewMimeType: 'image/gif')
          ])
        ]))));
    await tester.pump();
    await toggle(tester, 'ssis-003');
    expect(platform.sources, isEmpty);
    expect(find.byTooltip('停止预览'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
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
    await toggle(tester, 'ssis-004');
    expect(find.byTooltip('停止预览'), findsNWidgets(2));
    expect(platform.sources, isEmpty);
    await toggle(tester, 'ssis-003');
    expect(find.byTooltip('停止预览'), findsOneWidget);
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
    await stop(tester);
    await tester.pump();
    expect(platform.disposed, containsAll([1, 2]));
    await tester.pumpWidget(const SizedBox());
  });
}

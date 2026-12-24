import 'dart:async';
import 'package:pica_comic/pages/reader/reader_image_display.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _PreparingItem extends DownloadingItem {
  _PreparingItem(DownloadType type)
      : super(null, null, null, 'fixture', type: type);

  @override
  bool get countsBytes => true;
  @override
  String get title => 'Fixture';
  @override
  String get cover => '';
  @override
  Future<Map<int, List<String>>> getLinks() async => {};
  @override
  Stream<DownloadProgress> downloadImage(String link) => const Stream.empty();
  @override
  Map<String, dynamic> toMap() => toBaseMap();
  @override
  FutureOr<DownloadedItem> toDownloadedItem() => throw UnimplementedError();
}

class _ProgressItem extends DownloadingItem {
  _ProgressItem({
    required this.total,
    required this.downloaded,
    required this.speed,
    this.countsBytesValue = true,
    this.bytes = 0,
    String id = 'progress-fixture',
  }) : super(null, null, null, id, type: DownloadType.rule34video);

  final int total;
  final int downloaded;
  final int speed;
  final bool countsBytesValue;
  final int bytes;

  @override
  bool get countsBytes => countsBytesValue;
  @override
  int get totalPages => total;
  @override
  int get downloadedPages => downloaded;
  @override
  int get currentSpeed => speed;
  @override
  int get downloadedBytes => bytes;
  @override
  String get title => 'Progress fixture';
  @override
  String get cover => '';
  @override
  Future<Map<int, List<String>>> getLinks() async => {};
  @override
  Stream<DownloadProgress> downloadImage(String link) => const Stream.empty();
  @override
  Map<String, dynamic> toMap() => toBaseMap();
  @override
  FutureOr<DownloadedItem> toDownloadedItem() => throw UnimplementedError();
}

Future<void> _primeCover(WidgetTester tester) async {
  final image = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.white, ui.BlendMode.src);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(1, 1);
    } finally {
      picture.dispose();
    }
  });
  PaintingBinding.instance.imageCache.putIfAbsent(
    const CachedImageProvider(''),
    () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image!))),
  );
}

void _useDownloadingItem(DownloadingItem item) {
  final manager = DownloadManager();
  final previous = List<DownloadingItem>.of(manager.downloading);
  final wasDownloading = manager.isDownloading;
  manager.downloading
    ..clear()
    ..add(item);
  manager.isDownloading = true;
  addTearDown(() {
    manager.downloading
      ..clear()
      ..addAll(previous);
    manager.isDownloading = wasDownloading;
  });
}

void main() {
  AppTranslation.translations = const {};

  test('remaining download time keeps at least minutes and seconds', () {
    expect(formatDownloadRemaining(30), '0:30');
    expect(formatDownloadRemaining(90), '1:30');
    expect(formatDownloadRemaining(3600), '1:00:00');
    expect(formatDownloadRemaining(3661), '1:01:01');
    expect(formatDownloadRemaining(86400), '1:00:00:00');
    expect(formatDownloadRemaining(90061), '1:01:01:01');
  });

  testWidgets(
      'download tile shows speed, eta and a percentage following progress',
      (tester) async {
    _useDownloadingItem(_ProgressItem(total: 100, downloaded: 25, speed: 10));
    await _primeCover(tester);
    addTearDown(() {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
    await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
    expect(find.text('10 B/s'), findsOneWidget);
    expect(find.text('0:08'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        closeTo(0.25, 1e-9));
    final firstLeft = tester.getCenter(find.text('25%')).dx;

    DownloadManager().downloading
      ..clear()
      ..add(_ProgressItem(
          total: 100, downloaded: 75, speed: 10, id: 'progress-fixture-2'));
    await tester.pumpWidget(
        const MaterialApp(home: DownloadingPage(key: ValueKey('second'))));
    expect(find.text('75%'), findsOneWidget);
    expect(find.text('0:03'), findsOneWidget);
    final secondLeft = tester.getCenter(find.text('75%')).dx;
    expect(secondLeft, greaterThan(firstLeft));
    await tester.pumpWidget(const SizedBox());
  });

  test('per-item pause and resume updates paused state and manager listeners',
      () async {
    final manager = DownloadManager();
    final item = _ProgressItem(
        total: 100, downloaded: 10, speed: 10, id: 'pause-item-unit');
    final previous = List<DownloadingItem>.of(manager.downloading);
    final wasDownloading = manager.isDownloading;
    manager.downloading
      ..clear()
      ..add(item);
    manager.isDownloading = true;
    var notifications = 0;
    void listener() => notifications++;
    manager.addListener(listener);
    try {
      await manager.toggleItemPause(item, runQueue: false);
      expect(manager.isItemPaused(item), isTrue);
      expect(notifications, greaterThan(0));
      await manager.toggleItemPause(item, runQueue: false);
      expect(manager.isItemPaused(item), isFalse);
    } finally {
      manager.removeListener(listener);
      manager.downloading
        ..clear()
        ..addAll(previous);
      manager.isDownloading = wasDownloading;
    }
  });

  testWidgets('download tile renders dedicated pause/resume and cancel buttons',
      (tester) async {
    final item = _ProgressItem(
        total: 100, downloaded: 10, speed: 10, id: 'pause-btn-render');
    final manager = DownloadManager();
    final previous = List<DownloadingItem>.of(manager.downloading);
    final wasDownloading = manager.isDownloading;
    manager.downloading
      ..clear()
      ..add(item);
    manager.isDownloading = true;
    addTearDown(() {
      manager.downloading
        ..clear()
        ..addAll(previous);
      manager.isDownloading = wasDownloading;
    });
    await _primeCover(tester);
    await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
    expect(find.byKey(Key('download-item-toggle-${item.id}')), findsOneWidget);
    expect(find.byKey(Key('download-item-cancel-${item.id}')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('count-based download estimates eta from downloaded bytes',
      (tester) async {
    _useDownloadingItem(_ProgressItem(
        total: 10,
        downloaded: 2,
        speed: 100,
        countsBytesValue: false,
        bytes: 1000));
    await _primeCover(tester);
    addTearDown(() {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
    await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
    expect(find.text('100 B/s'), findsOneWidget);
    expect(find.text('0:40'), findsOneWidget);
    expect(find.text('20%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed download shows short failure reason when available',
      (tester) async {
    final manager = DownloadManager();
    final item = _ProgressItem(total: 0, downloaded: 0, speed: 0)
      ..failureReason = '需 CF 验证后重试';
    final previous = List<DownloadingItem>.of(manager.downloading);
    final prevError = manager.error;
    manager.downloading
      ..clear()
      ..add(item);
    manager.setErrorForTesting(true);
    addTearDown(() {
      manager.downloading
        ..clear()
        ..addAll(previous);
      manager.setErrorForTesting(prevError);
    });
    await _primeCover(tester);
    await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
    expect(find.text('需 CF 验证后重试'), findsOneWidget);
    expect(find.text('获取视频信息失败'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final type in [DownloadType.ehentai, DownloadType.rule34video]) {
    testWidgets('preparation label uses source type for ${type.name}',
        (tester) async {
      final manager = DownloadManager();
      final previous = List<DownloadingItem>.of(manager.downloading);
      manager.downloading
        ..clear()
        ..add(_PreparingItem(type));
      addTearDown(() {
        manager.downloading
          ..clear()
          ..addAll(previous);
      });

      await _primeCover(tester);
      await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
      final isVideo = type == DownloadType.rule34video;
      expect(find.text(isVideo ? '获取视频信息...' : '获取图片信息...'), findsOneWidget);
      expect(find.text(isVideo ? '获取图片信息...' : '获取视频信息...'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
  }

  test('reader image error description classifies common failure reasons', () {
    expect(describeReaderImageError('connection timed out'), contains('超时'));
    expect(
        describeReaderImageError('DioException status:403'), contains('403'));
    expect(describeReaderImageError('HTTP 429 too many'), contains('429'));
    expect(describeReaderImageError('socket closed'), contains('重试'));
  });

  testWidgets('download tile expands to show byte summary and retry action',
      (tester) async {
    final item = _ProgressItem(
        total: 100, downloaded: 25, speed: 10, id: 'expand-item-test')
      ..failureReason = '需 CF 验证后重试';
    final manager = DownloadManager();
    final previous = List<DownloadingItem>.of(manager.downloading);
    final wasDownloading = manager.isDownloading;
    manager.downloading
      ..clear()
      ..add(item);
    manager.isDownloading = false;
    addTearDown(() {
      manager.downloading
        ..clear()
        ..addAll(previous);
      manager.isDownloading = wasDownloading;
    });
    await _primeCover(tester);
    await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
    expect(find.byKey(Key('download-item-retry-${item.id}')), findsNothing);
    await tester.tap(find.byKey(Key('download-item-toggle-${item.id}')).first,
        warnIfMissed: false);
    // Tap on card area (title) to expand details
    await tester.tap(find.text(item.title).first);
    await tester.pump();
    expect(find.byKey(Key('download-item-retry-${item.id}')), findsOneWidget);
    expect(find.textContaining('失败原因'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

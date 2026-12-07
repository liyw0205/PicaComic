import 'dart:async';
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

void main() {
  AppTranslation.translations = const {};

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
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image!))),
      );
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
}

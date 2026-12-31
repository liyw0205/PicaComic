import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../image_manager.dart';
import 'base_image_provider.dart';
import 'cached_image.dart' as image_provider;
import 'image_task_scope.dart';
import '../local_library/library.dart';

/// Function which is called after loading the image failed.
typedef ErrorListener = void Function();

class CachedImageProvider
    extends BaseImageProvider<image_provider.CachedImageProvider> {
  /// Image provider for normal image.
  const CachedImageProvider(this.url,
      {this.headers, this.sourceKey, this.decodeWidth})
      : _localCacheKey = null;

  const CachedImageProvider._local(this.url, this._localCacheKey, this.headers,
      this.sourceKey, this.decodeWidth);

  final String url;

  /// Optional decode width so grid covers are not decoded at full resolution.
  ///
  /// Deliberately not part of [key]: one decoded cover is shared by the list,
  /// detail and search pages, which keeps the bounded image cache effective
  /// while scrolling. The first requester fixes the decode size.
  final int? decodeWidth;

  final Map<String, String>? headers;

  final String? sourceKey;
  final String? _localCacheKey;

  @override
  Future<Uint8List> load(StreamController<ImageChunkEvent> chunkEvents) async {
    return loadWithCancellation(chunkEvents, ImageLoadCancellation());
  }

  @override
  Future<Uint8List> loadWithCancellation(
    StreamController<ImageChunkEvent> chunkEvents,
    ImageLoadCancellation cancellation,
  ) async {
    chunkEvents.add(const ImageChunkEvent(
        cumulativeBytesLoaded: 0, expectedTotalBytes: 100));
    var manager = ImageManager();
    DownloadProgress? finishProgress;

    final stream = url.startsWith('local-library://cover/')
        ? LocalLibrary.instance.loadCover(url)
        : sourceKey == null
            ? manager.getImage(url, headers)
            : manager.getCustomThumbnail(url, sourceKey!);

    final owner = Object();
    final iterator = StreamIterator(
      ImageManager.withTaskOwner(stream, owner),
    );
    cancellation.register(() async {
      ImageManager.cancelTasksForOwner(owner);
      await iterator.cancel();
    });

    try {
      while (await iterator.moveNext()) {
        final progress = iterator.current;
        if (progress.currentBytes == progress.expectedBytes) {
          finishProgress = progress;
        }
        chunkEvents.add(ImageChunkEvent(
            cumulativeBytesLoaded: progress.currentBytes,
            expectedTotalBytes: progress.expectedBytes));
      }
    } finally {
      await iterator.cancel();
    }

    if (cancellation.isCancelled) {
      throw const ImageTaskCancelledException();
    }

    if (finishProgress == null) {
      throw StateError('Image stream ended without a completed image');
    }
    if (finishProgress.data != null) {
      return finishProgress.data!;
    }

    var file = finishProgress.getFile();
    return await file.readAsBytes();
  }

  @override
  Future<CachedImageProvider> obtainKey(ImageConfiguration configuration) {
    if (_localCacheKey == null && url.startsWith('local-library://cover/')) {
      final library = LocalLibrary.instance;
      final id = Uri.parse(url).pathSegments.single;
      final book = library.index.book(id);
      final root = book == null ? null : library.index.root(book.rootId);
      return SynchronousFuture(CachedImageProvider._local(
          url,
          '$url#${root?.scannedAt.millisecondsSinceEpoch ?? 'removed'}',
          headers,
          sourceKey,
          decodeWidth));
    }
    return SynchronousFuture(this);
  }

  @override
  int? get decodeTargetWidth => decodeWidth;

  @override
  String get key => _localCacheKey ?? url;
}

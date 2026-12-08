import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../network/custom_download_model.dart';
import '../network/download.dart';
import '../network/hitomi_network/hitomi_models.dart';
import '../network/jm_network/jm_image.dart';
import '../network/rule34video/download.dart';
import '../network/rule34video/models.dart';
import '../tools/atomic_file.dart';
import 'cache_manager.dart';
import 'history.dart';
import 'history_widget.dart';
import 'local_library/images.dart';
import 'local_library/library.dart';

class HistoryWidgetCoverResolver {
  HistoryWidgetCoverResolver({
    Future<String?> Function(String)? findCache,
    Directory? cacheDirectory,
    DownloadManager? downloads,
    LocalLibrary? library,
  })  : _findCache = findCache ?? ((key) => CacheManager().findCache(key)),
        _cacheDirectory = cacheDirectory,
        _downloads = downloads,
        _library = library;

  final Future<String?> Function(String) _findCache;
  final Directory? _cacheDirectory;
  final DownloadManager? _downloads;
  final LocalLibrary? _library;

  Future<File?> resolve(History history) async {
    final entry = HistoryWidgetEntry.fromHistory(history);
    if (history.type == HistoryType.localFolder) {
      final library = _library ?? LocalLibrary.instance;
      final book = library.index.book(history.target);
      final root = book == null ? null : library.index.root(book.rootId);
      if (book == null || root == null || root.needsReattach) return null;
      final page = book.chapters
          .expand((chapter) => chapter.pages)
          .where((page) => page.id == book.coverPageId)
          .firstOrNull;
      if (page == null) return null;
      root.location.identityReference(page.reference);
      if (!root.location.isDocument) {
        return _safeFile(
            page.reference, Directory(root.location.root.reference));
      }
      return _cached(LocalLibraryImages.key(root, page));
    }
    if (entry.identity.sourceKey == null) return null;
    try {
      final downloads = _downloads ?? DownloadManager();
      final id = _downloadId(history, entry.identity.sourceKey!, downloads);
      if (id != null && downloads.path != null && downloads.isExists(id)) {
        final comic = await downloads.getComicOrNull(id);
        final matches = entry.identity.videoId != null
            ? comic is R34DownloadedVideo &&
                comic.video.number == entry.identity.videoId!.split('/').first
            : history.type.value >= 0 && history.type.value <= 5
                ? comic?.type.index == history.type.value
                : comic is CustomDownloadedItem &&
                    comic.sourceKey == entry.identity.sourceKey &&
                    comic.comicId == history.target;
        if (matches) {
          final file = await _safeFile(
              downloads.getCover(id).path, Directory(downloads.path!));
          if (file != null) return file;
        }
      }
    } catch (_) {
      // An unavailable download directory must not hide an existing cache.
    }
    final cover = history.cover.isNotEmpty
        ? history.cover
        : history.type == HistoryType.jmComic
            ? getJmCoverUrl(history.target)
            : '';
    if (cover.isEmpty) return null;
    final cached = await _cached('${entry.identity.sourceKey}$cover');
    if (cached != null) return cached;
    if (history.type.value >= 0 && history.type.value <= 5 ||
        entry.identity.videoId != null) {
      return _cached(cover);
    }
    return null;
  }

  Future<File?> _cached(String key) async {
    final cached = await _findCache(key);
    return cached == null
        ? null
        : _safeFile(
            cached, _cacheDirectory ?? Directory(CacheManager.cachePath));
  }

  static String? _downloadId(
      History history, String sourceKey, DownloadManager downloads) {
    final target = history.target;
    if (sourceKey == rule34videoKey) {
      final id = r34HistoryVideoId(target);
      return id == null ? null : r34DownloadId(id.split('/').first);
    }
    return switch (history.type.value) {
      0 => target,
      1 => () {
          final parts = Uri.tryParse(target)?.pathSegments;
          if (parts == null ||
              parts.length < 2 ||
              parts.first != 'g' ||
              !RegExp(r'^\d+$').hasMatch(parts[1])) {
            return null;
          }
          return parts[1];
        }(),
      2 => 'jm$target',
      3 => () {
          final id = hitomiGalleryIdFromTarget(target);
          return id == null ? null : 'hitomi$id';
        }(),
      4 => 'Ht$target',
      5 => 'nhentai$target',
      _ => downloads.generateId(sourceKey, target),
    };
  }

  static Future<File?> _safeFile(String reference, Directory root) async {
    final file = File(reference);
    if (!file.isAbsolute ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    final canonicalRoot = await root.resolveSymbolicLinks();
    final canonicalFile = await file.resolveSymbolicLinks();
    if (!path.isWithin(canonicalRoot, canonicalFile)) return null;
    return File(canonicalFile);
  }
}

class HistoryWidgetThumbnails {
  HistoryWidgetThumbnails(this.directory,
      {Future<void> Function(File, List<int>)? writeBytes})
      : _writeBytes = writeBytes ?? writeBytesFileAtomically;

  static const maxSourceBytes = 8 * 1024 * 1024;
  static const maxBytes = 96 * 1024;
  static const maxWidth = 120;
  static const maxHeight = 168;
  static final _name = RegExp(r'^[a-f0-9]{64}\.png$');
  final Directory directory;
  final Future<void> Function(File, List<int>) _writeBytes;

  Future<void> _checkDirectory() async {
    await directory.create(recursive: true);
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await directory.resolveSymbolicLinks() != directory.absolute.path) {
      throw const FileSystemException('Invalid widget thumbnail directory');
    }
  }

  Future<String> create(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.resolveSymbolicLinks() != file.absolute.path) {
      throw const FileSystemException('Invalid widget cover file');
    }
    final size = await file.length();
    if (size < 1 || size > maxSourceBytes) {
      throw const FormatException('Widget cover exceeds input budget');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxSourceBytes + 1)) {
      bytes.add(chunk);
      if (bytes.length > maxSourceBytes) {
        throw const FormatException('Widget cover exceeds input budget');
      }
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes.takeBytes());
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width < 1 ||
          descriptor.height < 1 ||
          descriptor.width > 32768 ||
          descriptor.height > 32768 ||
          descriptor.width * descriptor.height > 32 * 1000 * 1000) {
        throw const FormatException('Widget cover exceeds pixel budget');
      }
      final scale = math.min(1.0,
          math.min(maxWidth / descriptor.width, maxHeight / descriptor.height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).floor()),
        targetHeight: math.max(1, (descriptor.height * scale).floor()),
      );
      image = (await codec.getNextFrame()).image;
      final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
      if (encoded == null || encoded.lengthInBytes > maxBytes) {
        throw const FormatException('Widget thumbnail exceeds output budget');
      }
      final png = encoded.buffer
          .asUint8List(encoded.offsetInBytes, encoded.lengthInBytes);
      final name = '${sha256.convert(png)}.png';
      await _checkDirectory();
      await _writeBytes(File(path.join(directory.path, name)), png);
      return name;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<void> prune(HistoryWidgetSnapshot? snapshot) async {
    await _checkDirectory();
    final keep = snapshot?.entries
            .map((entry) => entry.thumbnail)
            .whereType<String>()
            .toSet() ??
        <String>{};
    await for (final entry in directory.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (entry is File && _name.hasMatch(name) && !keep.contains(name)) {
        await entry.delete();
      } else if (entry is Directory && name.startsWith('.pica-export-')) {
        await entry.delete(recursive: true);
      }
    }
  }
}

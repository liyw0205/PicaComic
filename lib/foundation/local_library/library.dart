import 'dart:io';

import 'package:file_selector/file_selector.dart';

import '../../network/download_progress.dart';
import '../app.dart';
import 'android_access.dart';
import 'file_access.dart';
import 'images.dart';
import 'index.dart';
import 'location.dart';
import 'scan.dart';
import 'scan_task.dart';

class LocalLibrary {
  LocalLibrary(this.index, this.images);
  static LocalLibrary? _instance;
  static LocalLibrary get instance => _instance ??= LocalLibrary(
      LocalLibraryIndex('${App.dataPath}/local_library.db'),
      LocalLibraryImages());

  static bool get supported => Platform.isAndroid || App.isDesktop;
  final LocalLibraryIndex index;
  final LocalLibraryImages images;

  Future<void> beginRestore() {
    index.invalidateScans();
    return images.beginRestore();
  }

  void finishRestore() => images.finishRestore();

  Future<LocalLibraryLocation?> pick() async {
    if (Platform.isAndroid) {
      final access = await AndroidLocalDirectoryAccess.pick();
      if (access == null) return null;
      await access.close();
      return access.location;
    }
    if (!App.isDesktop) throw UnsupportedError('Local directory access');
    final path = await getDirectoryPath();
    if (path == null) return null;
    final directory = Directory(path);
    final parts = directory.uri.pathSegments.where((part) => part.isNotEmpty);
    return LocalLibraryLocation.file(path, parts.isEmpty ? path : parts.last);
  }

  LocalLibraryScanTask scan(LocalLibraryLocation location, LocalScanMode mode,
      {String? reattachRootId}) {
    final documents = location.isDocument
        ? AndroidLocalDirectoryAccess(location.tree!, location.root)
        : null;
    return LocalLibraryScanTask(
        index: index,
        location: location,
        access: documents ?? LocalFileDirectoryAccess(),
        mode: mode,
        reattachRootId: reattachRootId,
        closeAccess: documents?.close);
  }

  String cover(LocalLibraryBook book) =>
      Uri(scheme: 'local-library', host: 'cover', pathSegments: [book.id])
          .toString();

  Stream<DownloadProgress> loadCover(String reference) async* {
    final uri = Uri.parse(reference);
    if (uri.scheme != 'local-library' ||
        uri.host != 'cover' ||
        uri.pathSegments.length != 1) {
      throw const FormatException('Invalid local cover');
    }
    final book = index.book(uri.pathSegments.single);
    final root = book == null ? null : index.root(book.rootId);
    if (book == null || root == null) {
      throw const FileSystemException('本地目录已移除，请重新关联');
    }
    final page = book.chapters
        .expand((chapter) => chapter.pages)
        .firstWhere((page) => page.id == book.coverPageId);
    yield* images.load(root, page);
  }
}

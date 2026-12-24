import 'dart:io';

class DownloadResidueReport {
  const DownloadResidueReport({
    required this.fileCount,
    required this.totalBytes,
    required this.files,
    required this.emptyDirs,
  });

  final int fileCount;
  final int totalBytes;
  final List<String> files;
  final List<String> emptyDirs;

  bool get isEmpty => fileCount == 0;
}

/// Scans only clearly-identified temporary download artifacts inside task
/// folders that are NOT in the current download queue:
/// - `hls-*` folders (stale segmented HLS cache folders)
/// - `*.part` and `*.download` temporary files
/// Finished videos (`video.mp4`, `*.m3u8`) and covers are never selected.
class DownloadResidueCleaner {
  static String _norm(String path) =>
      path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');

  static Future<DownloadResidueReport> scan({
    required Directory root,
    required Set<String> activeTaskDirectories,
  }) async {
    final files = <String>[];
    final dirs = <String>[];
    var bytes = 0;
    if (!await root.exists()) {
      return const DownloadResidueReport(
          fileCount: 0, totalBytes: 0, files: [], emptyDirs: []);
    }
    final active = activeTaskDirectories.map(_norm).toSet();

    Future<void> addFile(File file) async {
      try {
        bytes += await file.length();
        files.add(file.path);
      } catch (_) {}
    }

    await for (final entity in root.list()) {
      if (entity is! Directory) continue;
      if (active.contains(_norm(entity.path))) continue;
      await for (final sub in entity.list()) {
        if (sub is File) {
          final name = sub.uri.pathSegments.last;
          if (name.endsWith('.part') || name.endsWith('.download')) {
            await addFile(sub);
          }
        } else if (sub is Directory) {
          final base = sub.uri.pathSegments.where((s) => s.isNotEmpty).last;
          if (base.startsWith('hls-')) {
            await for (final inner in sub.list()) {
              if (inner is File) await addFile(inner);
            }
            dirs.add(sub.path);
          }
        }
      }
    }
    return DownloadResidueReport(
        fileCount: files.length,
        totalBytes: bytes,
        files: files,
        emptyDirs: dirs);
  }

  static Future<int> clean(DownloadResidueReport report) async {
    var removed = 0;
    for (final path in report.files) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
          removed++;
        }
      } catch (_) {}
    }
    for (final dirPath in report.emptyDirs) {
      try {
        final dir = Directory(dirPath);
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    }
    return removed;
  }
}

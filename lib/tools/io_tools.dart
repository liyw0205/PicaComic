import 'dart:convert';
import 'dart:io';
import 'package:sqlite3/sqlite3.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/checker.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/tools/data_backup.dart';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/comment_snapshots/store.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_backup.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart'
    show ReaderTranslationTasks;
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/tools/io_extensions.dart';
import 'package:zip_flutter/zip_flutter.dart';

import '../foundation/app.dart';
import '../foundation/local_library/index.dart';
import '../foundation/local_library/library.dart';

Future<double> getFolderSize(Directory path) async {
  double total = 0;
  for (var f in path.listSync(recursive: true)) {
    if (FileSystemEntity.typeSync(f.path) == FileSystemEntityType.file) {
      total += File(f.path).lengthSync() / 1024 / 1024;
    }
  }
  return total;
}

enum ComicExportResult { saved, cancelled, failed }

Future<ComicExportResult> exportComic(String id, String name,
    [List<String>? epNames]) async {
  try {
    return await exportComicArchives([
      ExportComicData(id, downloadManager.path!, name, epNames,
          downloadManager.getDirectory(id)),
    ]);
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, 'IO', '${safeNetworkError(e)}\n$s');
    return ComicExportResult.failed;
  }
}

Future<ComicExportResult> exportComics(List<DownloadedItem> comics) async {
  if (comics.isEmpty) return ComicExportResult.failed;
  try {
    return await exportComicArchives([
      for (final comic in comics)
        ExportComicData(comic.id, downloadManager.path!, comic.name, comic.eps,
            downloadManager.getDirectory(comic.id)),
    ]);
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, 'IO', '${safeNetworkError(e)}\n$s');
    return ComicExportResult.failed;
  }
}

Future<ComicExportResult> exportComicArchives(
  List<ExportComicData> comics, {
  Future<bool> Function(String path)? saveFile,
  Directory? temporaryRoot,
}) async {
  if (comics.isEmpty) return ComicExportResult.failed;
  Directory? work;
  try {
    work = await (temporaryRoot ?? Directory(App.cachePath))
        .createTemp('zip-export-');
    final name = comics.length == 1
        ? sanitizeFileName(comics.single.name, maxLength: 251)
        : 'comics';
    final output = '${work.path}/$name.zip';
    await compute(_writeComicArchive, (comics: comics, output: output));
    return await (saveFile ?? _saveComicArchive)(output)
        ? ComicExportResult.saved
        : ComicExportResult.cancelled;
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, 'IO', '${safeNetworkError(e)}\n$s');
    return ComicExportResult.failed;
  } finally {
    if (work != null) {
      try {
        await work.delete(recursive: true);
      } catch (e, s) {
        LogManager.addLog(LogLevel.warning, 'IO',
            'Failed to clean exported archive: ${safeNetworkError(e)}\n$s');
      }
    }
  }
}

Future<bool> _saveComicArchive(String path) async {
  if (App.isMobile) {
    return await FlutterFileDialog.saveFile(
            params: SaveFileDialogParams(sourceFilePath: path)) !=
        null;
  }
  final result = await getSaveLocation(suggestedName: File(path).name);
  if (result == null) return false;
  await XFile(path, mimeType: 'application/zip').saveTo(result.path);
  return true;
}

Future<bool> exportPdf(String pdfPath) async {
  try {
    final source = File(pdfPath);
    if (!await source.exists()) {
      return false;
    }
    var saved = false;
    if (App.isMobile) {
      var params = SaveFileDialogParams(sourceFilePath: pdfPath);
      saved = await FlutterFileDialog.saveFile(params: params) != null;
    } else {
      final FileSaveLocation? result = await getSaveLocation(
        suggestedName: File(pdfPath).name,
        acceptedTypeGroups: [
          const XTypeGroup(label: 'pdf', extensions: ['pdf'])
        ],
      );

      if (result != null) {
        const String mimeType = 'application/pdf';
        final XFile textFile = XFile(pdfPath, mimeType: mimeType);
        await textFile.saveTo(result.path);
        saved = true;
      }
    }
    if (saved && await source.exists()) {
      await source.delete();
    }
    return saved;
  } catch (e) {
    return false;
  }
}

class ExportComicData {
  String id;
  String path;
  String name;
  String directory;
  List<String>? epNames;

  ExportComicData(this.id, this.path, this.name, this.epNames, this.directory);
}

void _writeComicArchive(
    ({List<ExportComicData> comics, String output}) request) {
  final zipFile = ZipFile.open(request.output);
  try {
    var files = 0;
    for (final data in request.comics) {
      final directory = Directory('${data.path}/${data.directory}');
      void walk(Directory path, String prefix) {
        for (final entry in path.listSync(followLinks: false)) {
          if (entry is Directory) {
            final index = int.parse(entry.name) - 1;
            final chapter = sanitizeFileName(
                data.epNames?.elementAtOrNull(index) ?? "Chapter ${index + 1}");
            walk(entry, '$prefix/$chapter');
          } else if (entry is File) {
            withZipReadablePath(
              entry.path,
              (sourcePath) =>
                  zipFile.addFile('$prefix/${entry.name}', sourcePath),
              windowsCompatibility: Platform.isWindows,
              writeBytes: (bytes) =>
                  zipFile.addFileFromBytes('$prefix/${entry.name}', bytes),
            );
            files++;
          } else {
            throw FileSystemException('Unsupported archive entry', entry.path);
          }
        }
      }

      walk(directory, sanitizeFileName(data.name));
    }
    if (files == 0) throw StateError('No files to export');
  } finally {
    zipFile.close();
  }
}

@visibleForTesting
void withZipReadablePath(
  String sourcePath,
  void Function(String path) write, {
  bool windowsCompatibility = false,
  Directory? temporaryRoot,
  void Function(Uint8List bytes)? writeBytes,
}) {
  final hasNonAsciiSource =
      sourcePath.codeUnits.any((codeUnit) => codeUnit > 0x7f);
  if (!windowsCompatibility || !hasNonAsciiSource) {
    write(sourcePath);
    return;
  }

  final root = (temporaryRoot ?? Directory.systemTemp).absolute.path;
  final hasNonAsciiRoot = root.codeUnits.any((codeUnit) => codeUnit > 0x7f);
  if (hasNonAsciiRoot) {
    final writeFromBytes = writeBytes;
    if (writeFromBytes == null) {
      throw FileSystemException(
          'No ASCII ZIP source path is available', sourcePath);
    }
    writeFromBytes(File(sourcePath).readAsBytesSync());
    return;
  }

  final temporaryDirectory =
      (temporaryRoot ?? Directory.systemTemp).createTempSync('pica_comic_zip_');
  try {
    final temporaryPath =
        '${temporaryDirectory.path}${Platform.pathSeparator}source';
    File(sourcePath).copySync(temporaryPath);
    write(temporaryPath);
  } finally {
    temporaryDirectory.deleteSync(recursive: true);
  }
}

Future<void> eraseCache() async {
  return CacheManager().clear();
}

Future<void> copyDirectory(Directory source, Directory destination) async {
  try {
    await destination.create(recursive: true);
    await for (final content in source.list()) {
      String newPath = destination.path +
          Platform.pathSeparator +
          content.path.split(Platform.pathSeparator).last;

      if (content is File) {
        await content.copy(newPath);
      } else if (content is Directory) {
        Directory newDirectory = Directory(newPath);
        await copyDirectory(content.absolute, newDirectory.absolute);
      }
    }
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "${safeNetworkError(e)}\n$s");
    rethrow;
  }
}

/// move all files and directories from source to destination
Future<void> moveDirectory(Directory source, Directory destination) async {
  try {
    source = source.absolute;
    destination = destination.absolute;
    List<FileSystemEntity> contents = source.listSync();
    for (FileSystemEntity content in contents) {
      if (content is File) {
        await content
            .rename(destination.path + Platform.pathSeparator + content.name);
      } else if (content is Directory) {
        Directory newDirectory =
            Directory(destination.path + Platform.pathSeparator + content.name);
        await newDirectory.create(recursive: true);
        await moveDirectory(content, newDirectory);
      }
    }
    await source.deleteIgnoreError(recursive: true);
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO", "${safeNetworkError(e)}\n$s");
    rethrow;
  }
}

///检查下载目录是否可用，暂时不可用时保留用户配置。
Future<void> checkDownloadPath() async {
  var path = appdata.settings[22];
  if (path != "") {
    var directory = Directory(path);
    if (!await directory.exists()) {
      Log.warning('Download',
          'Configured download directory is unavailable; keeping its setting');
    }
  }
}

Future<String> exportDataToFile(bool includeDownload, String outPath,
        {Map<String, Object?>? revision,
        bool includeSensitive = false,
        Set<BackupCategory>? categories}) =>
    DataMaintenance.run(() async {
      await appdata.waitForSettingsWrites();
      final stage = await Directory(App.cachePath).createTemp('data-export-');
      final output =
          File('$outPath.partial-${DateTime.now().microsecondsSinceEpoch}');
      try {
        bool includes(BackupCategory c) => categories?.contains(c) ?? true;
        final payload = includes(BackupCategory.settings)
            ? appdata.toJson(includeSensitive: includeSensitive)
            : <String, dynamic>{};
        if (categories != null)
          payload['backupCategories'] = categories.map((c) => c.name).toList();
        await File('${stage.path}/appdata')
            .writeAsString(jsonEncode(payload), flush: true);
        if (includes(BackupCategory.favorites))
          await LocalFavoritesManager()
              .snapshotTo('${stage.path}/local_favorite.db');
        if (categories?.contains(BackupCategory.translations) == true) {
          PageTranslation.instance
              .snapshotTo('${stage.path}/page_translation.db');
        }
        if (categories?.contains(BackupCategory.translationCredentials) ==
            true) {
          final config = await TranslationProfiles.load();
          if (config == null || !config.valid) throw StateError('没有可备份的翻译服务配置');
          await File('${stage.path}/translation-provider.json').writeAsString(
              jsonEncode(
                  TranslationCredentialsBackup.fromProfiles(config).toJson()),
              flush: true);
        }
        if (categories?.contains(BackupCategory.translationScripts) == true) {
          final config = await TranslationProfiles.load();
          if (config == null) throw const TranslationError('没有可备份的翻译脚本');
          await File('${stage.path}/translation-scripts.json').writeAsString(
              jsonEncode(
                  TranslationScriptSourcesBackup.fromProfiles(config).toJson()),
              flush: true);
        }
        if (categories?.contains(BackupCategory.commentSnapshots) == true) {
          await CommentSnapshotStore.instance
              .snapshotTo('${stage.path}/$commentSnapshotDatabaseName');
        }
        final reading = includes(BackupCategory.reading);
        if (categories?.contains(BackupCategory.localLibrary) == true) {
          final data = LocalLibrary.instance.index.exportLibrary();
          LocalLibraryBackup.decode(data);
          await File('${stage.path}/$localLibraryBackupName')
              .writeAsString(jsonEncode(data), flush: true);
        }
        if (reading && File('${App.dataPath}/local_library.db').existsSync()) {
          final data = LocalLibrary.instance.index.exportReading();
          LocalReadingBackup.decode(data);
          await File('${stage.path}/$localReadingBackupName')
              .writeAsString(jsonEncode(data), flush: true);
        }
        final browsing = includes(BackupCategory.browsing);
        final images = includes(BackupCategory.images);
        if (reading || browsing || images) {
          final path = '${stage.path}/history.db';
          if (reading && browsing && images) {
            await HistoryManager().snapshotTo(path);
          } else {
            await HistoryManager().snapshotCategoriesTo(path,
                reading: reading, browsing: browsing, images: images);
          }
          if (categories != null && images) {
            await copyFavoriteImages(path, Directory('${App.dataPath}/images'),
                Directory('${stage.path}/favorite_images'));
          }
        }
        // Cookies and source configuration can contain reusable credentials.
        // They are included only for the authenticated sync archive; ordinary
        // user exports remain portable without exposing login state.
        if ((includeSensitive || categories != null) &&
            includes(BackupCategory.cookies)) {
          snapshotDatabase(
              '${App.dataPath}/cookies.db', '${stage.path}/cookies.db');
          // Keep Cloudflare clearance out of backups; CF sessions live in
          // per-device SharedPreferences and are never exported/restored.
          try {
            final stagedDb = sqlite3.open('${stage.path}/cookies.db');
            stagedDb.execute(
                "DELETE FROM cookies WHERE name IN ('cf_clearance', '__cf_bm', '_cfuvid')");
            stagedDb.dispose();
          } catch (_) {}
        }
        if ((includeSensitive || categories != null) &&
            includes(BackupCategory.sources)) {
          final sources = Directory('${App.dataPath}/comic_source');
          if (sources.existsSync())
            await copyBackupEntity(sources.path, '${stage.path}/comic_source');
        }
        if (includeDownload &&
            includes(BackupCategory.downloads) &&
            DownloadManager().path != null) {
          final downloads = Directory(DownloadManager().path!);
          if (downloads.existsSync())
            await copyBackupEntity(downloads.path, '${stage.path}/download');
        }
        if (categories != null &&
            (categories.isEmpty ||
                inspectBackupCategories(stage, payload).length !=
                    categories.length)) {
          throw StateError('Selected backup data is unavailable');
        }
        await writeBackupManifest(stage,
            revision: revision, selective: categories != null);
        await compute<List<String>, void>((paths) async {
          await writeDataBackupArchive(Directory(paths[0]), paths[1]);
        }, [stage.path, output.path]);
        if (Platform.isWindows && File(outPath).existsSync())
          File(outPath).deleteSync();
        output.renameSync(outPath);
        return outPath;
      } finally {
        if (stage.existsSync()) stage.deleteSync(recursive: true);
        if (output.existsSync()) output.deleteSync();
      }
    }, suppressSync: true);

Future<bool> runExportData(bool includeDownload,
    {Set<BackupCategory>? categories}) async {
  Directory? work;
  try {
    work = await Directory(App.cachePath).createTemp('data-share-');
    var outPath = '${work.path}/userdata.picadata';
    if (App.isDesktop) {
      final result = await getSaveLocation(suggestedName: 'userData.picadata');
      if (result == null) return true;
      outPath = result.path;
    }
    await exportDataToFile(includeDownload, outPath, categories: categories);
    if (App.isMobile) {
      await FlutterFileDialog.saveFile(
          params: SaveFileDialogParams(sourceFilePath: outPath));
    }
    return true;
  } catch (e, s) {
    Log.error('IO', '${safeNetworkError(e)}\n$s');
    return false;
  } finally {
    if (work != null && await work.exists()) {
      try {
        await work.delete(recursive: true);
      } catch (e, s) {
        Log.warning('IO',
            'Failed to remove export staging directory.\n${safeNetworkError(e)}\n$s');
      }
    }
  }
}

enum DataImportResult { imported, skipped, cancelled, failed }

typedef DataImportFilePicker = Future<String?> Function();

Future<String?> _pickDataImportFile() async {
  if (App.isMobile) {
    return FlutterFileDialog.pickFile(params: const OpenFileDialogParams());
  }
  return (await openFile(acceptedTypeGroups: [
    const XTypeGroup(label: 'data'),
  ]))
      ?.path;
}

/// Compatibility wrapper for the original boolean import API.
///
/// A skipped archive is a successful no-op for the revision-based sync API,
/// but the legacy boolean contract historically returned `false` when an
/// older archive was not applied. Keep that distinction explicit at this
/// boundary; callers that need to report the reason should use
/// [importDataResult] directly.
Future<bool> importData([String? filePath]) async {
  final result =
      await importDataResult(filePath, checkVersion: filePath != null);
  return result == DataImportResult.imported;
}

Future<DataImportResult> importDataResult(String? filePath,
    {bool checkVersion = false,
    bool preserveSettings = false,
    Future<Set<BackupCategory>?> Function(Set<BackupCategory>)?
        chooseCategories,
    @visibleForTesting DataImportFilePicker? pickFile}) async {
  if (filePath == null) {
    try {
      filePath = await (pickFile ?? _pickDataImportFile)();
    } catch (e, s) {
      Log.error('importData',
          'Failed to select data archive.\n${safeNetworkError(e)}\n$s');
      return DataImportResult.failed;
    }
    if (filePath == null) return DataImportResult.cancelled;
  }
  final selected = filePath;
  return DataMaintenance.run(() async {
    final resumeReaderSettings = ReaderSettings.instance.deferNotifications();
    final resumeReadingHistory = HistoryManager.deferReadingNotifications();
    final resumeFollowChecks = FollowUpdateChecker.instance.pauseForRestore();
    final resumeFollowUpdates =
        LocalFavoritesManager().deferFollowUpdateNotifications();
    Directory? work;
    late Directory extracted;
    DataRestoreTransaction? transaction;
    var stopped = false;
    var committed = false;
    var importSettings = true;
    var importFavorites = true;
    var importHistory = true;
    var reloadCookies = true;
    var reloadSources = true;
    var reloadDownloads = true;
    var importTranslations = false;
    var importCommentSnapshots = false;
    var libraryRestoring = false;
    var importLocalLibrary = false;
    var localRestoring = false;
    VoidCallback? resumeLocalNotifications;
    VoidCallback? resumeCommentSnapshotNotifications;
    final trustedRestoreRoots = <String>[
      if (DownloadManager().path != null) DownloadManager().path!,
    ];

    Future<void> reopenDataFiles() async {
      if (importLocalLibrary) LocalLibrary.instance.index.reopenForRestore();
      if (importTranslations) PageTranslation.instance.reopenForRestore();
      if (importCommentSnapshots) {
        CommentSnapshotStore.instance.reopenForRestore();
      }
      final futures = [
        if (importFavorites) LocalFavoritesManager().init(importLegacy: false),
        if (importHistory) HistoryManager().init(importLegacy: false),
      ];
      if (reloadCookies) SingleInstanceCookieJar.instance?.init();
      await Future.wait(futures);
    }

    Future<void> reopen() async {
      await reopenDataFiles();
      if (reloadSources) await ComicSource.reload();
      if (reloadDownloads) await DownloadManager().init();
      stopped = false;
    }

    void closeDatabases() {
      if (importLocalLibrary) LocalLibrary.instance.index.closeForRestore();
      if (importTranslations) PageTranslation.instance.closeForRestore();
      if (importCommentSnapshots) {
        CommentSnapshotStore.instance.closeForRestore();
      }
      if (importFavorites) LocalFavoritesManager().close();
      if (importHistory) HistoryManager().close();
      if (reloadCookies) SingleInstanceCookieJar.instance?.dispose();
    }

    try {
      // Keep setup failures inside the import result contract. A cache that
      // disappears between startup and a user import must report `failed`,
      // rather than escaping before the transaction's error boundary exists.
      work = await Directory(App.cachePath).createTemp('data-import-');
      extracted = Directory('${work.path}/input');
      await recoverPendingDataRestore(App.dataPath,
          trustedAllowedRoots: trustedRestoreRoots);
      await compute<List<String>, void>((paths) async {
        await extractDataBackup(paths[0], Directory(paths[1]));
      }, [selected, extracted.path]);
      final payload = Map<String, dynamic>.from(
          jsonDecode(await File('${extracted.path}/appdata').readAsString())
              as Map);
      final settings = payload['settings'] as List? ?? const [];
      final version =
          int.tryParse(settings.elementAtOrNull(46)?.toString() ?? '0');
      if (version == null)
        throw const FormatException('Invalid backup revision');
      if (checkVersion &&
          version <= (int.tryParse(appdata.settings[46]) ?? 0)) {
        return DataImportResult.skipped;
      }
      Set<BackupCategory>? categories;
      if (chooseCategories != null || payload.containsKey('backupCategories')) {
        final available = inspectBackupCategories(extracted, payload);
        categories = chooseCategories == null
            ? available
            : (await chooseCategories(Set.unmodifiable(available)))
                ?.intersection(available);
        if (categories == null || categories.isEmpty)
          return DataImportResult.cancelled;
      }
      bool includes(BackupCategory part) => categories?.contains(part) ?? true;
      importSettings = includes(BackupCategory.settings);
      importFavorites = includes(BackupCategory.favorites);
      importHistory = includes(BackupCategory.reading) ||
          includes(BackupCategory.browsing) ||
          includes(BackupCategory.images);
      reloadCookies = includes(BackupCategory.cookies);
      reloadSources =
          importSettings || includes(BackupCategory.sources) || reloadCookies;
      reloadDownloads = reloadSources || includes(BackupCategory.downloads);
      importTranslations = includes(BackupCategory.translations) &&
          File('${extracted.path}/page_translation.db').existsSync();
      importCommentSnapshots = includes(BackupCategory.commentSnapshots) &&
          File('${extracted.path}/$commentSnapshotDatabaseName').existsSync();
      if (importCommentSnapshots) {
        resumeCommentSnapshotNotifications =
            CommentSnapshotStore.instance.deferNotifications();
      }
      final importTranslationCredentials =
          includes(BackupCategory.translationCredentials) &&
              File('${extracted.path}/translation-provider.json').existsSync();
      final credentials = importTranslationCredentials
          ? TranslationCredentialsBackup.decode(
              await File('${extracted.path}/translation-provider.json')
                  .readAsString())
          : null;
      final importTranslationScripts =
          includes(BackupCategory.translationScripts) &&
              File('${extracted.path}/translation-scripts.json').existsSync();
      final scripts = importTranslationScripts
          ? TranslationScriptSourcesBackup.decode(
              await File('${extracted.path}/translation-scripts.json')
                  .readAsString())
          : null;
      final localProfiles =
          importTranslationScripts || credentials?.hasScripts == true
              ? await TranslationProfiles.load()
              : null;
      final translationConfig =
          credentials?.resolve(local: localProfiles, sources: scripts) ??
              scripts?.mergeInto(localProfiles);
      final importTranslationConfig = translationConfig != null;
      final localLibraryFile =
          File('${extracted.path}/$localLibraryBackupName');
      final localReadingFile =
          File('${extracted.path}/$localReadingBackupName');
      final localLibraryBackup =
          includes(BackupCategory.localLibrary) && localLibraryFile.existsSync()
              ? LocalLibraryBackup.decode(
                  jsonDecode(await localLibraryFile.readAsString()))
              : null;
      final localReadingBackup =
          includes(BackupCategory.reading) && localReadingFile.existsSync()
              ? LocalReadingBackup.decode(
                  jsonDecode(await localReadingFile.readAsString()))
              : null;
      importLocalLibrary =
          localLibraryBackup != null || localReadingBackup != null;
      if (importTranslations || importTranslationConfig || importLocalLibrary) {
        if (ReaderTranslationTasks.available &&
            File(ReaderTranslationTasks.path).existsSync()) {
          await ReaderTranslationTasks.queue.pauseForRestore();
        }
      }
      final mergedTranslationPath = '${work.path}/page_translation.db';
      final mergedLocalPath = '${work.path}/local_library.db';
      final mergedCommentSnapshotsPath =
          '${work.path}/$commentSnapshotDatabaseName';
      if (importLocalLibrary) {
        final local = LocalLibrary.instance;
        resumeLocalNotifications = local.index.deferNotifications();
        localRestoring = true;
        await local.beginRestore();
        local.index.snapshotTo(mergedLocalPath);
        final staged = LocalLibraryIndex(mergedLocalPath);
        try {
          staged.mergeBackup(
              library: localLibraryBackup,
              reading: localReadingBackup,
              pendingDirectory: '${App.dataPath}/local-library-pending');
        } finally {
          staged.close();
        }
      }
      if (importTranslations) {
        libraryRestoring = true;
        await PageTranslation.instance.beginRestore();
        PageTranslation.instance.snapshotTo(mergedTranslationPath);
        mergeTranslationBackup(
            mergedTranslationPath, '${extracted.path}/page_translation.db');
      }
      if (importCommentSnapshots) {
        await CommentSnapshotStore.instance
            .snapshotTo(mergedCommentSnapshotsPath);
        final stagedSnapshots =
            CommentSnapshotStore(mergedCommentSnapshotsPath);
        try {
          await stagedSnapshots
              .mergeFrom('${extracted.path}/$commentSnapshotDatabaseName');
        } finally {
          stagedSnapshots.closeForRestore();
        }
      }
      final candidate = Appdata()
        ..settings = List.of(appdata.settings)
        ..firstUse = List.of(appdata.firstUse)
        ..blockingKeyword = List.of(appdata.blockingKeyword)
        ..favoriteTags = Set.of(appdata.favoriteTags);
      if (importSettings) {
        await candidate.readDataFromJson(payload,
            importHistory: false, persist: false);
      }
      if (preserveSettings) {
        candidate.settings = List.of(appdata.settings);
        candidate.firstUse = List.of(appdata.firstUse);
      }
      candidate.settings[45] = appdata.settings[45];
      final mergedFavoritePath = '${work.path}/local_favorite.db';
      final mergedHistoryPath = '${work.path}/history.db';
      if (importFavorites)
        await LocalFavoritesManager().snapshotTo(mergedFavoritePath);
      if (importHistory) await HistoryManager().snapshotTo(mergedHistoryPath);
      final favorites = LocalFavoritesManager.create();
      final histories = HistoryManager.create();
      try {
        if (importFavorites)
          await favorites.init(
              databasePath: mergedFavoritePath, importLegacy: false);
        if (importHistory)
          await histories.init(
              databasePath: mergedHistoryPath, importLegacy: false);
        if (importFavorites &&
            File('${extracted.path}/local_favorite.db').existsSync()) {
          await favorites.mergeFrom('${extracted.path}/local_favorite.db');
        }
        if (importFavorites &&
            File('${extracted.path}/localFavorite').existsSync()) {
          await favorites.mergeLegacyJson('${extracted.path}/localFavorite');
        }
        if (importHistory &&
            File('${extracted.path}/history.db').existsSync()) {
          await histories.mergeFrom('${extracted.path}/history.db',
              reading: includes(BackupCategory.reading),
              visits: includes(BackupCategory.browsing),
              imageFavorites: includes(BackupCategory.images));
        }
        if (includes(BackupCategory.reading) && payload['history'] != null) {
          await histories.readDataFromJson(payload['history'] as List,
              visits: includes(BackupCategory.browsing));
        }
      } finally {
        favorites.close();
        histories.close();
      }
      if (importFavorites)
        checkBackupDatabase(mergedFavoritePath, 'folder_order');
      if (importHistory) checkBackupDatabase(mergedHistoryPath, 'history');
      await File('${work.path}/settings')
          .writeAsString(jsonEncode(candidate.settings), flush: true);
      await File('${work.path}/settings.bak')
          .writeAsString(jsonEncode(appdata.settings), flush: true);
      final replacements = <String, String>{
        if (importLocalLibrary)
          '${App.dataPath}/local_library.db': mergedLocalPath,
        if (importTranslations)
          '${App.dataPath}/page_translation.db': mergedTranslationPath,
        if (importCommentSnapshots)
          '${App.dataPath}/$commentSnapshotDatabaseName':
              mergedCommentSnapshotsPath,
        if (importFavorites) ...{
          '${App.dataPath}/local_favorite.db': mergedFavoritePath,
          '${App.dataPath}/local_favorite.db.deletions':
              '$mergedFavoritePath.deletions',
          '${App.dataPath}/local_favorite.db.marks':
              '$mergedFavoritePath.marks',
        },
        if (importHistory) '${App.dataPath}/history.db': mergedHistoryPath,
        if (importSettings) ...{
          '${App.dataPath}/settings': '${work.path}/settings',
          '${App.dataPath}/settings.bak': '${work.path}/settings.bak',
        },
      };
      for (final name in ['comic_source', 'cookies.db']) {
        if (!includes(name == 'cookies.db'
            ? BackupCategory.cookies
            : BackupCategory.sources)) continue;
        final path = '${extracted.path}/$name';
        if (FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound) {
          replacements['${App.dataPath}/$name'] = path;
        }
      }
      final hasCategories = payload.containsKey('backupCategories');
      final imageDirectory = Directory('${extracted.path}/favorite_images');
      if (hasCategories &&
          includes(BackupCategory.images) &&
          imageDirectory.existsSync()) {
        final stagedImages = Directory('${work.path}/favorite-images');
        final currentImages = Directory('${App.dataPath}/images');
        if (currentImages.existsSync()) {
          await copyBackupEntity(currentImages.path, stagedImages.path);
        }
        await copyFavoriteImages(
            '${extracted.path}/history.db', imageDirectory, stagedImages);
        if (stagedImages.existsSync())
          replacements[currentImages.path] = stagedImages.path;
      }
      final dirs = extracted.listSync().whereType<Directory>().where((e) {
        final name = e.uri.pathSegments.where((p) => p.isNotEmpty).last;
        return name != 'comic_source' &&
            !(hasCategories && name == 'favorite_images');
      }).toList();
      if (includes(BackupCategory.downloads) && dirs.length > 1)
        throw const FormatException('Ambiguous download directory');
      if (includes(BackupCategory.downloads) &&
          dirs.isNotEmpty &&
          DownloadManager().path != null) {
        final mergedDownloads = '${work.path}/downloads';
        if (Directory(DownloadManager().path!).existsSync()) {
          await copyBackupEntity(DownloadManager().path!, mergedDownloads);
        } else {
          Directory(mergedDownloads).createSync();
        }
        await copyBackupEntity(dirs.single.path, mergedDownloads);
        replacements[DownloadManager().path!] = mergedDownloads;
      }
      await appdata.waitForSettingsWrites();
      if (reloadDownloads) await DownloadManager().dispose();
      stopped = true;
      transaction = await DataRestoreTransaction.prepare(
          App.dataPath, replacements,
          allowedRoots: trustedRestoreRoots,
          restoreTranslationConfig: importTranslationConfig);
      closeDatabases();
      transaction.apply();
      // Reopen synchronously before the first await after replacing files.
      await reopenDataFiles();
      if (importTranslations)
        await CacheManager().deleteKeyword('translation-v1-');
      if (translationConfig != null) await translationConfig.save();
      if (importSettings) {
        appdata.settings = candidate.settings;
        appdata.firstUse = candidate.firstUse;
        appdata.blockingKeyword = candidate.blockingKeyword;
        appdata.favoriteTags = candidate.favoriteTags;
        await appdata.writeData(false);
      }
      if (reloadSources) await ComicSource.reload();
      if (reloadDownloads) await DownloadManager().init();
      stopped = false;
      transaction.commit();
      committed = true;
      try {
        await transaction.recover();
      } catch (e, s) {
        Log.warning('IO',
            'Restore committed; cleanup deferred.\n${safeNetworkError(e)}\n$s');
      }
      LocalFavoritesManager().updateUI();
      return DataImportResult.imported;
    } catch (e, s) {
      Log.error('importData', '${safeNetworkError(e)}\n$s');
      if (!committed && transaction != null) {
        try {
          if (reloadDownloads) await DownloadManager().dispose();
          stopped = true;
          closeDatabases();
          await transaction.recover();
          if (importSettings) await appdata.readData(throwOnError: true);
          await reopen();
        } catch (recoveryError, recoveryStack) {
          Log.error(
              'importData',
              'Recovery retained for next startup.\n'
                  '${safeNetworkError(recoveryError)}\n$recoveryStack');
        }
      } else if (!committed &&
          File('${App.dataPath}/data-restore/journal.json').existsSync()) {
        try {
          if (reloadDownloads) await DownloadManager().dispose();
          stopped = true;
          closeDatabases();
          await recoverPendingDataRestore(App.dataPath,
              trustedAllowedRoots: trustedRestoreRoots);
          if (importSettings) await appdata.readData(throwOnError: true);
          await reopen();
        } catch (error, stack) {
          Log.error(
              'importData',
              'Recovery retained for next startup.\n'
                  '${safeNetworkError(error)}\n$stack');
        }
      } else if (stopped) {
        try {
          await reopen();
        } catch (error, stack) {
          Log.error('importData', '${safeNetworkError(error)}\n$stack');
        }
      }
      return DataImportResult.failed;
    } finally {
      if (localRestoring) LocalLibrary.instance.finishRestore();
      resumeLocalNotifications?.call();
      resumeCommentSnapshotNotifications?.call();
      resumeReaderSettings();
      resumeReadingHistory();
      resumeFollowUpdates();
      resumeFollowChecks();
      if (libraryRestoring) PageTranslation.instance.finishRestore();
      if (work != null && work.existsSync()) {
        try {
          work.deleteSync(recursive: true);
        } catch (cleanupError, cleanupStack) {
          // Cleanup cannot undo a committed restore or turn it into a
          // failed import. Leave the staging directory for maintenance and
          // report it instead of masking the result contract.
          Log.warning(
              'importData',
              'Failed to remove import staging directory.\n'
                  '${safeNetworkError(cleanupError)}\n$cleanupStack');
        }
      }
    }
  }, suppressSync: true, operationName: 'data-import');
}

Future<String> writeLogToFallbackLocation(String log) async {
  log = redactLogText(log);
  final stamp = DateTime.now()
      .toIso8601String()
      .replaceAll(':', '-')
      .replaceAll('.', '-')
      .substring(0, 19);
  final fileName = 'pica-logs-$stamp.txt';
  final candidates = <Directory>[];
  if (Platform.isAndroid) {
    candidates.add(Directory('/storage/emulated/0/Download'));
  }
  try {
    final external = await getExternalStorageDirectory();
    if (external != null) candidates.add(external);
  } catch (_) {}
  candidates.add(await getApplicationSupportDirectory());
  for (final dir in candidates) {
    try {
      await dir.create(recursive: true);
      final file = File('${dir.path}${pathSep}$fileName');
      await file.writeAsString(log, flush: true);
      return file.path;
    } catch (_) {
      continue;
    }
  }
  throw StateError('No writable directory for log export');
}

Future<String?> saveLog(String log) async {
  // Keep this boundary defensive: callers outside LogsPage may still pass a
  // raw LogManager string, so exported files must always receive a second
  // redaction pass.
  log = redactLogText(log);
  var path = (await getTemporaryDirectory()).path;
  var file = File("$path${pathSep}logs.txt");
  await file.writeAsString(log, flush: true);
  if (App.isMobile) {
    try {
      var params = SaveFileDialogParams(sourceFilePath: file.path);
      final saved = await FlutterFileDialog.saveFile(params: params);
      if (saved != null && saved.isNotEmpty) return saved;
    } catch (_) {
      // Plugin unavailable or failed: fall back to direct file write below.
    }
    return writeLogToFallbackLocation(log);
  } else {
    final String? directoryPath = await getDirectoryPath();
    if (directoryPath != null) {
      final target = "$directoryPath${pathSep}logs.txt";
      await file.copy(target);
      return target;
    }
    return null;
  }
}

Future<void> exportStringDataAsFile(String data, String fileName) async {
  if (App.isMobile) {
    var cachePath = (await getApplicationCacheDirectory()).path;
    var file = File("$cachePath$pathSep$fileName");
    await file.parent.create(recursive: true);
    await file.writeAsString(data, flush: true);
    var params = SaveFileDialogParams(sourceFilePath: file.path);
    await FlutterFileDialog.saveFile(params: params);
  } else {
    final FileSaveLocation? result =
        await getSaveLocation(suggestedName: fileName);
    if (result == null) {
      return;
    }

    final Uint8List fileData =
        Uint8List.fromList(const Utf8Encoder().convert(data));
    const String mimeType = 'text/plain';
    final XFile textFile =
        XFile.fromData(fileData, mimeType: mimeType, name: fileName);
    await textFile.saveTo(result.path);
  }
}

Future<String?> getDataFromUserSelectedFile(List<String> extensions) async {
  String? filePath;
  if (App.isMobile) {
    var params = const OpenFileDialogParams();
    filePath = await FlutterFileDialog.pickFile(params: params);
  } else {
    XTypeGroup typeGroup = XTypeGroup(
      label: 'data',
      extensions: extensions,
    );
    final XFile? file =
        await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
    filePath = file?.path;
  }
  if (filePath == null) {
    return null;
  }
  return File(filePath).readAsString();
}

extension FileExtension on File {
  String get name => uri.pathSegments.last;
}

String bytesLengthToReadableSize(int size) {
  if (size < 1024) {
    return "$size B";
  } else if (size < 1024 * 1024) {
    return "${(size / 1024).toStringAsFixed(2)} KB";
  } else if (size < 1024 * 1024 * 1024) {
    return "${(size / 1024 / 1024).toStringAsFixed(2)} MB";
  } else {
    return "${(size / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
  }
}

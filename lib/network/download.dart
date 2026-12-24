import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_queue_codec.dart';
import 'package:pica_comic/network/eh_network/eh_download_model.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_download_model.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_models.dart';
import 'package:pica_comic/network/htmanga_network/ht_download_model.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/video_extra_download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/io_extensions.dart';
import 'package:pica_comic/tools/directory_maintenance.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

import 'nhentai_network/models.dart';
import 'picacg_network/models.dart';

typedef DownloadingCallback = void Function();

@visibleForTesting
Future<void> ensureNoMediaMarker(String path) async {
  Future<FileSystemEntityType> type() =>
      FileSystemEntity.type(path, followLinks: false);

  if (await type() != FileSystemEntityType.notFound) return;
  try {
    await File(path).create(exclusive: true);
  } on PathExistsException {
    if (await type() == FileSystemEntityType.notFound) rethrow;
  }
}

class DownloadManager with _DownloadDb implements Listenable {
  static DownloadManager? cache;

  factory DownloadManager() => cache ?? (cache = DownloadManager._create());

  DownloadManager._create();

  ///下载目录
  String? path;

  ///下载队列
  var downloading = Queue<DownloadingItem>();

  final Set<DownloadingItem> _stopping = HashSet<DownloadingItem>.identity();

  // Cancellation is observable by callers. Keep the operation future by
  // task identity so repeated requests wait for the same stop and snapshot
  // commit instead of returning while the first request is still in flight.
  final Map<DownloadingItem, Future<void>> _cancellationOperations =
      HashMap<DownloadingItem, Future<void>>.identity();

  // Path switches and disposal must own the queue lifecycle while awaiting
  // I/O. New cancellation requests wait for that transition to finish.
  Future<void>? _lifecycleOperation;

  // Queue additions and control requests that arrive while a path switch is
  // in flight must not write to or start work from the old directory.
  final Queue<DownloadingItem> _pendingLifecycleEnqueues =
      Queue<DownloadingItem>();
  bool _preserveLifecycleEnqueues = false;
  bool _startRequestedAfterLifecycle = false;
  bool _pauseRequestedAfterLifecycle = false;

  bool _startRequestedDuringStop = false;

  bool _pauseRequestedDuringStop = false;

  int _downloadControlGeneration = 0;

  ///是否正在下载
  bool isDownloading = false;

  ///是否出现了错误
  bool _error = false;
  final Set<String> _pausedItemIds = {};

  ///是否出现了错误
  bool get error => _error;

  bool isItemPaused(DownloadingItem item) =>
      _pausedItemIds.contains(item.id) || !isDownloading;

  bool get continueOnItemError =>
      appdata.settings.length <= 111 || appdata.settings[111] != '0';

  Future<void> toggleItemPause(DownloadingItem item,
      {bool runQueue = true}) async {
    if (!downloading.any((q) => identical(q, item))) return;
    if (_pausedItemIds.contains(item.id)) {
      _pausedItemIds.remove(item.id);
      notifyListeners();
      if (runQueue) unawaited(_resumeItemAsync(item));
      return;
    }
    _pausedItemIds.add(item.id);
    notifyListeners();
    unawaited(_saveInfo(notify: false));
    if (runQueue && identical(downloading.firstOrNull, item) && isDownloading) {
      unawaited(_pauseHeadAndPromoteNextAsync());
    }
  }

  Future<void> _resumeItemAsync(DownloadingItem item) async {
    if (!downloading.contains(item)) return;
    // Resuming a specific item prioritizes it at the queue head so the user
    // sees its download actually start immediately.
    if (!identical(downloading.firstOrNull, item)) {
      if (isDownloading) {
        await pause();
      }
      _promoteNextRunnableItem(prefer: item);
      await _saveInfo(notify: false);
      start();
      return;
    }
    if (!isDownloading) start();
  }

  Future<void> _pauseHeadAndPromoteNextAsync() async {
    await pause();
    _promoteNextRunnableItem();
    if (_pausedItemIds.length < downloading.length) start();
    notifyListeners();
  }

  void _promoteNextRunnableItem({DownloadingItem? prefer}) {
    if (prefer != null && downloading.contains(prefer)) {
      if (!identical(downloading.firstOrNull, prefer)) {
        _removeDownloadingIdentity(prefer);
        downloading.addFirst(prefer);
      }
      return;
    }
    for (final item in downloading.toList()) {
      if (!_pausedItemIds.contains(item.id)) {
        if (!identical(downloading.firstOrNull, item)) {
          _removeDownloadingIdentity(item);
          downloading.addFirst(item);
        }
        return;
      }
    }
  }

  @visibleForTesting
  void setErrorForTesting(bool value) {
    _error = value;
    notifyListeners();
  }

  ///是否初始化
  bool _runInit = false;

  // Concurrent callers must observe the same startup transaction. Returning
  // immediately while the first caller is still restoring the queue allows a
  // page to start a download against a partially initialized database.
  Future<void>? _initFuture;

  int _queueGeneration = 0;

  static const int _downloadQueueVersion = 1;
  static const String _downloadQueueFileName = 'newDownload.json';

  // Queue snapshots are serialized so a completion callback cannot overwrite
  // a newer snapshot with a slower write.
  Future<void> _queueWriteTail = Future<void>.value();

  @override
  Database? _db;

  final List<VoidCallback> _listeners = [];

  @override
  void addListener(VoidCallback listener) {
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void notifyListeners() {
    unawaited(refreshDownloadNotification());
    // A stale page listener must not abort the queue snapshot that triggered
    // this notification. Iterate over a copy so a listener may unregister
    // itself while handling the update without corrupting the traversal.
    for (final listener in List<VoidCallback>.of(_listeners)) {
      try {
        listener();
      } catch (e, s) {
        LogManager.addLog(
          LogLevel.warning,
          'Download',
          'Download listener failed: ${safeNetworkError(e)}\n$s',
        );
      }
    }
  }

  // The queue, not a model's delayed callback, owns notification lifetime.
  Future<void> refreshDownloadNotification({DownloadingItem? owner}) {
    if (!notifications.enabled) return Future<void>.value();
    final item = downloading.firstOrNull;
    if (owner != null && (!isDownloading || !identical(owner, item))) {
      return Future<void>.value();
    }
    final generation = _downloadControlGeneration;
    DownloadForegroundProgress? progress;
    if (isDownloading && item != null) {
      final total = item.totalPages.clamp(0, 0x7fffffffffffffff);
      const max = 0x7fffffff;
      // EH archives report bytes. Scale large totals rather than displaying
      // a full progress bar as soon as the transfer reaches 2 GiB.
      final divisor =
          total > max ? total ~/ max + (total % max == 0 ? 0 : 1) : 1;
      progress = DownloadForegroundProgress(
        completed:
            item.downloadedPages.clamp(0, total > 0 ? total : max) ~/ divisor,
        total: total ~/ divisor,
        title: '下载中'.tl,
        content: '@length 项下载任务'.tlParams({'length': '${downloading.length}'}),
      );
    }
    return notifications.updateDownloadProgress(progress, onTimeout: () async {
      if (generation != _downloadControlGeneration || !isDownloading) return;
      await pause();
    }).catchError((Object error) {
      // Notification/plugin failures must never abort or pause the download.
      Log.warning('Download',
          'Download notification refresh failed: ${error.runtimeType}');
    });
  }

  ///获取下载目录
  Future<void> _getPath() async {
    if (appdata.settings[22] == "") {
      final appPath = await getApplicationSupportDirectory();
      path = "${appPath.path}/download";
    } else {
      path = appdata.settings[22];
    }
    if (App.isIOS) {
      if (path!.startsWith('/var/mobile/Containers/Data/Application/')) {
        if (!Directory(path!).existsSync()) {
          final appPath = await getApplicationSupportDirectory();
          path = "${appPath.path}/download";
        }
      }
    }
    var dir = Directory(path!);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    if (App.isAndroid) {
      await ensureNoMediaMarker('$path/.nomedia');
    }
  }

  ///更换下载目录
  Future<String> updatePath(String newPath, {bool transform = true}) {
    return _runLifecycle(() async {
      // Stop network writes before copying the directory. Persist the paused
      // progress so the destination can be resumed after a restart without
      // relying on an in-memory queue.
      await _waitForPendingCancellations();
      if (isDownloading) await _pauseInternal();
      await _waitForPendingCancellations();
      await _saveInfo();
      await _queueWriteTail;
      if (transform) {
        var source = Directory(path!);
        final appPath = await getApplicationSupportDirectory();
        var destination = Directory(
          newPath == "" ? "${appPath.path}${pathSep}download" : newPath,
        );
        try {
          if (source.absolute.path != destination.absolute.path) {
            await migrateDirectory(source, destination);
          }
        } catch (e) {
          return e.toString();
        }
      }

      _runInit = false;
      _customDownloadIdIndex = null;
      _db!.dispose();
      downloading.clear();
      await init();
      return "ok";
    }, preserveEnqueues: true);
  }

  ///读取数据, 获取未完成的下载和已下载的漫画ID
  Future<void> _getInfo() async {
    await _queueWriteTail;
    final file = File("$path$pathSep$_downloadQueueFileName");
    await _recoverQueueFiles(file);
    if (!await file.exists()) {
      // Without a durable snapshot there is no safe evidence that an
      // in-memory item belongs to this storage path or startup cycle.
      downloading.clear();
      await _saveInfo();
      return;
    }

    try {
      final decoded = jsonDecode(await file.readAsString());
      final envelope = DownloadQueueCodec.decodeEnvelope(decoded);
      final generation = DownloadQueueCodec.generationOf(envelope);
      if (generation > _queueGeneration) _queueGeneration = generation;
      final restored = _decodeQueueItems(envelope);
      // Replace stale in-memory state only after the whole snapshot decoded.
      // This makes retries and path changes all-or-nothing from the queue's
      // perspective.
      downloading
        ..clear()
        ..addAll(restored);
      _pausedItemIds
        ..clear()
        ..addAll(DownloadQueueCodec.restorePausedIds(
            envelope, restored.map((item) => item.id)));

      // A legacy snapshot has no marker. Rewrite it only after every task has
      // been decoded successfully, keeping migration all-or-nothing.
      if (!envelope.containsKey('version')) {
        try {
          await _preserveLegacyQueueFile(file);
          await _saveInfo();
        } catch (e, s) {
          // A migration backup or replacement failure must not turn a valid
          // legacy queue into an empty queue.
          LogManager.addLog(LogLevel.warning, "IO",
              "Failed to migrate download information\n${safeNetworkError(e)}\n$s");
        }
      }
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "IO",
          "Failed to read downloaded information\n${safeNetworkError(e)}\n$s");
      await _moveQueueFileAside(file, 'corrupt');
      downloading.clear();
      await _saveInfo();
    }
  }

  bool _isSafeQueueDirectory(String directory) {
    if (directory.isEmpty || directory == '.' || directory == '..') {
      return false;
    }
    if (directory.contains('/') || directory.contains(r'\')) return false;
    try {
      return sanitizeFileName(directory) == directory;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> _readQueueSnapshot(File file) async {
    try {
      // Recovery candidates must be regular files. Following a symlink here
      // could import JSON from outside the configured download directory and
      // later rename that link as the active queue snapshot.
      final type = await FileSystemEntity.type(
        file.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.file) return null;
      final snapshot = DownloadQueueCodec.decodeEnvelope(
          jsonDecode(await file.readAsString()));
      // A structurally valid envelope can still contain an unusable task. Do
      // this validation before recovery chooses a winner, otherwise a newer
      // bad snapshot could discard an older, fully recoverable backup.
      _decodeQueueItems(snapshot);
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  List<DownloadingItem> _decodeQueueItems(Map<String, dynamic> envelope) {
    final restored = <DownloadingItem>[];
    final restoredIds = <String>{};
    for (final rawItem in envelope['downloading'] as List<Object?>) {
      if (rawItem is! Map) {
        throw const FormatException('Invalid download task record');
      }
      final rawMap = Map<String, dynamic>.from(rawItem);
      final rawDirectory = rawMap['directory'];
      if (rawDirectory != null &&
          (rawDirectory is! String || !_isSafeQueueDirectory(rawDirectory))) {
        throw const FormatException('Invalid download task directory');
      }
      final item = downloadingItemFromMap(
        rawMap,
        _onFinish,
        _onError,
        _saveInfo,
      );
      if (!restoredIds.add(item.id)) {
        throw FormatException('Duplicate download task: ${item.id}');
      }
      restored.add(item);
    }
    return restored;
  }

  Future<void> _recoverQueueFiles(File target) async {
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    final targetSnapshot = await _readQueueSnapshot(target);
    final temporarySnapshot = await _readQueueSnapshot(temporary);
    final backupSnapshot = await _readQueueSnapshot(backup);

    final candidates = <String, Map<String, dynamic>?>{
      'target': targetSnapshot,
      'temporary': temporarySnapshot,
      'backup': backupSnapshot,
    };
    String? winner;
    for (final entry in candidates.entries) {
      final snapshot = entry.value;
      if (snapshot == null) continue;
      if (winner == null) {
        winner = entry.key;
        continue;
      }
      final current = candidates[winner]!;
      final generation = DownloadQueueCodec.generationOf(snapshot);
      final currentGeneration = DownloadQueueCodec.generationOf(current);
      // A committed target wins ties; otherwise prefer .tmp over .bak because
      // the temporary file is written immediately before replacement.
      final winsTie =
          (generation == currentGeneration && entry.key == 'target') ||
              (generation == currentGeneration &&
                  entry.key == 'temporary' &&
                  winner == 'backup');
      if (generation > currentGeneration || winsTie) winner = entry.key;
    }

    if (winner == null) {
      // Keep incomplete candidates as evidence for diagnostics and manual
      // recovery instead of silently deleting them.
      if (await _queueCandidateExists(target)) {
        await _moveQueueFileAside(target, 'corrupt');
      }
      if (await _queueCandidateExists(temporary)) {
        await _moveQueueFileAside(temporary, 'corrupt');
      }
      if (await _queueCandidateExists(backup)) {
        await _moveQueueFileAside(backup, 'corrupt');
      }
      return;
    }

    if (winner == 'target') {
      await _discardQueueCandidate(temporary, temporarySnapshot);
      await _discardQueueCandidate(backup, backupSnapshot);
      return;
    }

    final winnerFile = winner == 'temporary' ? temporary : backup;
    if (await target.exists()) {
      await _moveQueueFileAside(
        target,
        targetSnapshot == null ? 'corrupt' : 'stale',
      );
    }
    await winnerFile.rename(target.path);
    if (winner != 'temporary') {
      await _discardQueueCandidate(temporary, temporarySnapshot);
    }
    if (winner != 'backup') {
      await _discardQueueCandidate(backup, backupSnapshot);
    }
  }

  Future<void> _discardQueueCandidate(
      File file, Map<String, dynamic>? snapshot) async {
    if (!await _queueCandidateExists(file)) return;
    if (snapshot == null) {
      await _moveQueueFileAside(file, 'corrupt');
    } else {
      await file.delete();
    }
  }

  Future<bool> _queueCandidateExists(File file) async {
    return await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.notFound;
  }

  Future<void> _moveQueueFileAside(File file, String reason) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    final destinationPath =
        '${file.path}.$reason.${DateTime.now().microsecondsSinceEpoch}';
    try {
      // A malformed candidate can be a directory (for example when a failed
      // writer leaves a path behind). Preserve it with the same quarantine
      // rules so the next startup can proceed safely.
      if (type == FileSystemEntityType.directory) {
        await Directory(file.path).rename(destinationPath);
      } else {
        await file.rename(destinationPath);
      }
    } catch (_) {
      // Rename can fail on some platforms when another reader has the file
      // open. A copy still preserves the original before replacement.
      if (type == FileSystemEntityType.directory) rethrow;
      await file.copy(destinationPath);
    }
  }

  Future<void> _preserveLegacyQueueFile(File file) async {
    var destination = File('${file.path}.legacy-v1');
    if (await destination.exists()) {
      destination = File(
          '${file.path}.legacy-v1.${DateTime.now().microsecondsSinceEpoch}');
    }
    await file.copy(destination.path);
  }

  Future<void> _initDb() async {
    var oldData = <String, DownloadedItem>{};
    final databaseFile = File("$path/download.db");
    if (!await databaseFile.exists()) {
      await for (var entity in Directory(path!).list()) {
        if (entity is! Directory) continue;
        final infoFile = File("${entity.path}/info.json");
        if (!await infoFile.exists()) continue;

        final id = entity.name;
        final json = await infoFile.readAsString();
        final time = await infoFile.lastModified();
        final comic = _getComicFromJson(id, json, time);
        if (comic == null) continue;

        try {
          await infoFile.delete();
        } catch (e, s) {
          LogManager.addLog(LogLevel.warning, "IO",
              "Failed to remove legacy download metadata: ${safeNetworkError(e)}\n$s");
        }

        var directory = comic.name;
        var renamedEntity = entity;
        var i = -1;
        while (true) {
          try {
            final target =
                '${entity.parent.path}${Platform.pathSeparator}${sanitizeFileName(directory)}';
            renamedEntity = await renamedEntity.rename(target);
            break;
          } catch (e) {
            i++;
            if (i > 20) {
              // It seems that the error is unrelated to the directory name.
              Log.error("IO",
                  "Failed to rename downloaded directory: ${safeNetworkError(e)}");
              break;
            }
            directory = comic.name + i.toString();
          }
        }
        oldData[renamedEntity.name] = comic;
      }
    }
    _db = sqlite3.open("$path/download.db");
    _createTable();
    for (var entry in oldData.entries) {
      _addToDb(entry.value, entry.key);
    }
  }

  Future<void> dispose() {
    return _runLifecycle(() async {
      final initialization = _initFuture;
      if (initialization != null) {
        try {
          await initialization;
        } catch (_) {
          // Dispose still needs to release any partially initialized resources.
        }
      }
      try {
        await _waitForPendingCancellations();
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "Download",
            'Failed to finish pending download cancellation during dispose\n${safeNetworkError(e)}\n$s');
      }
      _runInit = false;
      isDownloading = false;
      _downloadControlGeneration++;
      final notification = refreshDownloadNotification();
      for (final item in downloading.toList()) {
        try {
          await item.stop();
        } catch (e, s) {
          LogManager.addLog(LogLevel.error, "Download",
              "Failed to stop download during dispose: ${safeNetworkError(e)}\n$s");
        }
      }
      downloading.clear();
      await notification;
      // [stop] removes in-progress task files, so an older non-empty snapshot
      // would resurrect tasks whose recorded progress no longer exists. Commit
      // the cleared queue before closing the database; imports that replace the
      // directory have already copied the source snapshot and remain resumable.
      if (path != null) {
        try {
          await _saveInfo();
        } catch (e, s) {
          LogManager.addLog(LogLevel.error, 'IO',
              'Failed to persist disposed download queue\n${safeNetworkError(e)}\n$s');
          // The stopped task files are no longer resumable. If the empty
          // snapshot cannot be committed, quarantine every recovery
          // candidate so startup cannot resurrect the stale queue.
          await _quarantineDisposedQueueFiles();
        }
      }
      await _queueWriteTail;
      _db?.dispose();
      _db = null;
      _customDownloadIdIndex = null;
      _DownloadDb.clearAllDirectoryCache();
    }, preserveEnqueues: false);
  }

  Future<void> _quarantineDisposedQueueFiles() async {
    final root = path;
    if (root == null) return;
    final target = File('$root$pathSep$_downloadQueueFileName');
    for (final candidate in <File>[
      target,
      File('${target.path}.tmp'),
      File('${target.path}.bak'),
    ]) {
      try {
        await _moveQueueFileAside(candidate, 'disposed');
      } catch (e, s) {
        LogManager.addLog(
            LogLevel.error,
            'IO',
            'Failed to quarantine disposed download queue candidate '
                '${candidate.path}\n${safeNetworkError(e)}\n$s');
      }
    }
  }

  ///初始化下载管理器
  Future<void> init() {
    final running = _initFuture;
    if (running != null) return running;
    if (_runInit) return Future<void>.value();
    final future = _initInternal();
    _initFuture = future;
    return future.whenComplete(() {
      if (identical(_initFuture, future)) _initFuture = null;
    });
  }

  Future<void> _initInternal() async {
    _runInit = true;
    isDownloading = false;
    _error = false;
    _customDownloadIdIndex = null;
    _stopping.clear();
    _startRequestedDuringStop = false;
    _pauseRequestedDuringStop = false;
    _downloadControlGeneration++;
    await refreshDownloadNotification();
    // Directory lookups are scoped to the currently opened download root.
    // A singleton manager may be reinitialized after a path switch, so a
    // cached directory from the previous database must never be reused.
    _DownloadDb.clearAllDirectoryCache();
    try {
      await _getPath();
      await _getInfo();
      await _initDb();
    } catch (_) {
      // A failed startup must be retryable after the caller fixes the path or
      // snapshot. Leaving _runInit=true would permanently hide later retries.
      _runInit = false;
      _db?.dispose();
      _db = null;
      rethrow;
    }
  }

  ///储存当前的下载队列信息, 每完成一张图片的下载调用一次
  Future<void> _saveInfo({bool notify = true}) async {
    if (notify) notifyListeners();
    final generation = _nextQueueGeneration();
    final data = <String, dynamic>{
      'version': _downloadQueueVersion,
      'state': 'committed',
      'generation': generation,
      'downloading': <Map<String, dynamic>>[],
      'pausedIds': _pausedItemIds.toList(),
    };
    for (var item in downloading) {
      (data['downloading'] as List<Map<String, dynamic>>).add(item.toMap());
    }
    final targetPath = "$path$pathSep$_downloadQueueFileName";
    final encoded = const JsonEncoder().convert(data);
    final write = _queueWriteTail.then<void>((_) async {
      await _writeQueueSnapshot(File(targetPath), encoded);
    });
    _queueWriteTail = write.catchError((Object error, StackTrace stack) {
      LogManager.addLog(LogLevel.error, 'IO',
          'Failed to save download information\n${safeNetworkError(error)}\n$stack');
    });
    return write;
  }

  int _nextQueueGeneration() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _queueGeneration = now > _queueGeneration ? now : _queueGeneration + 1;
    return _queueGeneration;
  }

  /// Queue additions happen from synchronous UI callbacks. Keep their
  /// persistence failure observable in logs without creating an unhandled
  /// future while retaining the awaitable `_saveInfo` API for lifecycle code.
  void _saveInfoDetached() {
    unawaited(_saveInfo().catchError((Object error, StackTrace stack) {
      LogManager.addLog(LogLevel.error, 'IO',
          'Failed to persist download queue\n${safeNetworkError(error)}\n$stack');
    }));
  }

  @visibleForTesting
  Future<void> persistQueueForTesting() => _saveInfo();

  /// Add a task only once. A queued task is identified by its durable id, so
  /// repeated taps or retries cannot create two workers for the same comic.
  bool _enqueue(DownloadingItem item) {
    if (_hasTaskId(item.id)) {
      LogManager.addLog(LogLevel.warning, 'Download',
          'Ignored duplicate download task: ${item.id}');
      return false;
    }
    if (_lifecycleOperation != null) {
      if (!_preserveLifecycleEnqueues) return false;
      _pendingLifecycleEnqueues.addLast(item);
      if (!isDownloading) {
        _startRequestedAfterLifecycle = true;
        _pauseRequestedAfterLifecycle = false;
      }
      return true;
    }
    downloading.addLast(item);
    _saveInfoDetached();
    if (!isDownloading) start();
    return true;
  }

  bool _hasTaskId(String id) {
    return downloading.any((queued) => queued.id == id) ||
        _pendingLifecycleEnqueues.any((queued) => queued.id == id);
  }

  Future<void> _writeQueueSnapshot(File target, String encoded) async {
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    try {
      await temporary.writeAsString(encoded, flush: true);

      // Keep the previous committed file until the replacement has completed;
      // startup recovery can restore it if the process stops between renames.
      if (await backup.exists()) await backup.delete();
      if (await target.exists()) await target.rename(backup.path);
      try {
        await temporary.rename(target.path);
      } catch (_) {
        if (!await target.exists() && await backup.exists()) {
          await backup.rename(target.path);
        }
        rethrow;
      }
    } catch (e, s) {
      // A failed write is not a committed snapshot. Keep it for diagnostics,
      // but prevent startup recovery from treating it as the newest commit.
      try {
        await _moveQueueFileAside(temporary, 'failed');
      } catch (cleanupError, cleanupStack) {
        LogManager.addLog(
            LogLevel.warning,
            'IO',
            'Failed to quarantine download snapshot temporary file '
                '${temporary.path}\n${safeNetworkError(cleanupError)}\n$cleanupStack');
      }
      Error.throwWithStackTrace(e, s);
    }
    // Cleanup is best-effort: a valid target is enough to recover on startup.
    if (await backup.exists()) {
      try {
        await backup.delete();
      } catch (e, s) {
        LogManager.addLog(LogLevel.warning, 'IO',
            'Failed to remove download snapshot backup\n${safeNetworkError(e)}\n$s');
      }
    }
  }

  /// move comic to first
  Future<void> moveToFirst(DownloadingItem item) async {
    final lifecycle = _lifecycleOperation;
    if (lifecycle != null) {
      await lifecycle;
      return moveToFirst(item);
    }
    if (!downloading.any((queued) => identical(queued, item)) ||
        identical(downloading.firstOrNull, item) ||
        _stopping.isNotEmpty) {
      return;
    }
    final wasDownloading = isDownloading;
    if (wasDownloading) await pause();
    if (_stopping.isNotEmpty ||
        !downloading.any((queued) => identical(queued, item))) {
      return;
    }
    _removeDownloadingIdentity(item);
    downloading.addFirst(item);
    if (wasDownloading) start();
    await _saveInfo();
  }

  bool _removeDownloadingIdentity(DownloadingItem item) {
    final items = downloading.toList();
    final index = items.indexWhere((queued) => identical(queued, item));
    if (index < 0) return false;
    items.removeAt(index);
    downloading
      ..clear()
      ..addAll(items);
    return true;
  }

  String generateId(String source, String id) {
    final matchBriefIdReg = ComicSource.find(source)?.matchBriefIdReg;
    if (matchBriefIdReg != null) {
      id = RegExp(matchBriefIdReg).firstMatch(id)!.group(1)!;
    }
    id = "$source-$id";
    return id;
  }

  bool get wifiOnlyEnabled =>
      appdata.settings.length > 112 && appdata.settings[112] == '1';

  @visibleForTesting
  Future<bool> Function()? wifiChecker;

  Future<bool> isCurrentlyOnWifi() async {
    if (wifiChecker != null) return wifiChecker!();
    if (!App.isAndroid) return true;
    try {
      final value =
          await const MethodChannel('com.github.pacalini.pica_comic/proxy')
              .invokeMethod<bool>('isOnWifi')
              .timeout(const Duration(seconds: 2));
      return value == true;
    } catch (_) {
      // If platform channel unavailable, do not block downloads.
      return true;
    }
  }

  Future<void> retrySingleItem(DownloadingItem item) async {
    if (!downloading.any((q) => identical(q, item))) return;
    _pausedItemIds.remove(item.id);
    item.failureReason = null;
    _error = false;
    _recentAutoSkips.clear();
    _batchSummarySent = false;
    _promoteNextRunnableItem(prefer: item);
    if (isDownloading) {
      await pause();
    }
    start();
  }

  void _recordBatchCompletion() {
    _completedBatchCount++;
    _maybeNotifyBatchSummary();
  }

  void _maybeNotifyBatchSummary() {
    final remaining = downloading.isNotEmpty;
    final activeOrRunnable = isDownloading &&
        downloading.any((item) => !_pausedItemIds.contains(item.id));
    if (!remaining &&
        !_batchSummarySent &&
        (_completedBatchCount > 0 || _failedBatchCount > 0)) {
      _batchSummarySent = true;
      final ok = _completedBatchCount;
      final fail = _failedBatchCount;
      _completedBatchCount = 0;
      _failedBatchCount = 0;
      unawaited(notifications.sendUnimportantNotification('下载队列已结束'.tl,
          fail > 0 ? '完成 $ok 个，失败 $fail 个，点击查看详情'.tl : '已完成 $ok 个任务'.tl));
    } else if (!activeOrRunnable &&
        _failedBatchCount > 0 &&
        !_batchSummarySent) {
      _batchSummarySent = true;
      final ok = _completedBatchCount;
      final fail = _failedBatchCount;
      _completedBatchCount = 0;
      _failedBatchCount = 0;
      unawaited(notifications.sendUnimportantNotification(
          '下载已暂停（有失败任务）'.tl, '完成 $ok 个，失败 $fail 个'.tl));
    }
  }

  ///当一个下载任务完成时, 调用此函数
  Future<void> _onFinish() async {
    final task = downloading.firstOrNull;
    if (task == null) return;
    if (!_removeDownloadingIdentity(task)) return;
    final controlGeneration = _downloadControlGeneration;
    try {
      // Commit the durable comic record before removing the queue snapshot.
      // If either conversion or queue persistence fails, restore the task so
      // restart/retry can safely replay an idempotent database upsert.
      _addToDb(await task.toDownloadedItem(), task.directory!);
      await _saveInfo();
    } catch (_) {
      if (!downloading.any((queued) => identical(queued, task))) {
        downloading.addFirst(task);
        notifyListeners();
      }
      rethrow;
    }
    StateController.findOrNull<DownloadPageLogic>()?.refresh();
    _recordBatchCompletion();
    _promoteNextRunnableItem();
    final front = downloading.firstOrNull;
    if (front == null || _pausedItemIds.contains(front.id)) {
      isDownloading = false;
      await refreshDownloadNotification();
    } else if (isDownloading &&
        controlGeneration == _downloadControlGeneration) {
      unawaited(_startFrontAfterWifiCheck(front));
    }
    _maybeNotifyBatchSummary();
  }

  Future<void> _startFrontAfterWifiCheck(DownloadingItem front) async {
    if (wifiOnlyEnabled) {
      final onWifi = await isCurrentlyOnWifi();
      if (!onWifi && isDownloading) {
        await _pauseInternal();
        notifyListeners();
        return;
      }
    }
    if (isDownloading && identical(downloading.firstOrNull, front)) {
      front.start();
    }
  }

  ///暂停下载
  Future<void> pause() async {
    if (_lifecycleOperation != null) {
      _pauseRequestedAfterLifecycle = true;
      _startRequestedAfterLifecycle = false;
      return;
    }
    await _pauseInternal();
  }

  Future<void> _pauseInternal() async {
    _downloadControlGeneration++;
    isDownloading = false;
    final notification = refreshDownloadNotification();
    final item = downloading.firstOrNull;
    try {
      if (item != null && _stopping.contains(item)) {
        _pauseRequestedDuringStop = true;
        _startRequestedDuringStop = false;
        return;
      }
      if (item != null) await item.pause();
    } finally {
      await notification;
    }
  }

  ///出现错误时调用此函数
  final List<DateTime> _recentAutoSkips = [];
  int _completedBatchCount = 0;
  int _failedBatchCount = 0;
  bool _batchSummarySent = false;

  bool get _autoSkipBudgetAvailable {
    final now = DateTime.now();
    _recentAutoSkips
        .removeWhere((t) => now.difference(t) > const Duration(seconds: 10));
    if (_recentAutoSkips.length >= 3) return false;
    _recentAutoSkips.add(now);
    return true;
  }

  Future<void> _onError() async {
    _failedBatchCount++;
    final failedItem = downloading.firstOrNull;
    if (continueOnItemError && failedItem != null && _autoSkipBudgetAvailable) {
      // Keep the failing task in the queue as individually paused so its
      // downloaded progress and retry option stay visible, and advance the
      // queue to the next runnable task instead of stalling all downloads.
      _pausedItemIds.add(failedItem.id);
      await pause();
      _promoteNextRunnableItem();
      final next = downloading.firstOrNull;
      if (next != null && !_pausedItemIds.contains(next.id)) {
        isDownloading = false;
        start();
        return;
      }
      _error = true;
      notifyListeners();
      await _saveInfo(notify: false);
      try {
        await notifications.sendNotification("下载出错".tl, "点击查看详情".tl);
      } catch (_) {}
      return;
    }
    _error = true;
    notifyListeners();
    try {
      await pause();
    } finally {
      try {
        await notifications.sendNotification("下载出错".tl, "点击查看详情".tl);
      } catch (e, s) {
        LogManager.addLog(LogLevel.warning, "Download",
            "Failed to send download error notification\n${safeNetworkError(e)}\n$s");
      }
    }
  }

  ///开始或继续下载
  void start() {
    if (wifiOnlyEnabled) {
      unawaited(_enforceWifiBeforeStart());
      return;
    }
    _startInternal();
  }

  Future<void> _enforceWifiBeforeStart() async {
    final onWifi = await isCurrentlyOnWifi();
    if (wifiOnlyEnabled && !onWifi) {
      Log.info(
          'Download', 'Wi-Fi-only mode: download start deferred until Wi-Fi');
      isDownloading = false;
      notifyListeners();
      return;
    }
    _startInternal();
  }

  void _startInternal() {
    _batchSummarySent = false;
    _failedBatchCount = 0;
    if (_lifecycleOperation != null) {
      if (_preserveLifecycleEnqueues) {
        _startRequestedAfterLifecycle = true;
        _pauseRequestedAfterLifecycle = false;
      }
      return;
    }
    if (isDownloading) return;
    if (_pausedItemIds.isNotEmpty) _pausedItemIds.clear();
    _promoteNextRunnableItem();
    final item = downloading.firstOrNull;
    if (item == null) return;
    if (_stopping.contains(item)) {
      _pauseRequestedDuringStop = false;
      _startRequestedDuringStop = true;
      return;
    }
    _downloadControlGeneration++;
    _error = false;
    isDownloading = true;
    unawaited(refreshDownloadNotification());
    item.start();
  }

  ///取消指定的下载
  Future<void> cancel(String id) async {
    _pausedItemIds.remove(id);
    final lifecycle = _lifecycleOperation;
    if (lifecycle != null) {
      await lifecycle;
      return cancel(id);
    }
    final item = downloading.cast<DownloadingItem?>().firstWhere(
          (item) => item?.id == id,
          orElse: () => null,
        );
    if (item == null) {
      // The queue entry is removed before its final snapshot write. Resolve a
      // repeated request against the in-flight operation during that window.
      for (final entry in _cancellationOperations.entries) {
        if (entry.key.id == id) {
          await entry.value;
          return;
        }
      }
      return;
    }
    final pending = _cancellationOperations[item];
    if (pending != null) {
      await pending;
      return;
    }

    // Register before invoking the async body. A stop implementation may
    // synchronously trigger another cancellation callback.
    final completer = Completer<void>();
    final operation = completer.future;
    _cancellationOperations[item] = operation;
    unawaited(_cancelItem(item).then<void>(
      (_) {
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    ));
    try {
      await operation;
    } finally {
      if (identical(_cancellationOperations[item], operation)) {
        _cancellationOperations.remove(item);
      }
    }
  }

  @visibleForTesting
  Future<T> runLifecycleForTesting<T>(Future<T> Function() action) {
    return _runLifecycle(action, preserveEnqueues: true);
  }

  Future<T> _runLifecycle<T>(Future<T> Function() action,
      {required bool preserveEnqueues}) async {
    final running = _lifecycleOperation;
    if (running != null) await running;

    final completer = Completer<void>();
    final operation = completer.future;
    _lifecycleOperation = operation;
    _preserveLifecycleEnqueues = preserveEnqueues;
    try {
      return await action();
    } finally {
      var shouldStart = false;
      try {
        if (preserveEnqueues) {
          await _flushPendingLifecycleEnqueues();
          shouldStart =
              _startRequestedAfterLifecycle && !_pauseRequestedAfterLifecycle;
        } else {
          _pendingLifecycleEnqueues.clear();
        }
      } finally {
        // A failed durable flush must not leave callers waiting on a gate
        // whose operation can never complete. Items already moved into the
        // main queue remain available for a later persistence retry.
        _startRequestedAfterLifecycle = false;
        _pauseRequestedAfterLifecycle = false;
        if (identical(_lifecycleOperation, operation)) {
          _preserveLifecycleEnqueues = false;
          _lifecycleOperation = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
      if (shouldStart) start();
    }
  }

  Future<void> _flushPendingLifecycleEnqueues() async {
    if (_pendingLifecycleEnqueues.isEmpty) return;
    final pending = List<DownloadingItem>.of(_pendingLifecycleEnqueues);
    _pendingLifecycleEnqueues.clear();
    for (final item in pending) {
      if (!_hasTaskId(item.id)) downloading.addLast(item);
    }
    await _saveInfo();
  }

  Future<void> _waitForPendingCancellations() async {
    Object? firstError;
    StackTrace? firstStack;
    while (_cancellationOperations.isNotEmpty) {
      final pending = List<Future<void>>.of(_cancellationOperations.values);
      for (final operation in pending) {
        try {
          await operation;
        } catch (error, stack) {
          firstError ??= error;
          firstStack ??= stack;
        }
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  Future<void> _cancelItem(DownloadingItem item) async {
    final originalItems = downloading.toList();
    final originalIndex =
        originalItems.indexWhere((queued) => identical(queued, item));
    if (originalIndex < 0) return;
    final wasFirst = originalIndex == 0;
    final wasDownloading = isDownloading;
    var removed = false;

    if (wasFirst) _downloadControlGeneration++;

    if (wasFirst) {
      _error = false;
      isDownloading = false;
      final notification = refreshDownloadNotification();
      _stopping.add(item);
      try {
        await item.stop().timeout(const Duration(seconds: 6), onTimeout: () {
          Log.warning('Download',
              'Cancel item stop timed out; removing from queue anyway: ${item.id}');
        });
      } catch (e, s) {
        LogManager.addLog(LogLevel.error, "Download",
            "Failed to remove download: ${safeNetworkError(e)}\n$s");
      } finally {
        removed = _removeDownloadingIdentity(item);
        _stopping.remove(item);
        try {
          await notification.timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    } else {
      removed = _removeDownloadingIdentity(item);
    }

    final shouldResume = wasFirst &&
        !_pauseRequestedDuringStop &&
        (wasDownloading || _startRequestedDuringStop);
    if (wasFirst) {
      _startRequestedDuringStop = false;
      _pauseRequestedDuringStop = false;
    }

    // Do not release the queue head or start another task until the durable
    // snapshot reflects the removal. If persistence fails, restore the task
    // at its original position and leave the manager paused so the caller can
    // fix storage and retry without resurrecting a stale snapshot on restart.
    try {
      await _saveInfo(notify: false);
    } catch (_) {
      if (removed && !downloading.any((queued) => identical(queued, item))) {
        final items = downloading.toList();
        var restoreIndex = originalIndex;
        if (restoreIndex > items.length) restoreIndex = items.length;
        items.insert(restoreIndex, item);
        downloading
          ..clear()
          ..addAll(items);
      }
      if (!wasFirst && wasDownloading) {
        try {
          await pause();
        } catch (e, s) {
          LogManager.addLog(
              LogLevel.warning,
              "Download",
              "Failed to pause queue after cancellation persistence failure: "
                  "${safeNetworkError(e)}\n$s");
        }
      }
      isDownloading = false;
      notifyListeners();
      rethrow;
    }

    notifyListeners();
    if (downloading.isEmpty) {
      isDownloading = false;
      await refreshDownloadNotification();
    } else if (shouldResume) {
      start();
    }
  }

  Future<DownloadedItem?> getComicOrNull(String id) async {
    return _getComicWithDb(id);
  }

  /// Reads, transforms and saves the latest record without an async gap.
  DownloadedItem updateComic(
      String id, DownloadedItem Function(DownloadedItem) update) {
    if (_db == null || _lifecycleOperation != null) {
      throw StateError('下载目录正在切换，请稍后重试');
    }
    final existing = _getComicWithDb(id);
    if (existing == null) {
      throw StateError('下载记录已删除，请重新打开下载详情');
    }
    final directory = existing.directory;
    if (directory == null) {
      throw StateError('下载目录信息不完整，请重新打开下载详情');
    }
    final safeDirectory = _findAccurateDirectory(directory);
    final time = existing.time;
    final item = update(existing);
    if (item.id != id || item.type != existing.type) {
      throw StateError('下载记录已变化，已保留当前状态');
    }
    if (identical(item, existing)) return item;
    item
      ..directory = safeDirectory
      ..time = time;
    _addToDb(item, safeDirectory, time);
    return item;
  }

  ///删除已下载的漫画
  Future<void> delete(List<String> ids) async {
    var changed = false;
    try {
      for (var id in ids) {
        // Deletion is intentionally idempotent: the UI can retry after a
        // successful delete without requiring the database row to still exist.
        final directory = _directoryOrNull(id);
        if (directory == null) {
          // A legacy or partially migrated row may not have a directory. There
          // is no filesystem target to remove, but the database record is still
          // deletable and must not become an orphan.
          changed = _deleteFromDb(id) || changed;
          _DownloadDb.clearDirectoryCache(id);
          continue;
        }
        var comic = Directory("$path/$directory");
        try {
          await comic.delete(recursive: true);
        } catch (e) {
          if (e is PathNotFoundException) {
            //忽略
          } else {
            // Keep the durable database row when the filesystem operation
            // fails; it is the only record that can make the deletion
            // retryable after a restart.
            rethrow;
          }
        }
        changed = _deleteFromDb(id) || changed;
        _DownloadDb.clearDirectoryCache(id);
      }
    } finally {
      // Publish committed changes even if a later item could not be deleted.
      if (changed) {
        notifyListeners();
      }
    }
  }

  /// return error message when error, or null if success.
  Future<String?> deleteEpisode(DownloadedItem comic, int ep) async {
    try {
      final db = _db;
      final downloadPath = path;
      final current = _getComicWithDb(comic.id);
      if (current == null || _lifecycleOperation != null) {
        throw StateError('下载记录已变化，请重新打开下载详情');
      }
      if (!current.downloadedEps.contains(ep)) return null;
      if (current.downloadedEps.length == 1) {
        return "Delete Error: only one downloaded episode";
      }
      final comicDirectory = "$downloadPath/${getDirectory(comic.id)}";
      final episodeDirectory = Directory("$comicDirectory/${ep + 1}");
      if (await episodeDirectory.exists()) {
        await episodeDirectory.delete(recursive: true);
      }
      var size = await Directory(comicDirectory).getMBSize();
      if (!identical(_db, db) ||
          path != downloadPath ||
          _lifecycleOperation != null) {
        throw StateError('下载目录已变化，请重新打开下载详情');
      }
      final latest = _getComicWithDb(comic.id);
      if (latest == null ||
          latest.directory != current.directory ||
          latest.time != current.time) {
        throw StateError('下载记录已变化，请重新打开下载详情');
      }
      latest.downloadedEps.remove(ep);
      latest.comicSize = size;
      _addToDb(latest, latest.directory!, latest.time);
      comic.downloadedEps
        ..clear()
        ..addAll(latest.downloadedEps);
      comic.comicSize = size;
      return null;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "IO", "${safeNetworkError(e)}\n$s");
      return e.toString();
    }
  }

  /// 获取漫画章节的长度, 适用于有章节的漫画
  Future<int> getEpLength(String id, int ep) async {
    var directory = Directory("$path/${getDirectory(id)}/$ep");
    var files = directory.list();
    return files.length;
  }

  /// 获取漫画的长度, 适用于无章节的漫画
  Future<int> getComicLength(String id) async {
    var directory = Directory("$path/${getDirectory(id)}");
    var files = directory.list();
    return await files.length - 1;
  }

  ///获取图片, 对于无章节的漫画, ep参数为0
  File getImage(String id, int ep, int index) {
    String downloadPath;
    if (ep == 0) {
      downloadPath = "$path/${getDirectory(id)}/";
    } else {
      downloadPath = "$path/${getDirectory(id)}/$ep/";
    }
    for (var file in Directory(downloadPath).listSync()) {
      if (file.uri.pathSegments.last.replaceFirst(RegExp(r"\..+"), "") ==
          index.toString()) {
        return file as File;
      }
    }
    throw Exception("File not found");
  }

  Future<File> getImageAsync(String id, int ep, int index) async {
    String downloadPath;
    if (ep == 0) {
      downloadPath = "$path/${getDirectory(id)}/";
    } else {
      downloadPath = "$path/${getDirectory(id)}/$ep/";
    }
    var fileName = _downloadedFileName["$id$ep$index"];
    if (fileName != null) {
      return File(downloadPath + fileName);
    }
    await for (var file in Directory(downloadPath).list()) {
      var i = file.uri.pathSegments.last.replaceFirst(RegExp(r"\..+"), "");
      if (i.isNum) {
        if (_downloadedFileName.length > 2000) {
          _downloadedFileName.remove(_downloadedFileName.keys.first);
        }
        _downloadedFileName["$id$ep$i"] = file.name;
      }
    }
    if (_downloadedFileName["$id$ep$index"] == null) {
      throw Exception("File not found");
    }
    return File(downloadPath + _downloadedFileName["$id$ep$index"]!);
  }

  static final _downloadedFileName = <String, String>{};

  ///获取封面, 所有漫画源通用
  File getCover(String id) {
    return File("$path/${getDirectory(id)}/cover.jpg");
  }
}

DownloadingItem downloadingItemFromMap(
    Map<String, dynamic> map,
    DownloadProgressCallback whenFinish,
    DownloadProgressCallback whenError,
    Future<void> Function() updateInfo) {
  switch (map["type"]) {
    case 0:
      return PicDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 1:
      return EhDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 2:
      return JmDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 3:
      return HitomiDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 4:
      return DownloadingHtComic.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 5:
      return NhentaiDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 6:
      return CustomDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 7:
      return FavoriteDownloading.fromMap(
          map, whenFinish, whenError, updateInfo, map["id"]);
    case 8:
      return R34VideoDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo);
    case 9:
      return MissAvDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo);
    case 10:
      return ExtraVideoDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo);
    case 11:
      return ExtraVideoDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo);
    case 12:
      return ExtraVideoDownloadingItem.fromMap(
          map, whenFinish, whenError, updateInfo);
    default:
      throw UnimplementedError();
  }
}

extension AddDownloadExt on DownloadManager {
  ///添加哔咔漫画下载
  bool addPicDownload(ComicItem comic, List<int> downloadEps) {
    return _enqueue(PicDownloadingItem(
        comic, downloadEps, _onFinish, _onError, _saveInfo, comic.id));
  }

  ///添加E-Hentai下载
  void addEhDownload(Gallery gallery, [int type = 0]) {
    final id = getGalleryId(gallery.link);
    _enqueue(
        EhDownloadingItem(gallery, _onFinish, _onError, _saveInfo, id, type));
  }

  ///添加禁漫下载
  bool addJmDownload(JmComicInfo comic, List<int> downloadEps) {
    return _enqueue(JmDownloadingItem(
        comic, downloadEps, _onFinish, _onError, _saveInfo, "jm${comic.id}"));
  }

  ///添加Hitomi下载
  void addHitomiDownload(HitomiComic comic, String cover, String link) {
    final id = "hitomi${comic.id}";
    _enqueue(HitomiDownloadingItem(
        comic, cover, link, _onFinish, _onError, _saveInfo, id));
  }

  ///添加绅士漫画下载
  void addHtDownload(HtComicInfo comic) {
    final id = "Ht${comic.id}";
    _enqueue(DownloadingHtComic(comic, _onFinish, _onError, _saveInfo, id));
  }

  void addNhentaiDownload(NhentaiComic comic) {
    final id = "nhentai${comic.id}";
    _enqueue(NhentaiDownloadingItem(comic, _onFinish, _onError, _saveInfo, id));
  }

  void addRule34VideoDownload(R34Video video, String quality) {
    _enqueue(R34VideoDownloadingItem(
        video, quality, _onFinish, _onError, _saveInfo));
  }

  void addMissAvDownload(MissAvVideo video,
      {int quality = 720, String? initialMediaUrl}) {
    _enqueue(MissAvDownloadingItem(
        video, quality, _onFinish, _onError, _saveInfo,
        initialMediaUrl: initialMediaUrl));
  }

  bool addExtraVideoDownload(PlayableVideo video, {String? quality}) {
    return _enqueue(ExtraVideoDownloadingItem.fromVideo(video,
        quality: quality,
        onFinish: _onFinish,
        onError: _onError,
        updateInfo: _saveInfo));
  }

  bool addCustomDownload(ComicInfoData comic, List<int> downloadEps) {
    var id = generateId(comic.sourceKey, comic.comicId);
    return _enqueue(CustomDownloadingItem(
        comic, downloadEps, _onFinish, _onError, _saveInfo, id));
  }

  void addFavoriteDownload(FavoriteItem comic) {
    if (sourceIdMatches(comic.type.key, missavKey)) {
      final id = missAvHistoryVideoId(comic.target);
      if (id == null) throw StateError('Invalid MissAV target');
      addMissAvDownload(MissAvVideo(
          brief: MissAvVideoBrief(
              id: id, title: comic.name, cover: comic.coverPath),
          url: MissAvVideoUrl.urlFor(id)));
      return;
    }
    for (final entry in {
      hanimeKey:
          hanimeIdOf(comic.target) ?? (hanimeHistoryId(comic.target) ?? ''),
      iwaraKey: iwaraIdOf(comic.target) ?? (iwaraHistoryId(comic.target) ?? ''),
      jableKey: jableIdOf(comic.target) ?? (jableHistoryId(comic.target) ?? ''),
    }.entries) {
      if (!sourceIdMatches(comic.type.key, entry.key)) continue;
      if (entry.value.isEmpty) throw StateError('Invalid video target');
      final quality = switch (entry.key) {
        jableKey => '1080p',
        iwaraKey => 'Source',
        _ => '1080p',
      };
      _enqueue(ExtraVideoDownloadingItem(
          sourceKey: entry.key,
          videoId: entry.key == jableKey
              ? normalizeJableId(entry.value)
              : entry.value,
          title: comic.name,
          subtitle: '',
          poster: comic.coverPath,
          tags: comic.tags,
          quality: quality,
          onFinish: _onFinish,
          onError: _onError,
          updateInfo: _saveInfo));
      return;
    }
    if (sourceIdMatches(comic.type.key, rule34videoKey)) {
      addRule34VideoDownload(
          R34Video(
              id: comic.target,
              title: comic.name,
              poster: comic.coverPath,
              sources: const []),
          '1080p');
      return;
    }
    var id = switch (comic.type.comicType) {
      ComicType.picacg => comic.target,
      ComicType.ehentai => getGalleryId(comic.target),
      ComicType.jm => "jm${comic.target}",
      ComicType.hitomi => () {
          final galleryId = hitomiGalleryIdFromTarget(comic.target);
          if (galleryId == null) throw StateError('Invalid Hitomi target');
          return "hitomi$galleryId";
        }(),
      ComicType.htManga => "Ht${comic.target}",
      ComicType.nhentai => "nhentai${comic.target}",
      _ => generateId(comic.type.comicSource.key, comic.target)
    };
    _enqueue(FavoriteDownloading(comic, _onFinish, _onError, _saveInfo, id));
  }
}

DownloadedItem? _getComicFromJson(String id, String json, DateTime time,
    [String? directory]) {
  DownloadedItem comic;
  try {
    if (id.startsWith('missav-')) {
      comic = MissAvDownloadedVideo.fromJson(jsonDecode(json));
    } else if (id.startsWith('rule34video-')) {
      comic = R34DownloadedVideo.fromJson(jsonDecode(json));
    } else if (id.startsWith('hanime-') ||
        id.startsWith('iwara-') ||
        id.startsWith('jable-')) {
      comic = ExtraVideoDownloadedItem.fromJson(jsonDecode(json));
    } else if (id.contains('-')) {
      comic = CustomDownloadedItem.fromJson(jsonDecode(json));
    } else if (id.startsWith("jm")) {
      comic = DownloadedJmComic.fromMap(jsonDecode(json));
    } else if (id.startsWith("hitomi")) {
      comic = DownloadedHitomiComic.fromMap(jsonDecode(json));
    } else if (id.startsWith("nhentai")) {
      comic = NhentaiDownloadedComic.fromJson(jsonDecode(json));
    } else if (id.startsWith("Ht")) {
      comic = DownloadedHtComic.fromJson(jsonDecode(json));
    } else if (id.isNum) {
      comic = DownloadedGallery.fromJson(jsonDecode(json));
    } else {
      comic = DownloadedComic.fromJson(jsonDecode(json));
    }
    comic.time = time;
    comic.directory = directory;
    return comic;
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "IO",
        "Failed to get downloaded comic info:\n${safeNetworkError(e)}\n$s");
    return null;
  }
}

abstract mixin class _DownloadDb {
  Database? get _db;

  Map<(int, String), String>? _customDownloadIdIndex;

  void _createTable() {
    _db!.execute('''
      create table if not exists download (
        id text primary key,
        title text,
        subtitle text,
        time int,
        directory text,
        size int,
        json text
      )
    ''');
  }

  void _addToDb(DownloadedItem item, String directory, [DateTime? time]) {
    _db!.execute('''
      insert or replace into download
      values (?,?,?,?,?,?,?)
    ''', [
      item.id,
      item.name,
      item.subTitle,
      (time ?? DateTime.now()).millisecondsSinceEpoch,
      directory,
      item.comicSize,
      jsonEncode(item.toJson()),
    ]);
    _customDownloadIdIndex = null;
  }

  bool isExists(String id) {
    // A task can be constructed by a queue recovery test before the optional
    // download database has been opened. Treat that state as no completed
    // record; normal startup initializes [_db] before downloads begin.
    if (_db == null) return false;
    var result = _db!.select('''
      select id from download
      where id = ?
    ''', [id]);
    return result.isNotEmpty;
  }

  /// Finds a completed custom-source download after its source definition was
  /// removed. Favorites persist the source hash and comic ID, not the key.
  String? findCustomDownloadId(int sourceKeyHash, String comicId) {
    final db = _db;
    if (db == null) return null;
    final index = _customDownloadIdIndex ??= _buildCustomDownloadIdIndex(db);
    return index[(sourceKeyHash, comicId)];
  }

  Map<(int, String), String> _buildCustomDownloadIdIndex(Database db) {
    final index = <(int, String), String>{};
    final ambiguous = <(int, String)>{};
    for (final row in db.select('select id, json from download')) {
      try {
        final id = row['id'] as String;
        if (!id.contains('-')) continue;
        final item = CustomDownloadedItem.fromJson(jsonDecode(row['json']));
        if (item.id != id || item.sourceKey.isEmpty || item.comicId.isEmpty) {
          continue;
        }
        final identity = (item.sourceKey.hashCode, item.comicId);
        if (ambiguous.contains(identity)) continue;
        if (index.containsKey(identity)) {
          index.remove(identity);
          ambiguous.add(identity);
        } else {
          index[identity] = id;
        }
      } catch (_) {
        continue;
      }
    }
    return index;
  }

  bool _deleteFromDb(String id) {
    _db!.execute('''
      delete from download
      where id = ?
    ''', [id]);
    final changed = _db!.getUpdatedRows() > 0;
    _customDownloadIdIndex = null;
    return changed;
  }

  DownloadedItem? _getComicWithDb(String id) {
    var result = _db!.select('''
      select * from download
      where id = ?
    ''', [id]);
    if (result.isEmpty) return null;
    var data = result.first;
    return _getComicFromJson(
      data['id'],
      data['json'],
      DateTime.fromMillisecondsSinceEpoch(data['time']),
      data['directory'],
    );
  }

  int get total {
    final db = _db;
    if (db == null) return 0;
    var result = db.select('''
      select count(*) from download
    ''');
    return result.first['count(*)'];
  }

  static const _orderColumns = <String, String>{
    'time': 'time',
    'title': 'title',
    'subtitle': 'subtitle',
    'size': 'size',
  };

  /// order: time, title, subtitle, size
  List<DownloadedItem> getAll(
      [String order = 'time', String direction = 'desc']) {
    final column = _orderColumns[order];
    if (column == null) {
      throw ArgumentError.value(order, 'order', 'Unsupported download sort');
    }
    final normalizedDirection = direction.toLowerCase();
    if (normalizedDirection != 'asc' && normalizedDirection != 'desc') {
      throw ArgumentError.value(direction, 'direction', 'Expected ASC or DESC');
    }
    final sqlDirection = normalizedDirection.toUpperCase();
    var result = _db!.select('''
      select * from download
      order by $column $sqlDirection, id ASC
    ''');
    return result
        .map(
          (e) => _getComicFromJson(e['id'], e['json'],
              DateTime.fromMillisecondsSinceEpoch(e['time']), e['directory']),
        )
        .whereType<DownloadedItem>()
        .toList();
  }

  static final _cache = <String, String>{};

  static void clearDirectoryCache(String id) => _cache.remove(id);

  static void clearAllDirectoryCache() => _cache.clear();

  String? _directoryOrNull(String id) {
    var directory = _cache[id];
    if (directory == null) {
      var result = _db!.select('''
      select directory from download
      where id = ?
    ''', [id]);
      if (result.isEmpty) return null;
      directory = result.first['directory'] as String?;
      if (directory == null || directory.isEmpty) return null;
      directory = _findAccurateDirectory(directory);
      if (_cache.length > 50) {
        _cache.remove(_cache.keys.first);
      }
      _cache[id] = directory;
    }
    return directory;
  }

  String getDirectory(String id) {
    final directory = _directoryOrNull(id);
    if (directory == null) {
      throw StateError('Downloaded comic not found: $id');
    }
    return directory;
  }

  String _findAccurateDirectory(String directory) {
    if (directory.isEmpty || directory == '.' || directory == '..') {
      throw StateError('Unsafe downloaded directory');
    }
    if (directory.contains('/') || directory.contains(r'\')) {
      throw StateError('Unsafe downloaded directory');
    }
    try {
      if (sanitizeFileName(directory) != directory) {
        throw StateError('Unsafe downloaded directory');
      }
    } catch (error) {
      if (error is StateError) rethrow;
      throw StateError('Unsafe downloaded directory');
    }
    return directory;
  }
}

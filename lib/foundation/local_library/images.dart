import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../network/download_progress.dart';
import '../cache_manager.dart';
import 'android_access.dart';
import 'index.dart';
import 'location.dart';
import 'scan.dart';

class LocalLibraryBusy implements Exception {
  const LocalLibraryBusy();
  @override
  String toString() => '本地图片读取繁忙，请重试';
}

/// Shares page reads while each reader retains its own cancellable subscription.
class LocalLibraryImages {
  LocalLibraryImages({
    this.maxActive = 2,
    this.maxWaiting = 16,
    Future<String?> Function(String)? findCache,
    Future<void> Function(String, Uint8List)? writeCache,
    AndroidLocalDirectoryAccess Function(LocalLibraryLocation)? documentAccess,
  })  : assert(maxActive > 0),
        assert(maxWaiting >= 0),
        _findCache = findCache ?? ((key) => CacheManager().findCache(key)),
        _writeCache = writeCache ??
            ((key, bytes) => CacheManager().writeCache(key, bytes)),
        _documentAccess = documentAccess ??
            ((location) =>
                AndroidLocalDirectoryAccess(location.tree!, location.root));

  final int maxActive, maxWaiting;
  final Future<String?> Function(String) _findCache;
  final Future<void> Function(String, Uint8List) _writeCache;
  final AndroidLocalDirectoryAccess Function(LocalLibraryLocation)
      _documentAccess;
  final _tasks = <String, _PageRead>{};
  final _waiting = <_PageRead>[];
  int _active = 0;
  bool _closed = false;
  bool _restoring = false;
  Completer<void>? _idle;
  int get active => _active;
  int get waiting => _waiting.length;

  static String key(LocalLibraryRoot root, LocalLibraryPage page) =>
      jsonEncode([
        'local-library-page',
        root.id,
        root.scannedAt.millisecondsSinceEpoch,
        root.location.key,
        page.id,
        page.reference
      ]);

  Stream<DownloadProgress> load(LocalLibraryRoot root, LocalLibraryPage page) =>
      Stream<DownloadProgress>.multi((subscriber) {
        if (_closed || _restoring || root.needsReattach) {
          if (root.needsReattach) {
            subscriber.addError(const FileSystemException('请先重新关联本地目录'));
            subscriber.close();
            return;
          }
          subscriber.addError(const LocalScanCancelled());
          subscriber.close();
          return;
        }
        final cacheKey = key(root, page);
        var task = _tasks[cacheKey];
        if (task == null) {
          if (_active >= maxActive && _waiting.length >= maxWaiting) {
            subscriber.addError(const LocalLibraryBusy());
            subscriber.close();
            return;
          }
          task = _PageRead(cacheKey, root, page);
          _tasks[cacheKey] = task;
          _waiting.add(task);
        }
        final current = task;
        current.subscribers.add(subscriber);
        subscriber.onCancel = () {
          current.subscribers.remove(subscriber);
          if (current.subscribers.isEmpty && !current.finished) {
            _cancel(current);
          }
        };
        _drain();
      });

  void _cancel(_PageRead task) {
    task.cancelled = true;
    if (identical(_tasks[task.key], task)) _tasks.remove(task.key);
    _waiting.remove(task);
    final access = task.access;
    if (access != null) unawaited(access.close().catchError((Object _) {}));
  }

  void _drain() {
    while (!_closed && _active < maxActive && _waiting.isNotEmpty) {
      final task = _waiting.removeAt(0);
      _active++;
      unawaited(_read(task));
    }
  }

  Future<void> _read(_PageRead task) async {
    try {
      task.check();
      final location = task.root.location;
      location.identityReference(task.page.reference);
      Uint8List? bytes;
      String? cached;
      if (location.isDocument) {
        cached = await _findCache(task.key);
        task.check();
        if (cached == null) {
          final access = task.access = _documentAccess(location);
          try {
            bytes = await access.readPage(task.page.reference);
          } finally {
            await access.close();
          }
          task.check();
          // Cache failures must not hide an already readable original page.
          try {
            await _writeCache(task.key, bytes);
            cached = await _findCache(task.key);
          } catch (_) {}
          task.check();
        }
      } else {
        const limit = 64 * 1024 * 1024;
        final file = File(task.page.reference);
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const FileSystemException('本地图片不存在，请重新扫描目录');
        }
        final canonicalRoot =
            await Directory(location.root.reference).resolveSymbolicLinks();
        final canonicalPage = await file.resolveSymbolicLinks();
        LocalLibraryLocation.file(canonicalRoot, location.root.name)
            .identityReference(canonicalPage);
        final size = await file.length();
        if (size < 1 || size > limit) {
          throw const FormatException('本地图片为空或超过大小限制');
        }
        final buffer = BytesBuilder(copy: false);
        await for (final chunk in file.openRead(0, limit + 1)) {
          task.check();
          buffer.add(chunk);
          if (buffer.length > limit) {
            throw const FormatException('本地图片超过大小限制');
          }
        }
        bytes = buffer.takeBytes();
        if (bytes.isEmpty) throw const FormatException('本地图片为空');
        cached = file.path;
      }
      task.check();
      final result =
          DownloadProgress(1, 1, task.key, cached ?? '', bytes, null, task.key);
      for (final subscriber in task.subscribers.toList()) {
        subscriber.add(result);
      }
    } catch (error, stack) {
      if (!task.cancelled) {
        for (final subscriber in task.subscribers.toList()) {
          subscriber.addError(error, stack);
        }
      }
    } finally {
      task.finished = true;
      if (identical(_tasks[task.key], task)) _tasks.remove(task.key);
      for (final subscriber in task.subscribers.toList()) {
        subscriber.close();
      }
      task.subscribers.clear();
      _active--;
      if (_active == 0) {
        _idle?.complete();
        _idle = null;
      }
      _drain();
    }
  }

  void _cancelAll() {
    for (final task in _tasks.values.toList()) {
      _cancel(task);
      for (final subscriber in task.subscribers.toList()) {
        subscriber.addError(const LocalScanCancelled());
        subscriber.close();
      }
      task.subscribers.clear();
    }
  }

  Future<void> beginRestore() {
    _restoring = true;
    _cancelAll();
    return _active == 0
        ? Future<void>.value()
        : (_idle ??= Completer<void>()).future;
  }

  void finishRestore() => _restoring = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _cancelAll();
  }
}

class _PageRead {
  _PageRead(this.key, this.root, this.page);
  final String key;
  final LocalLibraryRoot root;
  final LocalLibraryPage page;
  final subscribers = <MultiStreamController<DownloadProgress>>{};
  AndroidLocalDirectoryAccess? access;
  bool cancelled = false, finished = false;
  void check() {
    if (cancelled) throw const LocalScanCancelled();
  }
}

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../network/network_logging.dart';
import '../../network/res.dart';
import '../data_maintenance.dart';
import '../local_favorites.dart';
import '../log.dart';
import 'snapshot.dart';
import 'source_loader.dart';

class _FollowCheckBatch {
  _FollowCheckBatch(this.store, this.scope, Iterable<WorkKey> works)
      : pending = Queue.of(works),
        total = works.length;

  final LocalFavoritesManager store;
  final FollowUpdateScope scope;
  final Queue<WorkKey> pending;
  final int total;
  final done = Completer<void>();
  final errors = <WorkKey, String>{};
  int completed = 0;
  int active = 0;
  bool cancelled = false;
}

/// One global request limit, including requests from cancelled checks.
class FollowUpdateChecker extends ChangeNotifier {
  FollowUpdateChecker({
    LocalFavoritesManager Function()? store,
    Future<Res<FollowUpdateSnapshot>> Function(WorkKey)? load,
    this.concurrency = 2,
  })  : _store = store ?? LocalFavoritesManager.new,
        _load = load ??
            ((key) => FollowUpdateSourceLoader().load(key.source, key.id)) {
    if (concurrency < 1 || concurrency > 3) {
      throw ArgumentError.value(concurrency, 'concurrency');
    }
  }

  static final instance = FollowUpdateChecker();

  final LocalFavoritesManager Function() _store;
  final Future<Res<FollowUpdateSnapshot>> Function(WorkKey) _load;
  final int concurrency;
  _FollowCheckBatch? _batch;
  int _generation = 0;
  int _inFlight = 0;
  int _restoreDepth = 0;
  bool _waitingForMaintenance = false;
  bool _disposed = false;
  bool _automaticStarting = false;

  String? get folder => _batch?.scope.folder;
  int get total => _batch?.total ?? 0;
  int get completed => _batch?.completed ?? 0;
  int get inFlight => _inFlight;
  bool get running => _batch != null && !_batch!.done.isCompleted;
  bool get cancelled => _batch?.cancelled ?? false;
  bool get pausedForRestore => _restoreDepth > 0;
  Map<WorkKey, String> get errors => Map.unmodifiable(_batch?.errors ?? {});

  Future<void> checkAutomatically({DateTime? now}) async {
    if (_disposed || pausedForRestore || running || _automaticStarting) return;
    _automaticStarting = true;
    final generation = _generation;
    try {
      final store = _store();
      final folder =
          await store.claimAutomaticFollowCheck(now ?? DateTime.now());
      final preferences = store.followUpdatePreferences;
      if (folder != null &&
          !_disposed &&
          !pausedForRestore &&
          !running &&
          generation == _generation &&
          preferences.automatic &&
          preferences.folder == folder) {
        await checkFolder(folder);
      }
    } catch (error) {
      LogManager.addLog(LogLevel.warning, 'FollowUpdates',
          'Automatic check failed: ${safeNetworkError(error)}');
    } finally {
      _automaticStarting = false;
    }
  }

  Future<void> checkFolder(String folder, {Iterable<WorkKey>? only}) async {
    if (_disposed) throw StateError('Follow-update checker is disposed');
    if (pausedForRestore) throw StateError('Data restore is in progress');
    cancel();
    final generation = _generation;
    final selected = only?.toSet();
    final batch = await DataMaintenance.run(() {
      if (_disposed || pausedForRestore || generation != _generation) {
        return null;
      }
      final store = _store();
      final scope = store.followUpdateScope(folder);
      return _FollowCheckBatch(store, scope,
          scope.works.keys.where((key) => selected?.contains(key) ?? true));
    }, operationName: 'follow-update-start');
    if (batch == null || _disposed || generation != _generation) return;
    _batch = batch;
    _pump();
    _notify();
    await batch.done.future;
  }

  void cancel() {
    _generation++;
    final batch = _batch;
    if (batch == null || batch.done.isCompleted) return;
    batch.cancelled = true;
    batch.pending.clear();
    batch.done.complete();
    _notify();
  }

  void Function() pauseForRestore() {
    _restoreDepth++;
    cancel();
    _notify();
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      _restoreDepth--;
      _notify();
    };
  }

  bool _isCurrent(_FollowCheckBatch batch) =>
      !_disposed &&
      !pausedForRestore &&
      identical(batch, _batch) &&
      !batch.cancelled &&
      batch.store.isFollowUpdateScopeCurrent(batch.scope);

  void _pump() {
    if (_disposed) return;
    final batch = _batch;
    if (batch == null || batch.done.isCompleted) return;
    if (!_isCurrent(batch)) {
      cancel();
      return;
    }
    if (DataMaintenance.busy) {
      if (!_waitingForMaintenance) {
        _waitingForMaintenance = true;
        unawaited(
            DataMaintenance.run(() {}, operationName: 'follow-update-wait')
                .then((_) {
          _waitingForMaintenance = false;
          _pump();
        }));
      }
      return;
    }
    while (_inFlight < concurrency && batch.pending.isNotEmpty) {
      final key = batch.pending.removeFirst();
      _inFlight++;
      batch.active++;
      unawaited(_check(batch, key));
    }
    if (batch.pending.isEmpty && batch.active == 0 && !batch.done.isCompleted) {
      batch.done.complete();
    }
  }

  Future<void> _check(_FollowCheckBatch batch, WorkKey key) async {
    try {
      Res<FollowUpdateSnapshot> result;
      try {
        result = await _load(key);
      } catch (error) {
        result = Res.error(error is FormatException
            ? '来源返回的作品或章节数据不完整，暂时无法判断更新'
            : safeNetworkError(error));
      }
      if (!_isCurrent(batch)) return;
      final error = result.error
          ? (result.errorMessage?.trim().isNotEmpty == true
              ? result.errorMessage!
              : '检查失败，请稍后重试')
          : null;
      final saved = await batch.store.applyFollowUpdateCheck(batch.scope, key,
          snapshot: result.error ? null : result.data,
          error: error,
          isCurrent: () => _isCurrent(batch));
      if (saved && _isCurrent(batch)) {
        batch.completed++;
        final record = batch.store.followUpdateRecord(key);
        if (record?.problem != null) batch.errors[key] = record!.problem!;
      }
    } catch (error) {
      if (_isCurrent(batch)) {
        batch.completed++;
        batch.errors[key] = error is FormatException
            ? '检查数据无效，原记录已保留'
            : '检查结果保存失败，原记录已保留：${safeNetworkError(error)}';
      }
    } finally {
      // A cancelled network future still occupies its slot until it settles.
      _inFlight--;
      batch.active--;
      _pump();
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    cancel();
    _disposed = true;
    super.dispose();
  }
}

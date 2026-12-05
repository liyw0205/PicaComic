import 'dart:async';
import 'dart:io';

import '../tools/history_widget_platform.dart';
import 'data_maintenance.dart';
import 'history.dart';
import 'history_widget.dart';
import 'history_widget_thumbnails.dart';
import 'log.dart';

class HistoryWidgetUpdater {
  HistoryWidgetUpdater({
    HistoryManager? history,
    HistoryWidgetPlatform? platform,
    Future<File?> Function(History)? findCover,
    Future<void> Function(File, String)? writeText,
    void Function(Object, StackTrace)? onError,
    this.refreshDelay = const Duration(milliseconds: 250),
  })  : _history = history ?? HistoryManager(),
        _platform = platform ?? HistoryWidgetPlatform(),
        _findCover = findCover ?? HistoryWidgetCoverResolver().resolve,
        _writeText = writeText,
        _onError = onError ?? _logError;

  final HistoryManager _history;
  final HistoryWidgetPlatform _platform;
  final Future<File?> Function(History) _findCover;
  final Future<void> Function(File, String)? _writeText;
  final void Function(Object, StackTrace) _onError;
  final Duration refreshDelay;
  HistoryWidgetStore? _store;
  HistoryWidgetThumbnails? _thumbnails;
  Future<void>? _starting;
  Timer? _timer;
  bool _started = false;
  bool _closed = false;
  int _revision = 0;

  static void _logError(Object error, StackTrace stack) => LogManager.addLog(
      LogLevel.warning,
      'History widget',
      'Refresh failed: ${error.runtimeType}');

  Future<void> start() {
    if (_closed || !_platform.supported) return Future.value();
    final running = _starting;
    if (running != null) return running;
    if (_started) return Future.value();
    final future = _start();
    _starting = future;
    future.then((_) => _starting = null);
    return future;
  }

  Future<void> _start() async {
    try {
      final directory = await _platform.directory();
      if (_closed || directory == null) return;
      _thumbnails = HistoryWidgetThumbnails(directory);
      _store = HistoryWidgetStore(directory,
          writeText: _writeText, afterRefresh: _afterRefresh);
      _started = true;
      HistoryManager.readingChanges.addListener(requestRefresh);
      await refreshNow();
    } catch (error, stack) {
      _onError(error, stack);
    }
  }

  void requestRefresh() {
    if (_closed || !_platform.supported) return;
    if (!_started) {
      unawaited(start());
      return;
    }
    _revision++;
    _store!.invalidate();
    _timer ??= Timer(refreshDelay, () {
      _timer = null;
      unawaited(refreshNow());
    });
  }

  Future<void> refreshNow() async {
    if (_closed || !_platform.supported) return;
    if (!_started) {
      await start();
      return;
    }
    _timer?.cancel();
    _timer = null;
    final revision = ++_revision;
    try {
      await _store!.refresh(() => _build(revision));
    } on _WidgetRefreshCancelled {
      // A newer history change owns the next publication.
    } catch (error, stack) {
      _onError(error, stack);
    }
  }

  void _check(int revision) {
    if (_closed || revision != _revision) {
      throw const _WidgetRefreshCancelled();
    }
  }

  Future<HistoryWidgetSnapshot?> _committed() async {
    try {
      return await _store!.read();
    } on FormatException catch (error, stack) {
      // A corrupt derived cache can be rebuilt; it is not the history database.
      _onError(error, stack);
      return null;
    }
  }

  Future<HistoryWidgetSnapshot> _build(int revision) async {
    if (!DataMaintenance.ownsScope) await DataMaintenance.waitForIdle();
    _check(revision);
    if (!_history.isOpen) throw StateError('History database is unavailable');
    final histories = _history.getPage(
        limit: HistoryWidgetSnapshot.maxEntries, browsing: false);
    final entries = histories.map(HistoryWidgetEntry.fromHistory).toList();
    await _thumbnails!.prune(await _committed());
    _check(revision);
    final result = <HistoryWidgetEntry>[];
    for (var i = 0; i < entries.length; i++) {
      String? thumbnail;
      try {
        final file = await _findCover(histories[i]);
        _check(revision);
        if (file != null) thumbnail = await _thumbnails!.create(file);
      } catch (error, stack) {
        _check(revision);
        _onError(error, stack);
      }
      _check(revision);
      result.add(HistoryWidgetEntry.fromMap(
          {...entries[i].toMap(), 'thumbnail': thumbnail}));
    }
    return HistoryWidgetSnapshot(updatedAt: DateTime.now(), entries: result);
  }

  Future<void> _afterRefresh(bool wroteSnapshot) async {
    await _thumbnails!.prune(await _committed());
    if (!_closed && wroteSnapshot && !await _platform.refresh()) {
      throw StateError('History widget publication failed');
    }
  }

  Future<void> close() async {
    _closed = true;
    _revision++;
    _timer?.cancel();
    _timer = null;
    if (_started) HistoryManager.readingChanges.removeListener(requestRefresh);
    await _starting;
    await _store?.close();
  }
}

class _WidgetRefreshCancelled implements Exception {
  const _WidgetRefreshCancelled();
}

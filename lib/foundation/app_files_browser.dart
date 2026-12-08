import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_files.dart';

typedef AppFilesSessionFactory = AppFilesSession Function(
    AppFileLocation location, String query);

/// A rolling page window. Restarting creates a fresh directory snapshot.
class AppFilesBrowser extends ChangeNotifier {
  AppFilesBrowser({AppFilesSessionFactory? sessionFactory})
      : _sessionFactory = sessionFactory ??
            ((location, query) => AppFilesSession(location, query: query));

  static const retainedPages = 8;
  final AppFilesSessionFactory _sessionFactory;
  final _pages = <AppFilesPage>[];
  AppFilesSession? _session;
  AppFileUsageTask? _usageTask;
  AppFileLocation? location, requestedLocation;
  String query = '', requestedQuery = '';
  AppFilesFailure? failure;
  AppFileUsage? usage;
  bool loading = false, paused = false, measuring = false;
  bool usageFailed = false;
  bool _disposed = false;
  int _generation = 0, _usageGeneration = 0, _index = 0, _firstPage = 1;

  AppFilesPage? get page => _pages.isEmpty ? null : _pages[_index];
  int get pageNumber => _firstPage + _index;
  int get cachedPages => _pages.length;
  bool get canPrevious => !loading && _index > 0;
  bool get canNext =>
      !loading &&
      !paused &&
      failure == null &&
      (_index + 1 < _pages.length || (page?.hasMore ?? false));

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _cancelUsage() {
    _usageGeneration++;
    final old = _usageTask;
    _usageTask = null;
    if (old != null) unawaited(old.cancel());
    measuring = false;
    usage = null;
    usageFailed = false;
  }

  Future<void> open(AppFileLocation target, {String query = ''}) async {
    if (_disposed) return;
    final generation = ++_generation;
    final old = _session;
    _session = null;
    if (old != null) unawaited(old.cancel());
    _cancelUsage();
    requestedLocation = target;
    requestedQuery = query;
    failure = null;
    paused = false;
    loading = true;
    _notify();
    AppFilesSession? session;
    try {
      session = _sessionFactory(target, query);
      _session = session;
      final result = await session.nextPage();
      if (_disposed || generation != _generation) return;
      location = target;
      this.query = query;
      _pages
        ..clear()
        ..add(result);
      _index = 0;
      _firstPage = 1;
    } on AppFilesCancelled {
      // Pause/switch/dispose already owns the state transition.
    } catch (error) {
      if (!_disposed && generation == _generation) {
        failure = error is AppFilesException
            ? error.failure
            : AppFilesFailure.unavailable;
        if (session != null) await session.cancel();
      }
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> refresh() async {
    final target = requestedLocation ?? location;
    if (target != null) await open(target, query: requestedQuery);
  }

  void previous() {
    if (!canPrevious || _disposed) return;
    _index--;
    _notify();
  }

  Future<void> next() async {
    if (!canNext || _disposed) return;
    if (_index + 1 < _pages.length) {
      _index++;
      _notify();
      return;
    }
    final session = _session;
    if (session == null) return;
    final generation = _generation;
    loading = true;
    _notify();
    try {
      final result = await session.nextPage();
      if (_disposed || generation != _generation) return;
      _pages.add(result);
      if (_pages.length > retainedPages) {
        _pages.removeAt(0);
        _firstPage++;
      }
      _index = _pages.length - 1;
    } on AppFilesCancelled {
      // The last completed page remains visible.
    } catch (error) {
      if (!_disposed && generation == _generation) {
        failure = error is AppFilesException
            ? error.failure
            : AppFilesFailure.unavailable;
      }
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        _notify();
      }
    }
  }

  void pause() {
    if (_disposed) return;
    _generation++;
    final old = _session;
    _session = null;
    if (old != null) unawaited(old.cancel());
    loading = false;
    paused = true;
    _cancelUsage();
    _notify();
  }

  Future<void> measure() async {
    final target = location;
    if (_disposed || target == null || loading || measuring) return;
    _cancelUsage();
    final generation = _usageGeneration;
    final task = AppFileUsageTask(target);
    _usageTask = task;
    measuring = true;
    _notify();
    try {
      final result = await task.run(onProgress: (value) {
        if (_disposed || generation != _usageGeneration) return;
        usage = value;
        _notify();
      });
      if (_disposed || generation != _usageGeneration) return;
      usage = result;
    } catch (_) {
      if (!_disposed && generation == _usageGeneration) {
        usageFailed = true;
      }
    } finally {
      if (!_disposed && generation == _usageGeneration) {
        _usageTask = null;
        measuring = false;
        _notify();
      }
    }
  }

  void stopMeasuring() {
    final task = _usageTask;
    if (task != null) unawaited(task.cancel());
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    final old = _session;
    if (old != null) unawaited(old.cancel());
    _cancelUsage();
    super.dispose();
  }
}

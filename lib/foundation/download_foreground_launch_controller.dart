import 'dart:async';

import '../tools/download_foreground_platform.dart';
import 'log.dart';

class DownloadForegroundLaunchController {
  DownloadForegroundLaunchController({
    required bool Function() isReady,
    required Future<bool> Function() open,
    bool Function()? takeLocal,
    DownloadForegroundLaunchPlatform? platform,
  })  : _ready = isReady,
        _open = open,
        _takeLocal = takeLocal,
        _platform = platform ?? DownloadForegroundLaunchPlatform();

  final bool Function() _ready;
  final Future<bool> Function() _open;
  final bool Function()? _takeLocal;
  final DownloadForegroundLaunchPlatform _platform;
  bool _started = false;
  bool _closed = false;
  bool _pullRequested = false;
  bool _pending = false;
  Future<void>? _task;
  Future<void>? _closing;

  void start() {
    if (_started || _closed) return;
    _started = true;
    _platform.listen(request);
    request();
  }

  void readinessChanged() => request();

  void request() {
    if (!_started || _closed) return;
    _pullRequested = true;
    _schedule();
  }

  void _schedule() {
    if (_closed || _task != null || !_ready()) return;
    final done = Completer<void>();
    _task = done.future;
    unawaited(_drain(done));
  }

  Future<void> _drain(Completer<void> done) async {
    var deferred = false;
    try {
      while (!_closed && _ready()) {
        if (_pullRequested) {
          _pullRequested = false;
          _pending = (_takeLocal?.call() ?? false) || _pending;
          try {
            if (await _platform.take()) _pending = true;
          } catch (error) {
            Log.warning(
                'Download notification', 'Bridge failed: ${error.runtimeType}');
          }
        }
        if (_closed || !_ready() || !_pending) break;
        _pending = false;
        if (!await _open()) {
          _pending = true;
          deferred = true;
          break;
        }
      }
    } catch (error) {
      _pullRequested = false;
      Log.warning(
          'Download notification', 'Launch failed: ${error.runtimeType}');
    } finally {
      _task = null;
      done.complete();
      if (!deferred && !_closed && _pullRequested) _schedule();
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _pending = false;
    _platform.stopListening();
    await _task;
  }
}

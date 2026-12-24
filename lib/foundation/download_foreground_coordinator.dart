import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;

import 'download_foreground.dart';
import 'log.dart';

class DownloadForegroundCoordinator {
  DownloadForegroundCoordinator({
    required DownloadForegroundPort port,
    required Future<void> Function(DownloadForegroundProgress) showFallback,
    required Future<void> Function() clearFallback,
    FutureOr<void> Function(int run)? onTimeout,
    void Function(Object, StackTrace)? onError,
    bool clearStaleNotification = false,
  })  : _port = port,
        _showFallback = showFallback,
        _clearFallback = clearFallback,
        _onTimeout = onTimeout,
        _onError = onError ?? _logError,
        _staleNotification = clearStaleNotification {
    _port.listenForEvents(_handleEvent);
  }

  final DownloadForegroundPort _port;
  final Future<void> Function(DownloadForegroundProgress) _showFallback;
  final Future<void> Function() _clearFallback;
  final FutureOr<void> Function(int run)? _onTimeout;
  final void Function(Object, StackTrace) _onError;
  String? _session;
  DownloadForegroundProgress? _requested;
  _DesiredForeground? _pending;
  Future<void>? _draining;
  Future<bool>? _closing;
  int _wantedRevision = 0;
  int _commandRevision = 0;
  int _run = 0;
  int? _nativeRun;
  int? _failedRun;
  bool _nativeMayOwn = false;
  bool _fallbackVisible = false;
  bool _closed = false;
  bool _staleNotification;
  bool _fallbackCancelWarningLogged = false;

  bool get nativeMayOwnNotification => _nativeMayOwn;
  Future<void> get idle => _draining ?? Future<void>.value();

  static void _logError(Object error, StackTrace stack) => LogManager.addLog(
      LogLevel.warning,
      'Download foreground',
      'Lifecycle operation failed: ${error.runtimeType}');

  void _report(Object error, StackTrace stack) {
    try {
      _onError(error, stack);
    } catch (reportError, reportStack) {
      _logError(reportError, reportStack);
    }
  }

  Future<void> request(DownloadForegroundProgress? progress) {
    if (_closed || progress == _requested) return idle;
    if (progress != null && _requested == null) _run++;
    _requested = progress;
    return _queue(progress);
  }

  Future<void> initialize() {
    if (_closed || !_staleNotification || _requested != null) return idle;
    return _queue(null);
  }

  Future<void> _open(_DesiredForeground desired) async {
    // open replaces a previous engine's session. A missing reply does not
    // prove that its notification was removed.
    _nativeMayOwn = true;
    try {
      _session = await _port.open();
      if (_session == null) {
        _failedRun = desired.run;
      } else {
        _nativeMayOwn = false;
        _nativeRun = null;
      }
    } catch (error, stack) {
      _failedRun = desired.run;
      _report(error, stack);
    }
  }

  Future<void> _queue(DownloadForegroundProgress? progress) {
    _pending = _DesiredForeground(++_wantedRevision, _run, progress);
    final running = _draining;
    if (running != null) return running;
    final completion = Completer<void>();
    _draining = completion.future;
    unawaited(() async {
      try {
        while (_pending != null) {
          final desired = _pending!;
          _pending = null;
          await _apply(desired);
        }
      } finally {
        _draining = null;
        completion.complete();
      }
    }());
    return completion.future;
  }

  bool _current(_DesiredForeground desired) =>
      desired.revision == _wantedRevision;

  DownloadForegroundStamp _stamp(int run) => DownloadForegroundStamp(
      session: _session!, revision: ++_commandRevision, run: run);

  Future<void> _apply(_DesiredForeground desired) async {
    final progress = desired.progress;
    if (_staleNotification && _session == null && _port.supported) {
      if (_failedRun == desired.run) return;
      await _open(desired);
      if (!_current(desired) || _session == null) return;
    }
    if (progress == null) {
      await _stopNative(force: true);
      if (_current(desired) && !_nativeMayOwn) {
        if (_staleNotification) _fallbackVisible = true;
        if (await _cancelFallback()) _staleNotification = false;
      }
      return;
    }
    if (!_port.supported || _failedRun == desired.run) {
      await _fallback(desired);
      return;
    }
    if (_session == null) {
      await _open(desired);
      if (!_current(desired)) return;
      if (_session == null) {
        await _fallback(desired);
        return;
      }
    }
    if (_nativeMayOwn && _nativeRun != desired.run) {
      if (!await _stopNative()) return;
      if (!_current(desired)) return;
    }
    // Cancel a fallback before promotion. Cancelling the shared ID after
    // startForeground would remove the system-required foreground notification.
    if (_staleNotification) _fallbackVisible = true;
    if (!await _cancelFallback() || !_current(desired)) return;
    _staleNotification = false;
    final update = _nativeMayOwn && _nativeRun == desired.run;
    _nativeMayOwn = true;
    _nativeRun = desired.run;
    bool accepted;
    try {
      final stamp = _stamp(desired.run);
      accepted = update
          ? await _port.update(stamp, progress)
          : await _port.start(stamp, progress);
    } catch (error, stack) {
      accepted = false;
      _report(error, stack);
    }
    if (!_current(desired)) return;
    if (accepted) return;
    _failedRun = desired.run;
    await _fallback(desired);
  }

  Future<bool> _stopNative({bool force = false}) async {
    if (_session == null) return !_nativeMayOwn;
    if (!_nativeMayOwn && !force) return true;
    try {
      if (await _port.stop(_stamp(_nativeRun ?? _run))) {
        _nativeMayOwn = false;
        _nativeRun = null;
        return true;
      }
      _report(StateError('Download foreground stop was not confirmed'),
          StackTrace.current);
    } catch (error, stack) {
      _report(error, stack);
    }
    return !_nativeMayOwn;
  }

  Future<void> _fallback(_DesiredForeground desired) async {
    // An exception or timeout can hide a successful native promotion. Only a
    // confirmed stop makes it safe for the local plugin to reuse ID 72382.
    if (!await _stopNative() || !_current(desired)) return;
    _fallbackVisible = true;
    try {
      await _showFallback(desired.progress!);
    } catch (error, stack) {
      _report(error, stack);
    }
  }

  Future<bool> _cancelFallback() async {
    if (!_fallbackVisible) return true;
    try {
      await _clearFallback();
      _fallbackVisible = false;
      return true;
    } on PlatformException catch (error) {
      // Local notification plugin cancellation is best-effort. Retrying a
      // PlatformException on every state transition loops forever and blocks
      // native promotion, so treat it as cleared and warn once concisely.
      _fallbackVisible = false;
      if (!_fallbackCancelWarningLogged) {
        _fallbackCancelWarningLogged = true;
        LogManager.addLog(
          LogLevel.warning,
          'Download foreground',
          'Fallback cancel failed: PlatformException(${error.code}); state reset',
        );
      }
      return true;
    } catch (error, stack) {
      _report(error, stack);
      return false;
    }
  }

  void _handleEvent(DownloadForegroundEvent event) {
    if (_closed ||
        _requested == null ||
        !_nativeMayOwn ||
        event.session != _session ||
        event.run != _run ||
        event.run != _nativeRun) {
      return;
    }
    _nativeMayOwn = false;
    _nativeRun = null;
    if (event.reason == DownloadForegroundEventReason.timeout) {
      _requested = null;
      unawaited(_queue(null));
      final onTimeout = _onTimeout;
      if (onTimeout != null) {
        // Queue pause may itself await this coordinator. Do not await the
        // callback from inside the notification drain and create a cycle.
        unawaited(Future<void>.sync(() => onTimeout(event.run)).catchError(
            (Object error, StackTrace stack) => _report(error, stack)));
      }
    } else {
      _failedRun = event.run;
      unawaited(_queue(_requested));
    }
  }

  Future<bool> close() => _closing ??= _close();

  Future<bool> _close() async {
    _closed = true;
    _requested = null;
    _port.stopListeningForEvents();
    await _queue(null);
    return !_nativeMayOwn && !_fallbackVisible;
  }
}

class _DesiredForeground {
  const _DesiredForeground(this.revision, this.run, this.progress);

  final int revision;
  final int run;
  final DownloadForegroundProgress? progress;
}

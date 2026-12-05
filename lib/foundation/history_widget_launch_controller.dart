import 'dart:async';

import '../tools/history_widget_platform.dart';
import 'history_widget_launch.dart';
import 'log.dart';

class HistoryWidgetLaunchWork {
  HistoryWidgetLaunchWork._(this.launch, this._current, this._settle);

  final HistoryWidgetLaunch launch;
  final bool Function() _current;
  final Future<void> Function() _settle;

  bool get isCurrent => _current();

  Future<bool> checkCurrent() async {
    await _settle();
    return isCurrent;
  }
}

/// Native owns the latest untaken click; Dart owns at most one active and one waiting click.
class HistoryWidgetLaunchController {
  HistoryWidgetLaunchController({
    required bool Function() isReady,
    required Future<void> Function(HistoryWidgetLaunchWork) open,
    bool Function()? isAllowed,
    HistoryWidgetPlatform? platform,
  })  : _ready = isReady,
        _allowed = isAllowed ?? isReady,
        _open = open,
        _platform = platform ?? HistoryWidgetPlatform();

  final HistoryWidgetPlatform _platform;
  final bool Function() _ready;
  final bool Function() _allowed;
  final Future<void> Function(HistoryWidgetLaunchWork) _open;
  bool _started = false;
  bool _closed = false;
  bool _pullRequested = false;
  Future<void>? _pullTask;
  Future<void>? _runTask;
  HistoryWidgetLaunch? _pending;
  HistoryWidgetLaunch? _active;
  String? _session;
  int _sequence = 0;
  int _generation = 0;

  bool get _canPull => _ready() || _active != null && _allowed();

  void start() {
    if (_started || _closed || !_platform.supported) return;
    _started = true;
    _platform.listenForLaunches(request);
    request();
  }

  void readinessChanged() {
    if (_closed || !_started) return;
    if (!_allowed()) {
      _generation++;
      _pending ??= _active;
    }
    request();
  }

  void request() {
    if (_closed || !_started) return;
    _pullRequested = true;
    if (_pullTask == null && _canPull) {
      final done = Completer<void>();
      _pullTask = done.future;
      unawaited(_pull(done));
    }
  }

  Future<void> _pull(Completer<void> done) async {
    try {
      while (!_closed && _pullRequested && _canPull) {
        _pullRequested = false;
        final launch = await _platform.takeLaunch();
        if (_closed || launch == null) continue;
        // A live native bridge cannot change process session without a new Dart owner.
        if ((_session != null && launch.sessionId != _session) ||
            launch.sequence <= _sequence) {
          continue;
        }
        _session = launch.sessionId;
        _sequence = launch.sequence;
        _generation++;
        _pending = launch;
      }
    } catch (error) {
      _pullRequested = false;
      Log.warning(
          'HistoryWidget', 'Launch bridge failed: ${error.runtimeType}');
    } finally {
      _pullTask = null;
      done.complete();
      _run();
    }
  }

  Future<void> _settlePulls() async {
    if (_pullRequested) request();
    while (_pullTask != null) {
      await _pullTask;
    }
  }

  void _run() {
    if (_closed ||
        _runTask != null ||
        _pullTask != null ||
        !_ready() ||
        _pending == null) {
      return;
    }
    final launch = _pending!;
    _pending = null;
    _active = launch;
    final generation = _generation;
    final work = HistoryWidgetLaunchWork._(
      launch,
      () => !_closed && generation == _generation && _allowed(),
      _settlePulls,
    );
    final done = Completer<void>();
    _runTask = done.future;
    unawaited(_execute(work, done));
  }

  Future<void> _execute(
      HistoryWidgetLaunchWork work, Completer<void> done) async {
    try {
      await _open(work);
    } catch (error) {
      Log.warning('HistoryWidget', 'Launch failed: ${error.runtimeType}');
    } finally {
      _active = null;
      _runTask = null;
      done.complete();
      if (!_closed) {
        if (_pullRequested) request();
        _run();
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _generation++;
    _pending = null;
    _platform.stopListeningForLaunches();
    await Future.wait([
      if (_pullTask != null) _pullTask!,
      if (_runTask != null) _runTask!,
    ]);
  }
}

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/foundation/download_foreground_coordinator.dart';

const _session = 'bb1fbbbd-3461-466c-b1af-696cc9024f64';

DownloadForegroundProgress _progress([int completed = 0]) =>
    DownloadForegroundProgress(
        completed: completed,
        total: 2000,
        title: 'Downloading',
        content: 'Tasks');

class _Call {
  _Call(this.method, this.stamp, [this.progress]);
  final String method;
  final DownloadForegroundStamp stamp;
  final DownloadForegroundProgress? progress;
}

class _Port implements DownloadForegroundPort {
  @override
  bool supported = true;
  int opens = 0;
  Future<String?> Function()? onOpen;
  Future<bool> Function(_Call)? onControl;
  final calls = <_Call>[];
  void Function(DownloadForegroundEvent)? listener;

  @override
  Future<String?> open() async {
    opens++;
    return onOpen == null ? _session : await onOpen!();
  }

  Future<bool> _control(String method, DownloadForegroundStamp stamp,
      [DownloadForegroundProgress? progress]) async {
    final call = _Call(method, stamp, progress);
    calls.add(call);
    return onControl == null ? true : await onControl!(call);
  }

  @override
  Future<bool> start(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _control('start', stamp, progress);
  @override
  Future<bool> update(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _control('update', stamp, progress);
  @override
  Future<bool> stop(DownloadForegroundStamp stamp) => _control('stop', stamp);
  @override
  void listenForEvents(void Function(DownloadForegroundEvent) onEvent) =>
      listener = onEvent;
  @override
  void stopListeningForEvents() => listener = null;

  void emit(int run, DownloadForegroundEventReason reason,
          {String session = _session}) =>
      listener?.call(
          DownloadForegroundEvent(session: session, run: run, reason: reason));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('typed protocol', () {
    test('progress round trips and has value identity', () {
      final progress = _progress(3);
      expect(DownloadForegroundProgress.fromMap(progress.toMap()), progress);
      expect(DownloadForegroundProgress.fromMap(progress.toMap()).hashCode,
          progress.hashCode);
      expect(progress, isNot(_progress(4)));
      expect(progress.toMap().keys, ['completed', 'total', 'title', 'content']);
    });

    test('preparation can have unknown total without losing restored progress',
        () {
      final value = DownloadForegroundProgress(
          completed: 10, total: 0, title: 'Preparing', content: '');
      expect(value.completed, 10);
      expect(value.total, 0);
    });

    test('counters, schema, UTF-8 budgets and control characters are bounded',
        () {
      final valid = _progress().toMap();
      for (final change in <Map<String, dynamic>>[
        {'completed': -1},
        {'completed': 1.0},
        {'completed': 2001},
        {'total': -1},
        {'total': 0x80000000},
        {'title': ''},
        {'title': ' '},
        {'title': 'x\n'},
        {'title': List.filled(129, '\u00e9').join()},
        {'content': List.filled(1025, 'x').join()},
        {'content': 'x\u007f'},
        {'content': null},
        {'cookie': 'must not enter native code'},
      ]) {
        expect(() => DownloadForegroundProgress.fromMap({...valid, ...change}),
            throwsFormatException);
      }
      expect(
          () => DownloadForegroundProgress.fromMap({}), throwsFormatException);
      expect(
          DownloadForegroundProgress(
              completed: 0,
              total: 0,
              title: List.filled(128, '\u00e9').join(),
              content: List.filled(1024, 'a').join()),
          isA<DownloadForegroundProgress>());
    });

    test(
        'session, command revision and run distinguish stopped and active work',
        () {
      expect(
          DownloadForegroundStamp(session: _session, revision: 1, run: 0)
              .toMap(),
          {'session': _session, 'revision': 1, 'run': 0});
      for (final session in ['', '../path', _session.toUpperCase()]) {
        expect(
            () =>
                DownloadForegroundStamp(session: session, revision: 1, run: 1),
            throwsFormatException);
      }
      for (final revision in [0, -1, 0x20000000000000]) {
        expect(
            () => DownloadForegroundStamp(
                session: _session, revision: revision, run: 1),
            throwsFormatException);
      }
      expect(
          () =>
              DownloadForegroundStamp(session: _session, revision: 1, run: -1),
          throwsFormatException);
    });

    test('events validate reason and positive run without accepting extra data',
        () {
      final event = DownloadForegroundEvent.fromMap(
          {'session': _session, 'run': 1, 'reason': 'timeout'});
      expect(event.reason, DownloadForegroundEventReason.timeout);
      for (final value in <Map<String, dynamic>>[
        {'session': _session, 'run': 0, 'reason': 'timeout'},
        {'session': _session, 'run': 1.0, 'reason': 'timeout'},
        {'session': _session, 'run': 1, 'reason': 'other'},
        {'session': _session, 'run': 1, 'reason': 'timeout', 'url': 'external'},
      ]) {
        expect(() => DownloadForegroundEvent.fromMap(value),
            throwsFormatException);
      }
    });
  });

  group('coordinator', () {
    late _Port port;
    late DownloadForegroundCoordinator coordinator;
    late List<DownloadForegroundProgress?> fallback;
    late List<Object> failures;
    late List<int> timedOut;
    Future<void> Function(DownloadForegroundProgress)? onShow;
    Future<void> Function()? onClear;
    FutureOr<void> Function(int)? onTimeout;
    void Function(Object, StackTrace)? onError;

    setUp(() {
      port = _Port();
      fallback = [];
      failures = [];
      timedOut = [];
      onShow = null;
      onClear = null;
      onTimeout = null;
      onError = null;
      coordinator = DownloadForegroundCoordinator(
        port: port,
        showFallback: (progress) async {
          fallback.add(progress);
          await onShow?.call(progress);
        },
        clearFallback: () async {
          fallback.add(null);
          await onClear?.call();
        },
        onTimeout: (run) {
          timedOut.add(run);
          return onTimeout?.call(run);
        },
        onError: (error, stack) {
          failures.add(error);
          onError?.call(error, stack);
        },
      );
    });
    tearDown(() => coordinator.close());

    List<String> methods() => port.calls.map((call) => call.method).toList();
    Future<void> flush() => Future<void>.delayed(Duration.zero);

    test(
        'idle and duplicate requests do not start work or repeat notifications',
        () async {
      await coordinator.request(null);
      expect(port.opens, 0);
      await coordinator.request(_progress());
      await coordinator.request(_progress());
      expect(methods(), ['start']);
      expect(coordinator.nativeMayOwnNotification, isTrue);
      expect(fallback, isEmpty);
    });

    test('unsupported platform uses the original notification and clears it',
        () async {
      port.supported = false;
      await coordinator.request(_progress(1));
      await coordinator.request(_progress(2));
      await coordinator.request(null);
      expect(port.opens, 0);
      expect(port.calls, isEmpty);
      expect(fallback, [_progress(1), _progress(2), null]);
      expect(await coordinator.close(), isTrue);
    });

    test('successful native start updates and stops under one session',
        () async {
      await coordinator.request(_progress());
      await coordinator.request(_progress(2));
      await coordinator.request(null);
      expect(port.opens, 1);
      expect(methods(), ['start', 'update', 'stop']);
      expect(port.calls.map((call) => call.stamp.revision), [1, 2, 3]);
      expect(port.calls.map((call) => call.stamp.run), [1, 1, 1]);
      expect(coordinator.nativeMayOwnNotification, isFalse);
      expect(fallback, isEmpty);
    });

    test('pause during open does not send a late native start', () async {
      final gate = Completer<String?>();
      port.onOpen = () => gate.future;
      final started = coordinator.request(_progress());
      await flush();
      final stopped = coordinator.request(null);
      expect(identical(started, stopped), isTrue);
      gate.complete(_session);
      await stopped;
      expect(methods(), ['stop']);
      expect(fallback, isEmpty);
    });

    test('1000 updates keep only one running and one latest operation',
        () async {
      final gate = Completer<bool>();
      port.onControl =
          (call) async => call.method == 'start' ? await gate.future : true;
      final started = coordinator.request(_progress());
      await flush();
      for (var i = 1; i <= 1000; i++) {
        expect(identical(coordinator.request(_progress(i)), started), isTrue);
      }
      expect(methods(), ['start']);
      gate.complete(true);
      await started;
      expect(methods(), ['start', 'update']);
      expect(port.calls.last.progress, _progress(1000));
      expect(fallback, isEmpty);
    });

    test('late start success after pause is stopped without a fallback',
        () async {
      final gate = Completer<bool>();
      port.onControl =
          (call) async => call.method == 'start' ? await gate.future : true;
      final started = coordinator.request(_progress());
      await flush();
      coordinator.request(null);
      gate.complete(true);
      await started;
      expect(methods(), ['start', 'stop']);
      expect(coordinator.nativeMayOwnNotification, isFalse);
      expect(fallback, isEmpty);
    });

    test('quick pause and resume uses a new run and stops the old one first',
        () async {
      final gate = Completer<bool>();
      port.onControl = (call) async =>
          call.method == 'start' && call.stamp.run == 1
              ? await gate.future
              : true;
      final started = coordinator.request(_progress());
      await flush();
      coordinator.request(null);
      coordinator.request(_progress(9));
      gate.complete(true);
      await started;
      expect(methods(), ['start', 'stop', 'start']);
      expect(port.calls.map((call) => call.stamp.run), [1, 1, 2]);
      expect(port.calls.map((call) => call.stamp.revision), [1, 2, 3]);
      expect(port.calls.last.progress, _progress(9));
    });

    test('open failure remains isolated per run and explicit resume can retry',
        () async {
      port.onOpen = () async => throw StateError('unavailable');
      await coordinator.request(_progress());
      await coordinator.request(_progress(1));
      expect(port.opens, 1);
      expect(fallback, isEmpty);
      await coordinator.request(null);
      port.onOpen = null;
      await coordinator.request(_progress(2));
      expect(port.opens, 2);
      expect(methods(), ['start']);
      expect(port.calls.single.stamp.run, 2);
      expect(fallback, isEmpty);
    });

    test(
        'unconfirmed session replacement cannot overwrite a previous native owner',
        () async {
      port.onOpen = () async => null;
      await coordinator.request(_progress());
      expect(fallback, isEmpty);
      expect(await coordinator.close(), isFalse);
    });

    test(
        'lost session replacement acknowledgement cannot clear a previous notification',
        () async {
      port.onOpen = () async => throw TimeoutException('open reply lost');
      await coordinator.request(_progress());
      await coordinator.request(null);
      expect(fallback, isEmpty);
      expect(coordinator.nativeMayOwnNotification, isTrue);
    });

    test('native denial confirms stop before any fallback owns the shared ID',
        () async {
      port.onControl = (call) async => call.method != 'start';
      onShow = (_) async {
        expect(methods().last, 'stop');
        expect(coordinator.nativeMayOwnNotification, isFalse);
      };
      await coordinator.request(_progress());
      await coordinator.request(_progress(1));
      expect(methods(), ['start', 'stop']);
      expect(fallback, [_progress(), _progress(1)]);
    });

    test('unknown native result cannot be covered by an unconfirmed stop',
        () async {
      port.onControl = (call) async {
        if (call.method == 'start') throw TimeoutException('reply lost');
        return false;
      };
      await coordinator.request(_progress());
      expect(methods(), ['start', 'stop']);
      expect(coordinator.nativeMayOwnNotification, isTrue);
      expect(fallback, isEmpty);
      expect(await coordinator.close(), isFalse);
      expect(fallback, isEmpty);
      expect(failures, isNotEmpty);
    });

    test('update rejection stops native service and uses fallback for this run',
        () async {
      port.onControl = (call) async => call.method != 'update';
      await coordinator.request(_progress());
      await coordinator.request(_progress(1));
      await coordinator.request(_progress(2));
      expect(methods(), ['start', 'update', 'stop']);
      expect(fallback, [_progress(1), _progress(2)]);
    });

    test('slow fallback cannot resurrect a notification after pause', () async {
      port.supported = false;
      final gate = Completer<void>();
      onShow = (_) => gate.future;
      final started = coordinator.request(_progress());
      await flush();
      coordinator.request(null);
      expect(fallback, [_progress()]);
      gate.complete();
      await started;
      expect(fallback, [_progress(), null]);
    });

    test('fallback cleanup completes before a later native promotion',
        () async {
      port.supported = false;
      await coordinator.request(_progress());
      final gate = Completer<void>();
      onClear = () => gate.future;
      final stopped = coordinator.request(null);
      await flush();
      port.supported = true;
      coordinator.request(_progress(2));
      expect(port.calls, isEmpty);
      gate.complete();
      await stopped;
      expect(methods(), ['start']);
      expect(fallback, [_progress(), null]);
      expect(port.calls.single.stamp.run, 2);
    });

    test(
        'plugin PlatformException during fallback cleanup resets fallback state',
        () async {
      port.supported = false;
      await coordinator.request(_progress());
      var clearAttempts = 0;
      onClear = () async {
        clearAttempts++;
        throw PlatformException(code: 'cancel_failed');
      };
      await coordinator.request(null);
      expect(clearAttempts, 1);
      // Later requests do not loop on a poisoned _fallbackVisible flag.
      await coordinator.request(_progress(1));
      await coordinator.request(null);
      expect(clearAttempts, 2);
      onClear = null;
      port.supported = true;
      await coordinator.request(_progress(2));
      expect(methods(), ['start']);
      expect(coordinator.nativeMayOwnNotification, isTrue);
      expect(await coordinator.close(), isTrue);
    });

    test('failed fallback cancellation prevents native promotion', () async {
      port.supported = false;
      await coordinator.request(_progress());
      onClear = () async => throw StateError('plugin cleanup failed');
      await coordinator.request(null);
      port.supported = true;
      await coordinator.request(_progress(1));
      expect(port.calls, isEmpty);
      expect(await coordinator.close(), isFalse);
      expect(failures, isNotEmpty);
    });

    test('timeout pauses one run, without awaiting a cyclic queue callback',
        () async {
      await coordinator.request(_progress());
      onTimeout = (_) async {
        await coordinator.idle;
      };
      port.emit(1, DownloadForegroundEventReason.timeout);
      port.emit(1, DownloadForegroundEventReason.timeout);
      await coordinator.idle;
      await flush();
      expect(timedOut, [1]);
      expect(methods(), ['start', 'stop']);
      expect(fallback, isEmpty);
      await coordinator.request(_progress(2));
      port.emit(1, DownloadForegroundEventReason.timeout);
      await coordinator.idle;
      expect(timedOut, [1]);
      expect(port.calls.last.stamp.run, 2);
      expect(coordinator.nativeMayOwnNotification, isTrue);
    });

    test('timeout during a pending progress update still belongs to this run',
        () async {
      await coordinator.request(_progress());
      final gate = Completer<bool>();
      port.onControl =
          (call) async => call.method == 'update' ? await gate.future : true;
      final updating = coordinator.request(_progress(1));
      await flush();
      coordinator.request(_progress(2));
      port.emit(1, DownloadForegroundEventReason.timeout);
      gate.complete(true);
      await updating;
      expect(timedOut, [1]);
      expect(methods(), ['start', 'update', 'stop']);
      expect(coordinator.nativeMayOwnNotification, isFalse);
    });

    test('stopped event falls back without pausing or restarting the run',
        () async {
      await coordinator.request(_progress());
      port.emit(1, DownloadForegroundEventReason.stopped);
      await coordinator.idle;
      expect(methods(), ['start']);
      expect(fallback, [_progress()]);
      expect(timedOut, isEmpty);
    });

    test('late timeout cannot pause a run already owned by the fallback',
        () async {
      await coordinator.request(_progress());
      port.emit(1, DownloadForegroundEventReason.stopped);
      await coordinator.idle;
      port.emit(1, DownloadForegroundEventReason.timeout);
      await coordinator.idle;
      expect(timedOut, isEmpty);
      expect(fallback, [_progress()]);
      await coordinator.request(_progress(1));
      expect(methods(), ['start']);
      expect(fallback.last, _progress(1));
    });

    test('events from another session or future run cannot control the queue',
        () async {
      await coordinator.request(_progress());
      port.emit(2, DownloadForegroundEventReason.timeout);
      port.emit(1, DownloadForegroundEventReason.timeout,
          session: 'bb1fbbbd-3461-466c-b1af-696cc9024f65');
      await coordinator.idle;
      expect(methods(), ['start']);
      expect(timedOut, isEmpty);
    });

    test('close waits for late startup, stops once and detaches callbacks',
        () async {
      final gate = Completer<bool>();
      port.onControl =
          (call) async => call.method == 'start' ? await gate.future : true;
      coordinator.request(_progress());
      await flush();
      final close = coordinator.close();
      expect(identical(close, coordinator.close()), isTrue);
      var closed = false;
      close.then((_) => closed = true);
      await flush();
      expect(closed, isFalse);
      expect(port.listener, isNull);
      gate.complete(true);
      expect(await close, isTrue);
      await coordinator.request(_progress(1));
      expect(methods(), ['start', 'stop']);
      expect(fallback, isEmpty);
    });

    test('fallback errors stay observable and cleanup remains possible',
        () async {
      port.supported = false;
      onShow = (_) async => throw StateError('plugin show failed');
      await coordinator.request(_progress());
      expect(failures.length, 1);
      expect(await coordinator.close(), isTrue);
      expect(fallback, [_progress(), null]);
    });

    test('throwing diagnostics cannot interrupt fallback and cleanup',
        () async {
      port.onControl = (call) async {
        if (call.method == 'start') throw StateError('native start failed');
        return true;
      };
      onError = (_, __) => throw StateError('diagnostic callback failed');
      await coordinator.request(_progress());
      expect(failures, hasLength(1));
      expect(fallback, [_progress()]);
      expect(await coordinator.close(), isTrue);
      expect(fallback, [_progress(), null]);
    });
  });
}

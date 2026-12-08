import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:flutter_qjs/flutter_qjs.dart';
// The pinned engine exposes no bounded public pending-job pump.
// ignore: implementation_imports
import 'package:flutter_qjs/src/ffi.dart' as qjs;

import 'translation_error.dart';
import 'translation_preparation.dart';

enum ScriptFailure { script, timeout, capacity, worker }

class ScriptRuntimeError extends TranslationError {
  const ScriptRuntimeError(this.failure) : super('翻译脚本运行失败');
  final ScriptFailure failure;
}

/// The caller owns HTTP and must settle it after cancelRequests is called.
/// Completion includes native closure and the disposable worker's exit.
abstract class TranslationScriptRuntime {
  static const maxSourceBytes = 64 * 1024;
  static const maxInputBytes = 128 * 1024;
  static const maxMessageBytes = 1024 * 1024;
  static const maxOutputBytes = 512 * 1024;

  static Future<String> run(String source, Map<String, Object?> input,
      {required Future<String> Function(String) request,
      required void Function() cancelRequests,
      Duration timeout = const Duration(seconds: 90),
      TranslationScope? scope}) async {
    scope ??= TranslationScope.current ?? TranslationScope();
    scope.check();
    final encoded = jsonEncode(input);
    if (source.trim().isEmpty ||
        utf8.encode(source).length > maxSourceBytes ||
        utf8.encode(encoded).length > maxInputBytes ||
        timeout <= Duration.zero ||
        timeout > const Duration(minutes: 5)) {
      throw const ScriptRuntimeError(ScriptFailure.capacity);
    }
    return _ScriptProcess(request, cancelRequests, scope)
        .run(source, encoded, timeout);
  }
}

class _Start {
  const _Start(this.parent, this.source, this.input);
  final SendPort parent;
  final String source, input;
}

class _Call {
  const _Call(this.id, this.text);
  final int id;
  final String text;
}

class _Reply {
  const _Reply(this.id, this.text, this.failed);
  final int id;
  final String text;
  final bool failed;
}

class _Outcome {
  const _Outcome(this.text, [this.failure]);
  final String? text;
  final ScriptFailure? failure;
}

enum _Command { stop, drain, drained }

class _ScriptProcess {
  _ScriptProcess(this.request, this.cancelRequests, this.scope);
  final Future<String> Function(String) request;
  final void Function() cancelRequests;
  final TranslationScope scope;
  final _events = ReceivePort();
  final _result = Completer<_Outcome>();
  final _exited = Completer<void>();
  final _pending = <Future<void>>{};
  SendPort? _commands;
  Timer? _deadline, _exitCheck;
  bool _stopping = false, _cancelled = false, _cancelCalled = false;
  ScriptFailure? _failure;

  void _stop({bool cancelled = false, ScriptFailure? failure}) {
    _cancelled |= cancelled;
    _failure ??= failure;
    _stopping = true;
    _commands?.send(_Command.stop);
    _cancel();
  }

  void _cancel() {
    if (_cancelCalled) return;
    _cancelCalled = true;
    try {
      cancelRequests();
    } catch (_) {
      _failure = ScriptFailure.worker;
    }
  }

  Future<void> _serve(_Call call) async {
    var reply = const _Reply(0, '', true);
    try {
      if (_stopping) throw const TranslationCancelledException();
      scope.check();
      if (utf8.encode(call.text).length > 64 * 1024) {
        throw const ScriptRuntimeError(ScriptFailure.capacity);
      }
      final text = await request(call.text);
      if (utf8.encode(text).length > TranslationScriptRuntime.maxMessageBytes) {
        throw const ScriptRuntimeError(ScriptFailure.capacity);
      }
      reply = _Reply(call.id, text, false);
    } catch (_) {
      // Script errors never receive host exception text, URLs or headers.
      reply = _Reply(call.id, '', true);
    }
    _commands?.send(reply);
  }

  Future<void> _drain() async {
    _stopping = true;
    _deadline?.cancel();
    _cancel();
    await Future.wait(_pending.toList());
    _commands?.send(_Command.drained);
  }

  void _event(dynamic message) {
    if (message is SendPort) {
      _commands = message;
      if (_stopping) _commands!.send(_Command.stop);
    } else if (message is _Call) {
      final future = _serve(message);
      _pending.add(future);
      unawaited(future.whenComplete(() => _pending.remove(future)));
    } else if (message == _Command.drain) {
      unawaited(_drain());
    } else if (message is _Outcome) {
      if (!_result.isCompleted) _result.complete(message);
    } else if (message == null) {
      if (!_exited.isCompleted) _exited.complete();
      // Exit notifications and the final reply have different VM senders.
      _exitCheck = Timer(const Duration(milliseconds: 100), () {
        if (!_result.isCompleted) {
          _stop(failure: ScriptFailure.worker);
          _result.complete(const _Outcome(null, ScriptFailure.worker));
        }
      });
    } else if (message is List) {
      _failure = ScriptFailure.worker;
      _stop();
    }
  }

  Future<String> run(String source, String input, Duration timeout) async {
    void cancel() => _stop(cancelled: true);
    _events.listen(_event);
    scope.addListener(cancel);
    _deadline = Timer(timeout, () => _stop(failure: ScriptFailure.timeout));
    var spawned = false;
    try {
      await Isolate.spawn(
          _scriptWorker, _Start(_events.sendPort, source, input),
          onExit: _events.sendPort,
          onError: _events.sendPort,
          errorsAreFatal: true);
      spawned = true;
      final outcome = await _result.future;
      await _exited.future;
      await Future.wait(_pending.toList());
      if (_cancelled) throw const TranslationCancelledException();
      final failure = _failure ?? outcome.failure;
      if (failure != null) throw ScriptRuntimeError(failure);
      return outcome.text!;
    } finally {
      scope.removeListener(cancel);
      _deadline?.cancel();
      _exitCheck?.cancel();
      _cancel();
      if (spawned) await _exited.future;
      _events.close();
    }
  }
}

/// A dedicated isolate has one runtime. This is the pinned 8feae95 FFI API;
/// borrowing its handle avoids vendoring or changing the shared source engine.
class _JobPump {
  _JobPump(this.engine) : runtime = qjs.runtimeOpaques.keys.single {
    _subscription = engine.port.listen((_) => _schedule());
  }
  final FlutterQjs engine;
  final Pointer<qjs.JSRuntime> runtime;
  final failed = Completer<ScriptFailure>();
  late StreamSubscription<dynamic> _subscription;
  Timer? _next;
  bool _closed = false;

  void _schedule() {
    if (_closed || _next != null || failed.isCompleted) return;
    _next = Timer(Duration.zero, _pump);
  }

  void _pump() {
    _next = null;
    if (_closed || failed.isCompleted) return;
    final slice = Stopwatch()..start();
    for (var i = 0; i < 64; i++) {
      final status = qjs.jsExecutePendingJob(runtime);
      if (status < 0) {
        failed.complete(ScriptFailure.script);
        return;
      }
      if (status == 0) return;
      if (slice.elapsedMilliseconds >= 8) break;
    }
    _schedule();
  }

  Future<void> close() async {
    _closed = true;
    _next?.cancel();
    await _subscription.cancel();
    engine.port.close();
  }
}

Future<void> _scriptWorker(_Start start) async {
  final control = ReceivePort();
  final stop = Completer<_Outcome>();
  final drained = Completer<void>();
  final calls = <int, Completer<String>>{};
  final engine = FlutterQjs(
      timeout: 200,
      memoryLimit: 32 * 1024 * 1024,
      hostPromiseRejectionHandler: (_) {});
  _JobPump? pump;
  JSInvokable? invoke;
  var accepting = true, count = 0;
  var outcome = const _Outcome(null, ScriptFailure.script);
  control.listen((message) {
    if (message == _Command.stop) {
      if (!stop.isCompleted) stop.complete(const _Outcome(null));
    } else if (message == _Command.drained) {
      drained.complete();
    } else if (message is _Reply) {
      final call = calls.remove(message.id);
      if (call != null) {
        if (message.failed) {
          call.completeError(const ScriptRuntimeError(ScriptFailure.script));
        } else {
          call.complete(message.text);
        }
      }
    }
  });
  start.parent.send(control.sendPort);
  try {
    await Future<void>.delayed(Duration.zero);
    if (stop.isCompleted) return;
    engine.evaluate('0');
    pump = _JobPump(engine);
    final setup = engine.evaluate('''
      (host) => {
        const stringify = JSON.stringify, parse = JSON.parse;
        Object.defineProperty(globalThis, 'Network', {
          configurable: false, writable: false,
          value: Object.freeze({sendRequest: async (method, url, headers = {}, data = null) => {
            const text = stringify({method: 'http', httpMethod: method, url, headers, data});
            if (text.length > 65536) throw new Error('request-limit');
            return parse(await host(text));
          }})
        });
      }
    ''') as JSInvokable;
    try {
      setup([
        (String text) {
          if (!accepting || stop.isCompleted) {
            throw const TranslationCancelledException();
          }
          if (++count > 32 || calls.length >= 8 || text.length > 65536) {
            throw const ScriptRuntimeError(ScriptFailure.capacity);
          }
          final call = Completer<String>();
          calls[count] = call;
          start.parent.send(_Call(count, text));
          return call.future;
        }
      ]);
    } finally {
      setup.free();
    }
    // Capture builtin operations before user source runs, and never expose host.
    invoke = engine.evaluate('''
      (() => {
        const parse = JSON.parse, stringify = JSON.stringify, apply = Reflect.apply;
        const then = Promise.prototype.then, resolve = Promise.resolve.bind(Promise);
        Object.freeze(Promise.prototype);
        Object.freeze(Promise);
        return input => apply(then, apply(then, resolve(), [() => globalThis.translate(parse(input))]),
          [value => {
            const text = stringify(value);
            if (typeof text !== 'string' || text.length > 524288) throw new Error('output-limit');
            return text;
          }]);
      })()
    ''') as JSInvokable;
    engine.evaluate('${start.source}\n;void 0;');
    final result = Future<dynamic>.value(invoke([start.input]));
    invoke.free();
    invoke = null;
    outcome = await Future.any([
      result.then((text) {
        if (text is! String ||
            utf8.encode(text).length >
                TranslationScriptRuntime.maxOutputBytes) {
          return const _Outcome(null, ScriptFailure.capacity);
        }
        return _Outcome(text);
      }, onError: (Object _) => const _Outcome(null, ScriptFailure.script)),
      pump.failed.future.then((failure) => _Outcome(null, failure)),
      stop.future,
    ]);
  } catch (_) {
    outcome = const _Outcome(null, ScriptFailure.script);
  } finally {
    accepting = false;
    invoke?.free();
    await pump?.close();
    start.parent.send(_Command.drain);
    await drained.future;
    // Host promises have settled before their native resolver references free.
    await Future<void>.delayed(Duration.zero);
    try {
      engine.close();
    } catch (_) {
      outcome = const _Outcome(null, ScriptFailure.worker);
    }
    engine.port.close();
    control.close();
    start.parent.send(outcome);
  }
}

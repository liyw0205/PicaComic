import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'ocr_engine.dart';
import 'ocr_types.dart';
import 'ort.dart';

class OcrWorkerException implements Exception {
  const OcrWorkerException(this.message);
  final String message;
  @override
  String toString() => message;
}

class OcrWorkerBusyException extends OcrWorkerException {
  const OcrWorkerBusyException() : super('OCR 队列繁忙，请稍后重试');
}

/// Single native worker, with bounded admission and no automatic job retries.
class OcrWorker {
  OcrWorker({
    this.idleTimeout = const Duration(seconds: 10),
    this.maxPending = 3,
    this.startupTimeout = const Duration(seconds: 10),
    this.shutdownTimeout = const Duration(seconds: 5),
    this.entryPoint = ocrWorkerMain,
  }) {
    if (maxPending < 1 ||
        idleTimeout.isNegative ||
        startupTimeout <= Duration.zero ||
        shutdownTimeout <= Duration.zero) {
      throw ArgumentError('Invalid OCR worker limits');
    }
  }

  static final instance = OcrWorker();
  final Duration idleTimeout, startupTimeout, shutdownTimeout;
  final int maxPending;
  // Alternate isolate entries exercise worker death and transport in tests.
  final void Function(SendPort) entryPoint;
  Future<void> _tail = Future.value();
  _OcrProcess? _process;
  Timer? _idle;
  int _pending = 0;
  bool _disposed = false;

  Future<List<TextBlock>> recognize(RgbaImage image, OcrModelPaths paths,
      {String? runtimePath}) {
    if (_disposed) return Future.error(const OcrWorkerException('OCR 已关闭'));
    if (image.width < 1 ||
        image.height < 1 ||
        math.max(image.width, image.height) > 6000 ||
        image.width * image.height > 11 * 1000 * 1000 ||
        image.pixels.length != image.width * image.height * 4) {
      return Future.error(const OcrWorkerException('OCR 图片大小无效'));
    }
    if (_pending >= maxPending) {
      return Future.error(const OcrWorkerBusyException());
    }
    _idle?.cancel();
    _pending++;
    final result = _tail.then((_) async {
      try {
        if (_disposed) throw const OcrWorkerException('OCR 已关闭');
        if (_process != null && !_process!.isAlive) await _closeProcess();
        final process = _process ??= await _OcrProcess.start(
            entryPoint, startupTimeout, shutdownTimeout);
        return await process.read(image, paths, runtimePath);
      } catch (_) {
        await _closeProcess();
        rethrow;
      } finally {
        _pending--;
        if (_pending == 0 && !_disposed && _process != null) {
          _idle = Timer(idleTimeout, () => unawaited(release()));
        }
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  /// Release after already admitted work. Later work starts a fresh worker.
  Future<void> release() {
    _idle?.cancel();
    final result = _tail.then((_) => _closeProcess());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> _closeProcess() async {
    _idle?.cancel();
    _idle = null;
    final process = _process;
    _process = null;
    await process?.close();
  }

  Future<void> dispose() {
    _disposed = true;
    return release();
  }
}

class OcrWorkerRequest {
  OcrWorkerRequest(this.id, RgbaImage image, this.paths, this.runtimePath)
      : width = image.width,
        height = image.height,
        pixels = TransferableTypedData.fromList([image.pixels]);
  final int id, width, height;
  final TransferableTypedData pixels;
  final OcrModelPaths paths;
  final String? runtimePath;
}

class OcrWorkerReply {
  OcrWorkerReply(this.id, this.blocks, {this.failed = false});
  final int id;
  final List<TextBlock> blocks;
  final bool failed;
}

class _OcrProcess {
  _OcrProcess(this.shutdownTimeout);
  final Duration shutdownTimeout;
  final _events = ReceivePort();
  final _ready = Completer<SendPort>();
  final _exited = Completer<void>();
  Isolate? _isolate;
  SendPort? _commands;
  Completer<List<TextBlock>>? _reply;
  int _id = 0;
  Future<void>? _closing;
  bool _dead = false;
  bool get isAlive => !_dead && _closing == null;

  static Future<_OcrProcess> start(void Function(SendPort) entry,
      Duration timeout, Duration shutdownTimeout) async {
    final process = _OcrProcess(shutdownTimeout);
    process._events.listen(process._event);
    // Listen before spawn: a worker can fail before its Isolate handle arrives.
    final ready = process._ready.future.timeout(timeout);
    ready.ignore();
    try {
      process._isolate = await Isolate.spawn(entry, process._events.sendPort,
          onError: process._events.sendPort,
          onExit: process._events.sendPort,
          errorsAreFatal: true);
      process._commands = await ready;
      if (!process.isAlive) throw const OcrWorkerException('OCR 工作进程已退出');
      return process;
    } catch (_) {
      await process.close();
      throw const OcrWorkerException('OCR 工作进程启动失败，请重试');
    }
  }

  void _event(dynamic message) {
    if (message is SendPort) {
      if (!_ready.isCompleted) _ready.complete(message);
    } else if (message is OcrWorkerReply) {
      final reply = _reply;
      if (reply == null || message.id != _id) return;
      _reply = null;
      if (message.failed) {
        reply.completeError(const OcrWorkerException('OCR 识别失败，请重试'));
      } else {
        reply.complete(message.blocks);
      }
    } else if (message == null || message is List) {
      _dead = true;
      const error = OcrWorkerException('OCR 工作进程已退出，请重试');
      if (!_ready.isCompleted) _ready.completeError(error);
      _reply?.completeError(error);
      _reply = null;
      if (message == null && !_exited.isCompleted) _exited.complete();
    }
  }

  Future<List<TextBlock>> read(
      RgbaImage image, OcrModelPaths paths, String? runtimePath) async {
    if (!isAlive) {
      throw const OcrWorkerException('OCR 工作进程已退出，请重试');
    }
    final result = _reply = Completer<List<TextBlock>>();
    try {
      _commands!.send(OcrWorkerRequest(++_id, image, paths, runtimePath));
    } catch (_) {
      _reply = null;
      throw const OcrWorkerException('OCR 图片发送失败，请重试');
    }
    return result.future;
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    if (!_exited.isCompleted) {
      if (_commands == null || _dead) {
        _isolate?.kill(priority: Isolate.immediate);
      } else {
        _commands!.send(null);
      }
      if (_isolate != null) {
        try {
          await _exited.future.timeout(shutdownTimeout);
        } on TimeoutException {
          // close() is queued after reads: never terminate an active inference.
          _isolate!.kill(priority: Isolate.immediate);
          try {
            await _exited.future.timeout(shutdownTimeout);
          } on TimeoutException {
            // A broken exit notification must not poison later work.
          }
        }
      }
    }
    _dead = true;
    if (!_ready.isCompleted) {
      _ready.completeError(const OcrWorkerException('OCR 工作进程已关闭'));
    }
    _events.close();
  }
}

/// Native sessions belong exclusively to this isolate and close before exit.
void ocrWorkerMain(SendPort responses) {
  final commands = ReceivePort();
  OcrEngine? engine;
  List<String?>? identity;
  void close() {
    try {
      engine?.close();
    } finally {
      engine = null;
      identity = null;
      OrtRuntime.close();
    }
  }

  commands.listen((dynamic message) {
    if (message == null) {
      close();
      commands.close();
      return;
    }
    if (message is! OcrWorkerRequest) return;
    try {
      final next = [...message.paths.toList(), message.runtimePath];
      if (identity == null ||
          !Iterable<int>.generate(next.length)
              .every((i) => identity![i] == next[i])) {
        close();
        OrtRuntime.libraryPath = message.runtimePath;
        engine = OcrEngine.open(message.paths);
        identity = next;
      }
      final image = RgbaImage(message.width, message.height,
          message.pixels.materialize().asUint8List());
      responses.send(OcrWorkerReply(message.id, engine!.read(image)));
    } catch (_) {
      close();
      responses.send(OcrWorkerReply(message.id, [], failed: true));
    }
  });
  responses.send(commands.sendPort);
}

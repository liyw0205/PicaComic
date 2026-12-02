import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/ocr_engine.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';

const _paths = OcrModelPaths(
    detector: 'det.onnx', recognizer: 'rec.onnx', dictionary: 'dict.txt');
RgbaImage _image(int value) =>
    RgbaImage(1, 1, Uint8List.fromList([value, 0, 0, 255]));
Map<String, dynamic> _result(List<TextBlock> blocks) =>
    jsonDecode(blocks.single.text);

// Only the SendPort is captured, not the test's completers or other state.
void Function(SendPort) _observedEntry(SendPort observer) =>
    (responses) => _fakeWorker(responses, observer);

void _fakeEntry(SendPort responses) => _fakeWorker(responses, null);
void _fakeWorker(SendPort responses, SendPort? observer,
    {bool ignoreClose = false}) {
  final commands = ReceivePort();
  var count = 0, active = 0, peak = 0;
  commands.listen((dynamic message) async {
    if (message == null) {
      observer?.send(['closed', active]);
      if (!ignoreClose) commands.close();
      return;
    }
    final request = message as OcrWorkerRequest;
    final pixels = request.pixels.materialize().asUint8List();
    final value = pixels.first;
    final sequence = ++count;
    active++;
    if (active > peak) peak = active;
    observer?.send(['started', sequence, value]);
    if (value == 251) throw StateError('worker fatal error');
    if (value == 252) {
      commands.close();
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
    active--;
    final block = TextBlock(
        rect: const PixelRect(0, 0, 1, 1),
        lines: [],
        text: jsonEncode({
          'count': sequence,
          'input': value,
          'peak': peak,
          'detector': request.paths.detector,
          'runtime': request.runtimePath
        }),
        vertical: false,
        background: 0xffffff,
        foreground: 0);
    if (value == 253) {
      responses.send(OcrWorkerReply(request.id - 1, []));
    }
    responses.send(OcrWorkerReply(request.id, [block], failed: value == 250));
    if (value == 254) commands.close();
  });
  responses.send(commands.sendPort);
}

void _throwAtStartup(SendPort responses) => throw StateError('startup failed');
void _exitAtStartup(SendPort responses) {}
void _neverHandshake(SendPort responses) => ReceivePort().listen((_) {});
void _ignoreClose(SendPort responses) =>
    _fakeWorker(responses, null, ignoreClose: true);

void Function(SendPort) _startupEntry(SendPort observer) => (responses) async {
      final decision = ReceivePort();
      observer.send(decision.sendPort);
      final ready = await decision.first;
      decision.close();
      if (ready != true) throw StateError('startup failed');
      _fakeEntry(responses);
    };

void main() {
  OcrWorker worker(
      {void Function(SendPort) entry = _fakeEntry,
      Duration idle = const Duration(seconds: 10)}) {
    final value = OcrWorker(
        entryPoint: entry,
        idleTimeout: idle,
        startupTimeout: const Duration(milliseconds: 200),
        shutdownTimeout: const Duration(milliseconds: 200));
    addTearDown(value.dispose);
    return value;
  }

  final failed = throwsA(isA<OcrWorkerException>());

  test('concurrent callers share one worker with bounded admission', () async {
    final value = worker();
    final first = value.recognize(_image(1), _paths);
    final second = value.recognize(_image(2), _paths);
    final third = value.recognize(_image(3), _paths);
    await expectLater(value.recognize(_image(4), _paths), failed);
    final results =
        (await Future.wait([first, second, third])).map(_result).toList();
    expect(results.map((v) => v['count']), [1, 2, 3]);
    expect(results.map((v) => v['input']), [1, 2, 3]);
    expect(results.map((v) => v['peak']), everyElement(1));
    expect(_result(await value.recognize(_image(5), _paths))['count'], 4);
  });

  test('pixel transfer leaves caller buffer intact and forwards model identity',
      () async {
    final value = worker();
    final image = _image(7);
    final result =
        _result(await value.recognize(image, _paths, runtimePath: 'test.so'));
    expect(image.pixels, [7, 0, 0, 255]);
    expect(result['input'], 7);
    expect(result['detector'], 'det.onnx');
    expect(result['runtime'], 'test.so');
  });

  test('old response IDs cannot complete a later page', () async {
    final value = worker();
    await value.recognize(_image(1), _paths);
    expect(_result(await value.recognize(_image(253), _paths))['input'], 253);
  });

  test('release is a barrier after admitted pages and before later pages',
      () async {
    final value = worker();
    final first = value.recognize(_image(1), _paths);
    final second = value.recognize(_image(2), _paths);
    final released = value.release();
    final third = value.recognize(_image(3), _paths);
    expect(_result(await first)['count'], 1);
    expect(_result(await second)['count'], 2);
    await released;
    expect(_result(await third)['count'], 1);
    await value.release();
    await value.release();
    expect(_result(await value.recognize(_image(4), _paths))['count'], 1);
  });

  test('idle release closes an inactive worker and next page starts fresh',
      () async {
    final observer = ReceivePort();
    addTearDown(observer.close);
    final closed = Completer<void>();
    observer.listen((dynamic event) {
      if (event[0] == 'closed') {
        expect(event[1], 0);
        if (!closed.isCompleted) closed.complete();
      }
    });
    final value =
        worker(entry: _observedEntry(observer.sendPort), idle: Duration.zero);
    expect(_result(await value.recognize(_image(1), _paths))['count'], 1);
    await closed.future.timeout(const Duration(seconds: 2));
    expect(_result(await value.recognize(_image(2), _paths))['count'], 1);
  });

  test('ordinary OCR failure is not retried and does not poison queued work',
      () async {
    final observer = ReceivePort();
    addTearDown(observer.close);
    final attempts = <int>[];
    observer.listen((dynamic event) {
      if (event[0] == 'started') attempts.add(event[2]);
    });
    final value = worker(entry: _observedEntry(observer.sendPort));
    final first = value.recognize(_image(250), _paths);
    final second = value.recognize(_image(8), _paths);
    await expectLater(first, failed);
    expect(_result(await second)['count'], 1);
    expect(attempts, [250, 8]);
  });

  for (final mode in [251, 252]) {
    test('worker fatal error/exit $mode completes callers and rebuilds',
        () async {
      final value = worker();
      final first = value.recognize(_image(mode), _paths);
      final second = value.recognize(_image(9), _paths);
      await expectLater(first, failed);
      expect(_result(await second)['count'], 1);
    });
  }

  test('idle worker exit is noticed before dispatching the next page',
      () async {
    final value = worker();
    await value.recognize(_image(254), _paths);
    // Wait for the exit notification from the fake's closed receive port.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(_result(await value.recognize(_image(9), _paths))['count'], 1);
  });

  for (final entry in [_throwAtStartup, _exitAtStartup, _neverHandshake]) {
    test('startup error, exit or timeout has bounded cleanup: $entry',
        () async {
      final value = worker(entry: entry);
      await expectLater(
          value
              .recognize(_image(1), _paths)
              .timeout(const Duration(seconds: 2)),
          failed);
      await expectLater(
          value
              .recognize(_image(2), _paths)
              .timeout(const Duration(seconds: 2)),
          failed);
      await value.release().timeout(const Duration(seconds: 2));
    });
  }

  test('a startup failure can rebuild on the same worker instance', () async {
    final observer = ReceivePort();
    addTearDown(observer.close);
    var starts = 0;
    observer
        .listen((dynamic message) => (message as SendPort).send(++starts > 1));
    final value = worker(entry: _startupEntry(observer.sendPort));
    final first = value.recognize(_image(1), _paths);
    final second = value.recognize(_image(2), _paths);
    await expectLater(first, failed);
    expect(_result(await second)['input'], 2);
    expect(starts, 2);
  });

  test('unresponsive shutdown cannot hang release or later work', () async {
    final value = worker(entry: _ignoreClose);
    await value.recognize(_image(1), _paths);
    await value.release().timeout(const Duration(seconds: 2));
    expect(_result(await value.recognize(_image(2), _paths))['count'], 1);
  });

  test('dispose rejects queued/new work but lets active inference finish',
      () async {
    final observer = ReceivePort();
    addTearDown(observer.close);
    final started = Completer<void>();
    final closed = Completer<void>();
    observer.listen((dynamic event) {
      if (event[0] == 'started' && !started.isCompleted) started.complete();
      if (event[0] == 'closed' && !closed.isCompleted) {
        expect(event[1], 0);
        closed.complete();
      }
    });
    final value = worker(entry: _observedEntry(observer.sendPort));
    final first = value.recognize(_image(1), _paths);
    final second = value.recognize(_image(2), _paths);
    final rejected = expectLater(second, failed);
    await started.future;
    final disposed = value.dispose();
    await expectLater(value.recognize(_image(3), _paths), failed);
    expect(_result(await first)['count'], 1);
    await rejected;
    await disposed;
    await closed.future;
  });

  test('invalid dimensions fail without starting a worker', () async {
    final value = worker(entry: _throwAtStartup);
    for (final image in [
      RgbaImage(0, 0, Uint8List(0)),
      RgbaImage(6001, 1, Uint8List(6001 * 4)),
      RgbaImage(3500, 3500, Uint8List(3500 * 3500 * 4))
    ]) {
      await expectLater(
          value.recognize(image, _paths),
          throwsA(isA<OcrWorkerException>()
              .having((e) => e.message, 'message', contains('图片大小无效'))));
    }
  });

  test('invalid worker limits are rejected', () {
    expect(() => OcrWorker(maxPending: 0), throwsArgumentError);
    expect(() => OcrWorker(idleTimeout: const Duration(seconds: -1)),
        throwsArgumentError);
    expect(() => OcrWorker(startupTimeout: Duration.zero), throwsArgumentError);
    expect(
        () => OcrWorker(shutdownTimeout: Duration.zero), throwsArgumentError);
  });
}

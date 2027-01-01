import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/image_loader/image_load_backoff.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';

const List<int> _validPng = <int>[
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1f,
  0x15,
  0xc4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x06,
  0x62,
  0x4b,
  0x47,
  0x44,
  0x00,
  0xff,
  0x00,
  0xff,
  0x00,
  0xff,
  0xa0,
  0xbd,
  0xa7,
  0x93,
  0x00,
  0x00,
  0x00,
  0x09,
  0x70,
  0x48,
  0x59,
  0x73,
  0x00,
  0x00,
  0x0b,
  0x13,
  0x00,
  0x00,
  0x0b,
  0x13,
  0x01,
  0x00,
  0x9a,
  0x9c,
  0x18,
  0x00,
  0x00,
  0x00,
  0x07,
  0x74,
  0x49,
  0x4d,
  0x45,
  0x07,
  0xe6,
  0x03,
  0x10,
  0x17,
  0x07,
  0x1d,
  0x2e,
  0x5e,
  0x30,
  0x9b,
  0x00,
  0x00,
  0x00,
  0x0b,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xd7,
  0x63,
  0x60,
  0x00,
  0x02,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0xe2,
  0x26,
  0x05,
  0x9b,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
];

class _FlakyProvider extends BaseImageProvider<_FlakyProvider> {
  _FlakyProvider(this.key, this.loader);

  @override
  final String key;

  final Future<Uint8List> Function() loader;
  int loadCount = 0;

  @override
  Future<Uint8List> load(StreamController<ImageChunkEvent> chunkEvents) {
    loadCount++;
    return loader();
  }

  @override
  Future<_FlakyProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_FlakyProvider>(this);
}

Future<Object> _expectError(ImageStream stream) {
  final result = Completer<Object>();
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      info.dispose();
      if (!result.isCompleted) {
        result.completeError(StateError('expected the load to fail'));
      }
    },
    onError: (Object error, StackTrace? stackTrace) {
      if (!result.isCompleted) result.complete(error);
    },
  );
  stream.addListener(listener);
  return result.future.whenComplete(() => stream.removeListener(listener));
}

Future<void> _expectImage(ImageStream stream) {
  final result = Completer<void>();
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      info.dispose();
      if (!result.isCompleted) result.complete();
    },
    onError: (Object error, StackTrace? stackTrace) {
      if (!result.isCompleted) result.completeError(error);
    },
  );
  stream.addListener(listener);
  return result.future.whenComplete(() => stream.removeListener(listener));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime now;
  late Future<void> Function(Duration) previousDelay;

  setUp(() {
    now = DateTime(2027, 1, 1, 10);
    ImageLoadBackoff.clock = () => now;
    ImageLoadBackoff.reset();
    BaseImageProvider.clearCache();
    previousDelay = BaseImageProvider.retryDelay;
    BaseImageProvider.retryDelay = (duration) => Future<void>.value();
  });

  tearDown(() {
    ImageLoadBackoff.clock = DateTime.now;
    ImageLoadBackoff.reset();
    BaseImageProvider.retryDelay = previousDelay;
    BaseImageProvider.clearCache();
  });

  test('a failed cover is not requested again until its cooldown ends',
      () async {
    final provider =
        _FlakyProvider('https://cdn.example.test/dead.jpg', () async {
      throw Exception('connection closed before full header was received');
    });

    await _expectError(provider.resolve(ImageConfiguration.empty))
        .timeout(const Duration(seconds: 8));
    final afterFirstResolve = provider.loadCount;
    expect(afterFirstResolve, greaterThan(0));
    expect(ImageLoadBackoff.streakOf(provider.key), 1,
        reason: 'one resolve leaves one failure recorded');

    // Rebuilding the list resolves the same cover again immediately: it must
    // fail from the cooldown instead of hitting the network again.
    final second =
        await _expectError(provider.resolve(ImageConfiguration.empty))
            .timeout(const Duration(seconds: 8));
    expect(second, isA<ImageLoadCooldownException>());
    expect(provider.loadCount, afterFirstResolve,
        reason: 'a cooling-down cover must not start a new request');

    // After the cooldown the cover is tried once more.
    now = now.add(const Duration(seconds: 21));
    await _expectError(provider.resolve(ImageConfiguration.empty))
        .timeout(const Duration(seconds: 8));
    expect(provider.loadCount, greaterThan(afterFirstResolve));
  });

  test('a recovered cover clears the failure so the next load is immediate',
      () async {
    var failing = true;
    final provider =
        _FlakyProvider('https://cdn.example.test/recovers.jpg', () async {
      if (failing) throw Exception('temporary network error');
      return Uint8List.fromList(_validPng);
    });

    await _expectError(provider.resolve(ImageConfiguration.empty))
        .timeout(const Duration(seconds: 8));
    expect(ImageLoadBackoff.streakOf(provider.key), 1);

    failing = false;
    now = now.add(const Duration(seconds: 21));
    await _expectImage(provider.resolve(ImageConfiguration.empty))
        .timeout(const Duration(seconds: 8));
    expect(ImageLoadBackoff.streakOf(provider.key), 0,
        reason: 'a successful load must forget earlier failures');
  });

  test('cancellation is not remembered as a failure', () async {
    final pending = Completer<Uint8List>();
    final provider = _FlakyProvider(
        'https://cdn.example.test/cancelled.jpg', () => pending.future);

    final errors = <FlutterErrorDetails>[];
    final previousHandler = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      final stream = provider.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((info, _) => info.dispose());
      stream.addListener(listener);
      stream.removeListener(listener);
      pending.completeError(const ImageTaskCancelledException());
      await Future<void>.delayed(const Duration(milliseconds: 20));
    } finally {
      FlutterError.onError = previousHandler;
    }

    expect(ImageLoadBackoff.streakOf(provider.key), 0,
        reason: 'only real failures should cool down');
    expect(ImageLoadBackoff.entryCount, 0);
  });

  test('repeated failures back off further and stay bounded', () {
    const key = 'https://cdn.example.test/flaky.jpg';
    var expected = ImageLoadBackoff.baseDelay;
    for (var i = 1; i <= 8; i++) {
      ImageLoadBackoff.recordFailure(key);
      expect(ImageLoadBackoff.streakOf(key), i);
      final remaining = ImageLoadBackoff.remaining(key);
      expect(remaining, expected, reason: 'streak $i');
      now = now.add(expected);
      expect(ImageLoadBackoff.remaining(key), Duration.zero);
      expected = expected * 2 > ImageLoadBackoff.maxDelay
          ? ImageLoadBackoff.maxDelay
          : expected * 2;
    }
    expect(ImageLoadBackoff.remaining(key), Duration.zero);

    ImageLoadBackoff.clear(key);
    expect(ImageLoadBackoff.streakOf(key), 0);
  });

  test('the failure map is bounded', () {
    for (var i = 0; i < ImageLoadBackoff.maxEntries + 20; i++) {
      ImageLoadBackoff.recordFailure('https://cdn.example.test/image-$i.jpg');
    }
    expect(ImageLoadBackoff.entryCount, ImageLoadBackoff.maxEntries);
  });
}

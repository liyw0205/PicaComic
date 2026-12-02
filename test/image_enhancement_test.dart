import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_enhancement_settings.dart';
import 'package:pica_comic/foundation/image_enhancer.dart';
import 'package:pica_comic/pages/reader/reader_image_display.dart';

Future<ui.Image> sample({int width = 64, int height = 64}) async {
  final recording = ui.PictureRecorder();
  final canvas = ui.Canvas(recording);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      canvas.drawRect(
          ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1),
          ui.Paint()
            ..color = ui.Color.fromARGB(x < 8 ? 0 : (x < 24 ? 128 : 255),
                30 + (x * 3 + y * 2) % 180, 40 + y * 3 % 160, 50 + x % 90));
    }
  }
  final picture = recording.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

Future<Uint8List> pixels(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();

class SourceCompleter extends ImageStreamCompleter {
  void frame(ImageInfo info) => setImage(info);
  void progress(ImageChunkEvent event) => reportImageChunkEvent(event);
}

class Source extends ImageProvider<Source> {
  final completer = SourceCompleter();
  int loads = 0;
  @override
  Future<Source> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(Source key, ImageDecoderCallback decode) {
    loads++;
    return completer;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const enabled = ImageEnhancementSettings(enabled: true);
  const zero = ImageEnhancementSettings(enabled: true, sharpness: 0);

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test('versioned settings reject malformed values and preserve explicit zero',
      () {
    expect(ImageEnhancementSettings.decode('').enabled, isFalse);
    expect(ImageEnhancementSettings.decode(enabled.encode()), enabled);
    expect(ImageEnhancementSettings.decode(zero.encode()).hasEffect, isFalse);
    for (final raw in [
      '[]',
      '{"version":2}',
      enabled.encode().replaceFirst('25', '-1'),
      enabled.encode().replaceFirst('25', '101'),
      enabled.encode().replaceFirst('25', '25.0'),
      enabled.encode().replaceFirst('true', '1'),
    ]) {
      expect(() => ImageEnhancementSettings.decode(raw), throwsFormatException);
    }
  });

  test('real shader preserves dimensions, identity and transparency', () async {
    final original = await sample();
    addTearDown(original.dispose);
    final before = await pixels(original);
    final identity = await ImageEnhancer.renderShader(original, zero);
    addTearDown(identity.dispose);
    expect(identity.width, original.width);
    expect(identity.height, original.height);
    expect(await pixels(identity), orderedEquals(before));
    for (final settings in [
      zero.copyWith(sharpness: 100),
      zero.copyWith(clarity: 100),
      zero.copyWith(contrast: 100),
      zero.copyWith(vibrance: 100),
    ]) {
      final image = await ImageEnhancer.renderShader(original, settings);
      final after = await pixels(image);
      image.dispose();
      var changes = 0;
      for (var i = 0; i < before.length; i += 4) {
        expectSync(after[i + 3], before[i + 3]);
        if (before[i] != after[i] ||
            before[i + 1] != after[i + 1] ||
            before[i + 2] != after[i + 2]) {
          changes++;
        }
      }
      expect(changes, greaterThan(0), reason: settings.encode());
    }
    expect(await pixels(original), orderedEquals(before));
  });

  test('renderer reuses identical frames and settings, releases bounded cache',
      () async {
    final original = await sample();
    addTearDown(original.dispose);
    var calls = 0;
    final enhancer = ImageEnhancer(renderer: (image, settings) async {
      calls++;
      return image.clone();
    });
    addTearDown(enhancer.dispose);
    expect(await enhancer.render(original, zero), isNull);
    final first = (await enhancer.render(original, enabled))!;
    final duplicate = original.clone();
    final second = (await enhancer.render(duplicate, enabled))!;
    duplicate.dispose();
    expect(calls, 1);
    expect(first.isCloneOf(second), isTrue);
    first.dispose();
    second.dispose();
    final third =
        (await enhancer.render(original, enabled.copyWith(contrast: 10)))!;
    third.dispose();
    expect(calls, 2);
    expect(
        enhancer.cachedBytes, lessThanOrEqualTo(ImageEnhancer.maxCachedBytes));
    enhancer.clearCache();
    expect(enhancer.cachedBytes, 0);
    expect(enhancer.workingBytes, 0);
  });

  test('queue is serial and bounded, cancellation skips stale work', () async {
    final original = await sample();
    addTearDown(original.dispose);
    final gate = Completer<void>();
    var calls = 0;
    var active = 0;
    var peak = 0;
    final enhancer = ImageEnhancer(renderer: (image, settings) async {
      calls++;
      active++;
      if (active > peak) peak = active;
      await gate.future;
      active--;
      return image.clone();
    });
    addTearDown(enhancer.dispose);
    var current = true;
    final requests = [
      enhancer.render(original, enabled),
      enhancer.render(original, enabled.copyWith(contrast: 10),
          isCurrent: () => current),
      for (var i = 1; i <= ImageEnhancer.maxWaiting; i++)
        enhancer.render(original, enabled.copyWith(clarity: i)),
    ];
    expect(await requests.last, isNull);
    expect(enhancer.workingBytes,
        lessThanOrEqualTo(ImageEnhancer.maxWorkingBytes));
    current = false;
    gate.complete();
    final images = await Future.wait(requests);
    expect(images[1], isNull);
    expect(peak, 1);
    expect(calls, 4);
    for (final image in images) {
      image?.dispose();
    }
    expect(enhancer.workingBytes, 0);
  });

  test('renderer errors and disposal return original fallback without cache',
      () async {
    final original = await sample();
    addTearDown(original.dispose);
    final failed = ImageEnhancer(renderer: (_, __) async {
      throw StateError('unsupported runtime shader');
    });
    expect(await failed.render(original, enabled), isNull);
    expect(failed.cachedBytes, 0);
    expect(failed.workingBytes, 0);
    failed.dispose();
    final gate = Completer<ui.Image>();
    final enhancer = ImageEnhancer(renderer: (_, __) => gate.future);
    final running = enhancer.render(original, enabled);
    final queued = enhancer.render(original, enabled);
    enhancer.dispose();
    expect(await queued, isNull);
    gate.complete(original.clone());
    expect(await running, isNull);
    expect(enhancer.workingBytes, 0);
    expect(enhancer.cachedBytes, 0);
  });

  test('oversized pages and exhausted working budget keep original fallback',
      () async {
    ui.Image solid(int width, int height) {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff808080), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(width, height);
      picture.dispose();
      return image;
    }

    final wide = solid(ImageEnhancer.maxSide + 1, 1);
    final large = solid(2048, 1024);
    addTearDown(wide.dispose);
    addTearDown(large.dispose);
    final gate = Completer<void>();
    var calls = 0;
    final enhancer = ImageEnhancer(renderer: (image, settings) async {
      calls++;
      await gate.future;
      return image.clone();
    });
    addTearDown(enhancer.dispose);
    expect(await enhancer.render(wide, enabled), isNull);
    expect(calls, 0);
    final requests = [
      for (var i = 0; i < 3; i++) enhancer.render(large, enabled),
    ];
    expect(enhancer.workingBytes, ImageEnhancer.maxWorkingBytes);
    expect(await enhancer.render(large, enabled), isNull);
    expect(calls, 1);
    gate.complete();
    for (final result in await Future.wait(requests)) {
      expect(result, isNotNull);
      result!.dispose();
    }
    expect(calls, 1);
    expect(enhancer.workingBytes, 0);
    expect(
        enhancer.cachedBytes, lessThanOrEqualTo(ImageEnhancer.maxCachedBytes));
  });

  test('display forwards source key, progress, scale and errors without reload',
      () async {
    final original = await sample();
    addTearDown(original.dispose);
    final display = ReaderImageDisplay();
    addTearDown(display.dispose);
    display.setVisible(0, 1);
    final source = Source();
    final provider = display.provider(0, source, zero);
    var synchronousKey = false;
    provider.obtainKey(ImageConfiguration.empty).then((_) {
      synchronousKey = true;
    });
    expect(synchronousKey, isTrue);
    expect(await provider.obtainKey(ImageConfiguration.empty), source);
    expect(originalDisplayProvider(provider), source);
    final stream = provider.resolve(ImageConfiguration.empty);
    final frames = <ImageInfo>[];
    final progress = <ImageChunkEvent>[];
    final errors = <Object>[];
    final listener = ImageStreamListener((info, _) => frames.add(info),
        onChunk: progress.add, onError: (error, _) => errors.add(error));
    stream.addListener(listener);
    await Future<void>.delayed(Duration.zero);
    source.completer.progress(const ImageChunkEvent(
        cumulativeBytesLoaded: 5, expectedTotalBytes: 10));
    source.completer.frame(ImageInfo(image: original.clone(), scale: 2));
    expect(source.loads, 1);
    expect(progress.single.cumulativeBytesLoaded, 5);
    expect(frames.single.scale, 2);
    expect(frames.single.image.isCloneOf(original), isTrue);
    final snapshot = display.snapshot()!;
    expect(snapshot.image.isCloneOf(original), isTrue);
    snapshot.dispose();
    source.completer.reportError(exception: StateError('source failed'));
    expect(errors.single, isStateError);
    stream.removeListener(listener);
    for (final frame in frames) {
      frame.dispose();
    }
  });

  test('late enhancement cannot replace a new frame or superseded settings',
      () async {
    final first = await sample();
    final next = await sample(width: 32, height: 48);
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    final gates = <Completer<ui.Image>>[];
    final enhancer = ImageEnhancer(renderer: (_, __) {
      final gate = Completer<ui.Image>();
      gates.add(gate);
      return gate.future;
    });
    final display = ReaderImageDisplay(enhancer: enhancer);
    addTearDown(display.dispose);
    final source = Source();
    final provider = display.provider(0, source, enabled);
    final stream = provider.resolve(ImageConfiguration.empty);
    final frames = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => frames.add(info));
    stream.addListener(listener);
    await Future<void>.delayed(Duration.zero);
    source.completer.frame(ImageInfo(image: first.clone()));
    source.completer.frame(ImageInfo(image: next.clone()));
    expect(frames.length, 2);
    gates.first.complete(first.clone());
    await Future<void>.delayed(Duration.zero);
    expect(frames.length, 2);
    expect(gates.length, 2);
    display.provider(0, source, enabled.copyWith(contrast: 50));
    gates.last.complete(next.clone());
    await Future<void>.delayed(Duration.zero);
    expect(frames.length, 2);
    stream.removeListener(listener);
    for (final frame in frames) {
      frame.dispose();
    }
  });

  test('preview never loads a source and visible snapshots are bounded',
      () async {
    final original = await sample();
    addTearDown(original.dispose);
    final display = ReaderImageDisplay();
    addTearDown(display.dispose);
    final source = Source();
    display.provider(0, source, zero);
    expect(display.snapshot(), isNull);
    expect(source.loads, 0);
    final stream =
        display.provider(0, source, zero).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) => info.dispose());
    stream.addListener(listener);
    await Future<void>.delayed(Duration.zero);
    source.completer.frame(ImageInfo(image: original.clone()));
    final preview = display.snapshot()!;
    expect(source.loads, 1);
    display.setVisible(1, 1);
    expect(display.snapshot(), isNull);
    expect(preview.image.width, 64);
    preview.dispose();
    display.didHaveMemoryPressure();
    stream.removeListener(listener);
  });
}

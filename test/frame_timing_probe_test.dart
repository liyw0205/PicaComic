import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/debug/frame_timing_probe.dart';

FrameTiming _frame(int index, {int intervalUs = 16667, int totalUs = 5000}) {
  final start = 1000000 + index * intervalUs;
  // vsyncStart -> buildStart(+500) -> buildFinish(+1500) -> rasterStart(+2000)
  // -> rasterFinish(+2000+total raster)
  final buildStart = start + 500;
  final rasterStart = buildStart + 1500;
  final rasterFinish = rasterStart + totalUs;
  return FrameTiming(
    vsyncStart: start,
    buildStart: buildStart,
    buildFinish: buildStart + 1000,
    rasterStart: rasterStart,
    rasterFinish: rasterFinish,
    rasterFinishWallTime: rasterFinish + 1000,
    frameNumber: index,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final probe = FrameTimingProbe.instance;

  setUp(probe.reset);
  tearDown(probe.reset);

  test('reports the retained window rate, not wall-clock idle time', () {
    // 60 frames one vsync apart (16.667ms) sum to a ~0.98s window.
    probe.debugAddTimings([for (var i = 0; i < 60; i++) _frame(i)]);
    final report = probe.formatReport();

    expect(report, contains('n=60'));
    expect(report, contains('窗口 1.0s'));
    // 60 frames over the retained window, previously divided by time since
    // app start (which reported 0.4 fps when idle).
    expect(report, contains('≈61.0 fps'));
    expect(report, contains('末帧距今'));
  });

  test('reset clears the retained window for a clean A/B run', () {
    probe.debugAddTimings([for (var i = 0; i < 30; i++) _frame(i)]);
    expect(probe.formatReport(), contains('n=30'));

    probe.reset();
    expect(probe.formatReport(), contains('尚无帧数据'));

    // Only the frames recorded after the reset are measured.
    probe.debugAddTimings([for (var i = 0; i < 13; i++) _frame(i)]);
    final report = probe.formatReport();
    expect(report, contains('n=13'));
    expect(report, contains('窗口 0.2s'));
  });

  test('counts slow frames against the budget', () {
    final frames = <FrameTiming>[
      for (var i = 0; i < 5; i++) _frame(i, totalUs: i == 2 ? 30000 : 2000),
    ];
    probe.debugAddTimings(frames);
    final report = probe.formatReport();

    expect(report, contains('>24ms: 1'));
    expect(report, contains('>18ms: 1'));
  });

  test('the retained buffer keeps at most maxSamples frames', () {
    probe.debugAddTimings([for (var i = 0; i < 700; i++) _frame(i)]);
    expect(probe.formatReport(), contains('n=600'));
  });
}

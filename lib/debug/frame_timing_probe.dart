import 'dart:math' as math;

import 'package:flutter/scheduler.dart';

/// Lightweight, always-on frame timing sampler for on-device performance
/// diagnosis via the built-in MCP `app_diagnostics` tool.
///
/// It only observes [SchedulerBinding.addTimingsCallback] and never alters
/// rendering. Samples are kept in small buckets (last 600 frames, ~10s at
/// 60Hz) so memory and CPU overhead are negligible.
class FrameTimingProbe {
  FrameTimingProbe._();

  static final FrameTimingProbe instance = FrameTimingProbe._();

  bool _started = false;
  final List<FrameTiming> _samples = <FrameTiming>[];
  DateTime? _firstSampleAt;
  DateTime? _lastSampleAt;
  static const int maxSamples = 600;

  void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    final now = DateTime.now();
    _firstSampleAt ??= now;
    _lastSampleAt = now;
    _samples.addAll(timings);
    if (_samples.length > maxSamples) {
      _samples.removeRange(0, _samples.length - maxSamples);
    }
  }

  void reset() {
    _samples.clear();
    _firstSampleAt = null;
    _lastSampleAt = null;
  }

  /// Format a compact report for `app_diagnostics`.
  String formatReport() {
    if (_samples.isEmpty) return '帧率采样: 尚无帧数据';
    final build = <double>[];
    final raster = <double>[];
    final total = <double>[];
    for (final t in _samples) {
      final b = t.buildDuration.inMicroseconds / 1000.0;
      final r = t.rasterDuration.inMicroseconds / 1000.0;
      final e = t.totalSpan.inMicroseconds / 1000.0;
      build.add(b);
      raster.add(r);
      total.add(e);
    }
    final budget16 = total.where((v) => v > 18.0).length;
    final budget8 = total.where((v) => v > 24.0).length;
    final slow = total.where((v) => v > 40.0).length;
    String avg(List<double> values) =>
        (values.reduce((a, b) => a + b) / values.length).toStringAsFixed(1);
    String p(List<double> values, double quantile) {
      final sorted = List<double>.of(values)..sort();
      return sorted[math.min(sorted.length - 1,
          (sorted.length * quantile).floor())].toStringAsFixed(1);
    }
    // Effective fps from wall-clock span over the collected frames (real
    // vsync rate, unlike totalSpan which excludes idle time between frames).
    final elapsedMs = _firstSampleAt != null && _lastSampleAt != null
        ? _lastSampleAt!.difference(_firstSampleAt!).inMilliseconds
        : 0;
    final fps = elapsedMs > 0
        ? (_samples.length * 1000.0 / elapsedMs).toStringAsFixed(1)
        : '?';
    return '帧率采样(n=${_samples.length}, 最近${(_samples.length / 60).toStringAsFixed(1)}s@60Hz): '
        '≈$fps fps | 总耗时 avg=${avg(total)}ms p95=${p(total, 0.95)}ms max=${p(total, 1.0)}ms | '
        'build avg=${avg(build)}ms p95=${p(build, 0.95)}ms | '
        'raster avg=${avg(raster)}ms p95=${p(raster, 0.95)}ms | '
        '>18ms: $budget16 (${(budget16 * 100 / total.length).toStringAsFixed(0)}%), '
        '>24ms: $budget8 (${(budget8 * 100 / total.length).toStringAsFixed(0)}%), '
        '>40ms: $slow';
  }
}

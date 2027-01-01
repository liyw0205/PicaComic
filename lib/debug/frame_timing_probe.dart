import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'dart:ui' show FramePhase;

/// Lightweight, always-on frame timing sampler for on-device performance
/// diagnosis via the built-in MCP `app_diagnostics` tool.
///
/// It only observes [SchedulerBinding.addTimingsCallback] and never alters
/// rendering. Samples are kept in small buckets (last 600 frames, ~10s at
/// 60Hz) so memory and CPU overhead is negligible.
class FrameTimingProbe {
  FrameTimingProbe._();

  static final FrameTimingProbe instance = FrameTimingProbe._();

  bool _started = false;
  final List<FrameTiming> _samples = <FrameTiming>[];
  DateTime? _lastSampleAt;
  static const int maxSamples = 600;

  void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    _lastSampleAt = DateTime.now();
    _samples.addAll(timings);
    if (_samples.length > maxSamples) {
      _samples.removeRange(0, _samples.length - maxSamples);
    }
  }

  void reset() {
    _samples.clear();
    _lastSampleAt = null;
  }

  /// Feeds synthetic samples in tests through the same path as real frames.
  @visibleForTesting
  void debugAddTimings(List<FrameTiming> timings) => _onTimings(timings);

  /// Formats a compact report for `app_diagnostics`.
  ///
  /// The frame counts and latency percentiles describe the retained window
  /// only. [idle] is how much wall-clock time passed since the last collected
  /// frame, so a measurement taken right after scrolling stopped can be told
  /// apart from one taken while scrolling.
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
      return sorted[
              math.min(sorted.length - 1, (sorted.length * quantile).floor())]
          .toStringAsFixed(1);
    }

    // FrameTiming timestamps share one epoch across samples (though not with
    // DateTime), so the retained window's real span comes from them.
    final spanUs =
        _samples.last.timestampInMicroseconds(FramePhase.buildStart) -
            _samples.first.timestampInMicroseconds(FramePhase.buildStart);
    final fps = spanUs > 0
        ? (_samples.length * 1000000.0 / spanUs).toStringAsFixed(1)
        : '?';
    final lastSeen = _lastSampleAt ?? DateTime.now();
    final idleMs = DateTime.now().difference(lastSeen).inMilliseconds;
    final slowRatio = (budget8 * 100 / total.length).toStringAsFixed(1);
    return '帧率采样(n=${_samples.length}, 窗口 ${(spanUs / 1000000).toStringAsFixed(1)}s): '
        '≈$fps fps | 末帧距今 ${(idleMs / 1000).toStringAsFixed(1)}s | '
        '总耗时 avg=${avg(total)}ms p95=${p(total, 0.95)}ms max=${p(total, 1.0)}ms | '
        'build avg=${avg(build)}ms p95=${p(build, 0.95)}ms | '
        'raster avg=${avg(raster)}ms p95=${p(raster, 0.95)}ms | '
        '>18ms: $budget16 (${(budget16 * 100 / total.length).toStringAsFixed(0)}%), '
        '>24ms: $budget8 ($slowRatio%), >40ms: $slow';
  }
}

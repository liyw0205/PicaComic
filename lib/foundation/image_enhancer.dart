import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'image_enhancement_settings.dart';
import 'log.dart';

typedef EnhancementRenderer = Future<ui.Image> Function(
    ui.Image image, ImageEnhancementSettings settings);

class ImageEnhancer {
  ImageEnhancer({EnhancementRenderer? renderer})
      : _renderer = renderer ?? renderShader;

  static const maxWorkingBytes = 48 * 1024 * 1024;
  static const maxCachedBytes = 24 * 1024 * 1024;
  static const maxWaiting = 4;
  static const maxPixels = 6 * 1024 * 1024;
  static const maxSide = 8192;
  static Future<ui.FragmentProgram>? _program;
  static ui.FragmentProgram? _compiledProgram;
  final EnhancementRenderer _renderer;
  final _queue = <_EnhancementJob>[];
  final _cache = <_EnhancedImage>[];
  int _workingBytes = 0;
  int _cachedBytes = 0;
  bool _running = false;
  bool _disposed = false;
  bool _reportedError = false;

  @visibleForTesting
  int get workingBytes => _workingBytes;
  @visibleForTesting
  int get cachedBytes => _cachedBytes;

  Future<ui.Image?> render(ui.Image image, ImageEnhancementSettings settings,
      {bool Function()? isCurrent}) {
    if (_disposed || !settings.hasEffect || isCurrent?.call() == false) {
      return SynchronousFuture(null);
    }
    for (var i = 0; i < _cache.length; i++) {
      final entry = _cache[i];
      if (entry.settings == settings && entry.source.isCloneOf(image)) {
        _cache.removeAt(i);
        _cache.add(entry);
        return SynchronousFuture(entry.output.clone());
      }
    }
    final pixels = image.width * image.height;
    final cost = pixels * 8;
    for (final job in _queue.toList()) {
      if (job.isCurrent?.call() == false) {
        _queue.remove(job);
        _workingBytes -= job.source.width * job.source.height * 8;
        job.source.dispose();
        job.result.complete(null);
      }
    }
    if (pixels > maxPixels ||
        image.width > maxSide ||
        image.height > maxSide ||
        _queue.length >= maxWaiting ||
        _workingBytes + cost > maxWorkingBytes) {
      return SynchronousFuture(null);
    }
    final job = _EnhancementJob(image.clone(), settings, isCurrent);
    _queue.add(job);
    _workingBytes += cost;
    if (!_running) unawaited(_drain());
    return job.result.future;
  }

  Future<void> _drain() async {
    _running = true;
    while (_queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      ui.Image? output;
      try {
        if (!_disposed && job.isCurrent?.call() != false) {
          // A matching result may have finished while this page was queued.
          final cached = _cache.where((entry) =>
              entry.settings == job.settings &&
              entry.source.isCloneOf(job.source));
          output = cached.isNotEmpty
              ? cached.first.output.clone()
              : await _renderer(job.source, job.settings);
          if (_disposed || job.isCurrent?.call() == false) {
            output.dispose();
            output = null;
          } else if (cached.isEmpty) {
            _remember(job.source, output, job.settings);
          }
        }
      } catch (error) {
        output?.dispose();
        output = null;
        if (!_reportedError) {
          _reportedError = true;
          Log.warning('Image enhancement', 'Using original image: $error');
        }
      } finally {
        _workingBytes -= job.source.width * job.source.height * 8;
        job.source.dispose();
        job.result.complete(output);
      }
    }
    _running = false;
  }

  void _remember(
      ui.Image source, ui.Image output, ImageEnhancementSettings settings) {
    final cost = source.width * source.height * 8;
    if (cost > maxCachedBytes) return;
    while (_cache.isNotEmpty &&
        (_cachedBytes + cost > maxCachedBytes || _cache.length >= 8)) {
      final entry = _cache.removeAt(0);
      _cachedBytes -= entry.bytes;
      entry.dispose();
    }
    _cache.add(_EnhancedImage(source.clone(), output.clone(), settings));
    _cachedBytes += cost;
  }

  void clearCache() {
    for (final entry in _cache) {
      entry.dispose();
    }
    _cache.clear();
    _cachedBytes = 0;
  }

  void dispose() {
    _disposed = true;
    clearCache();
    for (final job in _queue) {
      _workingBytes -= job.source.width * job.source.height * 8;
      job.source.dispose();
      job.result.complete(null);
    }
    _queue.clear();
  }

  static Future<ui.Image> renderShader(
      ui.Image image, ImageEnhancementSettings settings) async {
    final program = _compiledProgram ??= await (_program ??=
        ui.FragmentProgram.fromAsset('shaders/image_enhance.frag'));
    final shader = program.fragmentShader();
    ui.Picture? picture;
    try {
      shader
        ..setFloat(0, image.width.toDouble())
        ..setFloat(1, image.height.toDouble())
        ..setFloat(2, settings.sharpness / 100)
        ..setFloat(3, settings.clarity / 100)
        ..setFloat(4, settings.contrast / 100)
        ..setFloat(5, settings.vibrance / 200)
        ..setImageSampler(0, image);
      final recording = ui.PictureRecorder();
      ui.Canvas(recording).drawRect(
          ui.Rect.fromLTWH(
              0, 0, image.width.toDouble(), image.height.toDouble()),
          ui.Paint()
            ..blendMode = ui.BlendMode.src
            ..shader = shader);
      picture = recording.endRecording();
      return await picture.toImage(image.width, image.height);
    } finally {
      picture?.dispose();
      shader.dispose();
    }
  }
}

class _EnhancementJob {
  _EnhancementJob(this.source, this.settings, this.isCurrent);
  final ui.Image source;
  final ImageEnhancementSettings settings;
  final bool Function()? isCurrent;
  final result = Completer<ui.Image?>();
}

class _EnhancedImage {
  _EnhancedImage(this.source, this.output, this.settings);
  final ui.Image source;
  final ui.Image output;
  final ImageEnhancementSettings settings;
  int get bytes => source.width * source.height * 8;
  void dispose() {
    source.dispose();
    output.dispose();
  }
}

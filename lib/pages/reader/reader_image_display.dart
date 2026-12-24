import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../foundation/image_enhancement_settings.dart';
import '../../foundation/image_enhancer.dart';

class ReaderImageDisplay with WidgetsBindingObserver {
  ReaderImageDisplay({ImageEnhancer? enhancer})
      : enhancer = enhancer ?? ImageEnhancer() {
    WidgetsBinding.instance.addObserver(this);
  }

  final ImageEnhancer enhancer;
  final _providers = <int, ReaderDisplayImageProvider>{};
  final _frames = <int, ImageInfo>{};
  int _first = 0;
  int _count = 1;
  bool _disposed = false;

  void setVisible(int first, int count) {
    _first = first;
    _count = count;
    for (final index in _frames.keys.toList()) {
      if (index < first || index >= first + count) {
        _frames.remove(index)!.dispose();
      }
    }
  }

  ImageProvider provider(
      int index, ImageProvider source, ImageEnhancementSettings settings) {
    final previous = _providers[index];
    if (previous != null &&
        previous.source == source &&
        previous.settings == settings) {
      return previous;
    }
    final next = ReaderDisplayImageProvider._(this, index, source, settings);
    _providers[index] = next;
    if (_providers.length > 16) {
      final old = _providers.keys.firstWhere(
          (key) => key != index && (key < _first || key >= _first + _count),
          orElse: () => _providers.keys.first);
      _providers.remove(old);
    }
    return next;
  }

  void _remember(ReaderDisplayImageProvider provider, ImageInfo info) {
    final index = provider.index;
    if (!provider.isCurrent || index < _first || index >= _first + _count) {
      return;
    }
    _frames.remove(index)?.dispose();
    _frames[index] = info.clone();
    if (_frames.length > 2) {
      _frames.remove(_frames.keys.first)!.dispose();
    }
  }

  // The caller owns this clone. No provider is resolved to create a preview.
  ImageInfo? snapshot() =>
      (_frames[_first] ?? _frames.values.firstOrNull)?.clone();

  void reset() {
    _providers.clear();
    for (final frame in _frames.values) {
      frame.dispose();
    }
    _frames.clear();
    enhancer.clearCache();
  }

  @override
  void didHaveMemoryPressure() {
    for (final frame in _frames.values) {
      frame.dispose();
    }
    _frames.clear();
    enhancer.clearCache();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    reset();
    enhancer.dispose();
  }
}

class ReaderDisplayImageProvider extends ImageProvider<Object> {
  ReaderDisplayImageProvider._(
      this.display, this.index, this.source, this.settings);

  final ReaderImageDisplay display;
  final int index;
  final ImageProvider source;
  final ImageEnhancementSettings settings;
  bool get isCurrent =>
      !display._disposed && identical(display._providers[index], this);

  // Keep the source key so ScrollAwareImageProvider and retry/eviction still
  // see the original cache. Display results belong to the bounded session.
  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      source.obtainKey(configuration);

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream,
      Object key, ImageErrorListener handleError) {
    stream.setCompleter(_DisplayImageCompleter(this, configuration));
  }
}

ImageProvider originalDisplayProvider(ImageProvider provider) {
  while (true) {
    if (provider is ResizeImage) {
      provider = provider.imageProvider;
    } else if (provider is ReaderDisplayImageProvider) {
      provider = provider.source;
    } else {
      return provider;
    }
  }
}

class _DisplayImageCompleter extends ImageStreamCompleter {
  _DisplayImageCompleter(this.provider, this.configuration);

  final ReaderDisplayImageProvider provider;
  final ImageConfiguration configuration;
  ImageStream? _source;
  ImageStreamListener? _listener;
  int _generation = 0;

  @override
  void addListener(ImageStreamListener listener) {
    final start = !hasListeners;
    super.addListener(listener);
    if (!start || !provider.isCurrent) return;
    _source = provider.source.resolve(configuration);
    _listener = ImageStreamListener(_frame, onChunk: reportImageChunkEvent,
        onError: (Object error, StackTrace? stack) {
      _generation++;
      if (hasListeners) {
        reportError(
            context: ErrorDescription('while loading a reader image'),
            exception: error,
            stack: stack,
            silent: true);
      }
    });
    _source!.addListener(_listener!);
  }

  void _frame(ImageInfo info, bool synchronous) {
    if (!hasListeners) {
      info.dispose();
      return;
    }
    provider.display._remember(provider, info);
    final generation = ++_generation;
    setImage(info.clone());
    if (!provider.settings.hasEffect || !provider.isCurrent) {
      info.dispose();
      return;
    }
    unawaited(_enhance(info, generation));
  }

  Future<void> _enhance(ImageInfo info, int generation) async {
    bool current() =>
        hasListeners && _generation == generation && provider.isCurrent;
    try {
      final result = await provider.display.enhancer
          .render(info.image, provider.settings, isCurrent: current);
      if (result == null) return;
      // PhotoView completes its first-frame size setup in a microtask. Even
      // a cached enhancement must wait for that setup before emitting again.
      scheduleMicrotask(() {
        if (current()) {
          setImage(ImageInfo(
              image: result, scale: info.scale, debugLabel: info.debugLabel));
        } else {
          result.dispose();
        }
      });
    } finally {
      info.dispose();
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (hasListeners) return;
    _generation++;
    final source = _source;
    final sourceListener = _listener;
    _source = null;
    _listener = null;
    if (source != null && sourceListener != null) {
      source.removeListener(sourceListener);
    }
  }
}

/// Human-readable short reason for a failed reader page, avoiding long
/// exception strings or raw stack traces on the page canvas.
String describeReaderImageError(Object? error) {
  final text = error?.toString().toLowerCase() ?? '';
  if (text.contains('timed out') || text.contains('timeout')) {
    return '加载超时，请检查网络或代理后重试';
  }
  if (text.contains('403') ||
      text.contains('401') ||
      text.contains('expired')) {
    return '图片链接失效或被拒绝（403/401），建议清缓存重试';
  }
  if (text.contains('429')) {
    return '请求过于频繁（429），请稍后重试';
  }
  if (text.contains('404')) {
    return '图片来源不存在（404）';
  }
  if (text.contains('certificate') || text.contains('handshake')) {
    return '安全证书校验失败，请检查网络代理';
  }
  return '图片加载失败，请重试或清缓存重试';
}

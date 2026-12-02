import 'dart:async';

import 'translation_provider.dart';

class TranslationCancelledException implements Exception {
  const TranslationCancelledException();
}

class TranslationBusyError extends TranslationError {
  const TranslationBusyError([super.message = '翻译图片队列繁忙，请稍后重试']);
}

/// A subscription may stop without cancelling other readers of the same page.
class TranslationScope {
  static final _zoneKey = Object();
  static TranslationScope? get current => Zone.current[_zoneKey];
  bool _cancelled = false;
  final _listeners = <void Function()>{};
  bool get isCancelled => _cancelled;

  void check() {
    if (_cancelled) throw const TranslationCancelledException();
  }

  T run<T>(T Function() body) => runZoned(body, zoneValues: {_zoneKey: this});
  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
  }
}

/// Bounds prepared pages, not just concurrent image downloads. A slot remains
/// occupied while a decoded page waits for OCR, the provider, and rendering.
class TranslationPreparation {
  TranslationPreparation(
      {this.maxActive = 2, this.maxWaiting = 8, this.priorityBurst = 3})
      : assert(maxActive > 0),
        assert(maxWaiting >= 0),
        assert(priorityBurst > 0);

  static final instance = TranslationPreparation();
  final int maxActive, maxWaiting, priorityBurst;
  final _visible = <Object, Set<Object>>{};
  final _waiting = <_PreparationTask<dynamic>>[];
  int _active = 0, _priorityStreak = 0;
  int get active => _active;
  int get waiting => _waiting.length;

  void setVisible(Object owner, Iterable<Object> pages) {
    final values = pages.toSet();
    if (values.isEmpty) {
      _visible.remove(owner);
    } else {
      _visible[owner] = values;
    }
  }

  void clearVisible(Object owner) => _visible.remove(owner);
  bool isForeground(Object page) =>
      _visible.values.any((pages) => pages.contains(page));
  Iterable<Object> get foregroundPages =>
      _visible.values.expand((pages) => pages).toSet();

  Future<T> run<T>(
      Object page, TranslationScope scope, Future<T> Function() body) {
    if (scope.isCancelled) {
      return Future.error(const TranslationCancelledException());
    }
    if (_active >= maxActive && _waiting.length >= maxWaiting) {
      return Future.error(const TranslationBusyError());
    }
    final task = _PreparationTask<T>(page, scope, body);
    void cancel() {
      if (!_waiting.remove(task)) return;
      scope.removeListener(cancel);
      task.result.completeError(const TranslationCancelledException());
    }

    task.removeListener = () => scope.removeListener(cancel);
    scope.addListener(cancel);
    _waiting.add(task);
    _drain();
    return task.result.future;
  }

  void _drain() {
    while (_active < maxActive && _waiting.isNotEmpty) {
      final foreground = _waiting.indexWhere((t) => isForeground(t.page));
      final background = _waiting.indexWhere((t) => !isForeground(t.page));
      final usePriority = foreground >= 0 &&
          (background < 0 || _priorityStreak < priorityBurst);
      final index =
          usePriority ? foreground : (background < 0 ? 0 : background);
      _priorityStreak = usePriority ? _priorityStreak + 1 : 0;
      final task = _waiting.removeAt(index);
      task.removeListener();
      _active++;
      unawaited(task.execute().whenComplete(() {
        _active--;
        if (_waiting.isEmpty) _priorityStreak = 0;
        _drain();
      }));
    }
  }
}

class _PreparationTask<T> {
  _PreparationTask(this.page, this.scope, this.body);
  final Object page;
  final TranslationScope scope;
  final Future<T> Function() body;
  final result = Completer<T>();
  late void Function() removeListener;
  Future<void> execute() async {
    try {
      scope.check();
      result.complete(await scope.run(body));
    } catch (error, stack) {
      result.completeError(error, stack);
    }
  }
}

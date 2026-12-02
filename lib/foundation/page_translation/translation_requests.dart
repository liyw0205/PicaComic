import 'dart:async';

import 'translation_preparation.dart';

/// One permit covers a page, including Google's sequential segment requests.
/// Never releases an active permit before the underlying operation settles.
class TranslationRequests {
  TranslationRequests({int concurrency = 1, this.maxWaiting = 8})
      : _concurrency = concurrency {
    _validate(concurrency);
    if (maxWaiting < 0) throw ArgumentError.value(maxWaiting, 'maxWaiting');
  }

  static final instance = TranslationRequests();
  final int maxWaiting;
  final _waiting = <_RequestPermit>[];
  int _concurrency, _active = 0;
  int get concurrency => _concurrency;
  int get active => _active;
  int get waiting => _waiting.length;

  static void _validate(int value) {
    if (value < 1 || value > 2) {
      throw ArgumentError.value(value, 'concurrency', 'Expected 1 or 2');
    }
  }

  set concurrency(int value) {
    _validate(value);
    _concurrency = value;
    _drain();
  }

  Future<T> run<T>(Future<T> Function() body, {TranslationScope? scope}) async {
    scope ??= TranslationScope.current ?? TranslationScope();
    scope.check();
    if (_active >= _concurrency && _waiting.length >= maxWaiting) {
      throw const TranslationBusyError('翻译请求队列繁忙，请稍后重试');
    }
    final permit = _RequestPermit();
    void cancel() {
      if (_waiting.remove(permit)) {
        permit.ready.completeError(const TranslationCancelledException());
      }
    }

    scope.addListener(cancel);
    _waiting.add(permit);
    _drain();
    try {
      await permit.ready.future;
      scope.check();
      return await scope.run(body);
    } finally {
      scope.removeListener(cancel);
      if (permit.acquired) {
        _active--;
        _drain();
      }
    }
  }

  void _drain() {
    while (_active < _concurrency && _waiting.isNotEmpty) {
      final permit = _waiting.removeAt(0);
      _active++;
      permit.acquired = true;
      permit.ready.complete();
    }
  }
}

class _RequestPermit {
  final ready = Completer<void>();
  bool acquired = false;
}

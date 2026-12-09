part of 'page_translation.dart';

class _TranslationPageRun {
  _TranslationPageRun({this.refreshOcr = false});
  final bool refreshOcr;
  final scope = TranslationScope();
  final settled = Completer<void>();
  final _consumers = <_TranslationPageConsumer>[];
  bool _sending = false;

  Future<Uint8List?> join(
      TranslationScope? owner, void Function()? beforeSend) {
    final consumer = _TranslationPageConsumer(owner, beforeSend);
    void stop() {
      if (_sending) return;
      _remove(consumer);
      consumer.result.completeError(const TranslationCancelledException());
    }

    consumer.stop = stop;
    if (owner?.isCancelled == true) {
      consumer.result.completeError(const TranslationCancelledException());
      return consumer.result.future;
    }
    _consumers.add(consumer);
    owner?.addListener(stop);
    if (_sending) {
      try {
        beforeSend?.call();
      } catch (error, stack) {
        _remove(consumer);
        if (!consumer.result.isCompleted) {
          consumer.result.completeError(error, stack);
        }
      }
    }
    return consumer.result.future;
  }

  void _remove(_TranslationPageConsumer consumer) {
    consumer.owner?.removeListener(consumer.stop);
    _consumers.remove(consumer);
    if (!_sending && _consumers.isEmpty) scope.cancel();
  }

  void markSending() {
    if (_sending) return;
    scope.check();
    for (final consumer in _consumers.toList()) {
      try {
        consumer.owner?.check();
        consumer.beforeSend?.call();
      } catch (error, stack) {
        _remove(consumer);
        if (!consumer.result.isCompleted) {
          consumer.result.completeError(error, stack);
        }
      }
    }
    scope.check();
    _sending = true;
  }

  void finish(Uint8List? value) {
    for (final consumer in _consumers.toList()) {
      consumer.owner?.removeListener(consumer.stop);
      consumer.result.complete(value);
    }
    _consumers.clear();
  }

  void fail(Object error, StackTrace stack) {
    for (final consumer in _consumers.toList()) {
      consumer.owner?.removeListener(consumer.stop);
      consumer.result.completeError(error, stack);
    }
    _consumers.clear();
  }
}

class _TranslationPageConsumer {
  _TranslationPageConsumer(this.owner, this.beforeSend);
  final TranslationScope? owner;
  final void Function()? beforeSend;
  final result = Completer<Uint8List?>();
  late void Function() stop;
}

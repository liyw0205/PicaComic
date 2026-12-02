import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';

void main() {
  test(
      'two slots cover the entire operation; queued work starts without pixels',
      () async {
    final queue = TranslationPreparation();
    final gate = Completer<void>();
    var reads = 0;
    final futures = [
      for (var i = 0; i < 4; i++)
        queue.run(i, TranslationScope(), () async {
          reads++;
          await gate.future;
          return i;
        })
    ];
    expect((queue.active, queue.waiting, reads), (2, 2, 2));
    gate.complete();
    expect(await Future.wait(futures), [0, 1, 2, 3]);
    await Future<void>.delayed(Duration.zero);
    expect((queue.active, queue.waiting), (0, 0));
  });

  test('waiting is bounded; errors release slots and do not retry work',
      () async {
    final queue = TranslationPreparation(maxActive: 1, maxWaiting: 1);
    final gate = Completer<void>();
    var reads = 0;
    final failed = queue.run(0, TranslationScope(), () async {
      reads++;
      await gate.future;
      throw StateError('Failed');
    });
    final assertion = expectLater(failed, throwsStateError);
    final pending = queue.run(1, TranslationScope(), () async => ++reads);
    await expectLater(queue.run(2, TranslationScope(), () async => ++reads),
        throwsA(isA<TranslationBusyError>()));
    gate.complete();
    await assertion;
    expect(await pending, 2);
    await Future<void>.delayed(Duration.zero);
    expect((queue.active, queue.waiting, reads), (0, 0, 2));
  });

  test(
      'cancel queued work immediately without reading; reuse freed queue entry',
      () async {
    final queue = TranslationPreparation(maxActive: 1, maxWaiting: 1);
    final gate = Completer<void>();
    final first = queue.run(0, TranslationScope(), () => gate.future);
    final scope = TranslationScope();
    var reads = 0;
    final cancelled = queue.run(1, scope, () async => ++reads);
    final assertion =
        expectLater(cancelled, throwsA(isA<TranslationCancelledException>()));
    scope.cancel();
    await assertion;
    expect((queue.active, queue.waiting, reads), (1, 0, 0));
    final next = queue.run(2, TranslationScope(), () async => ++reads);
    gate.complete();
    await first;
    expect(await next, 1);
  });

  test(
      'active cancellation cannot release a slot before safe native completion',
      () async {
    final queue = TranslationPreparation(maxActive: 1);
    final gate = Completer<void>();
    final scope = TranslationScope();
    final first = queue.run(0, scope, () async {
      expect(TranslationScope.current, scope);
      await gate.future;
      scope.check();
    });
    final assertion =
        expectLater(first, throwsA(isA<TranslationCancelledException>()));
    var started = false;
    final next = queue.run(1, TranslationScope(), () async => started = true);
    scope.cancel();
    expect((queue.active, queue.waiting, started), (1, 1, false));
    gate.complete();
    await assertion;
    await next;
    expect(started, isTrue);
  });

  test('current page promotion is dynamic, source isolated, and owner scoped',
      () async {
    final queue = TranslationPreparation(maxActive: 1);
    final gate = Completer<void>();
    const a = (source: 'a', book: '42', chapter: 'c', index: 1);
    const b = (source: 'b', book: '42', chapter: 'c', index: 1);
    final owner = Object();
    final order = <Object>[];
    final first = queue.run(0, TranslationScope(), () => gate.future);
    final background =
        queue.run(b, TranslationScope(), () async => order.add(b));
    final foreground =
        queue.run(a, TranslationScope(), () async => order.add(a));
    queue.setVisible(owner, [a]);
    gate.complete();
    await Future.wait([first, background, foreground]);
    expect(order, [a, b]);
    queue.clearVisible(Object());
    expect(queue.isForeground(a), isTrue);
    queue.clearVisible(owner);
    expect(queue.isForeground(a), isFalse);
  });

  test('three priority admissions yield to a waiting background page',
      () async {
    final queue = TranslationPreparation(maxActive: 1);
    final gate = Completer<void>();
    final order = <int>[];
    queue.setVisible(Object(), [1, 2, 3, 4]);
    final first = queue.run(0, TranslationScope(), () => gate.future);
    final futures = [
      for (final i in [5, 1, 2, 3, 4])
        queue.run(i, TranslationScope(), () async => order.add(i))
    ];
    gate.complete();
    await first;
    await Future.wait(futures);
    expect(order, [1, 2, 3, 5, 4]);
  });

  test('pre-cancelled scope and synchronous exception leave the queue usable',
      () async {
    final queue = TranslationPreparation(maxActive: 1);
    final scope = TranslationScope()..cancel();
    await expectLater(queue.run(0, scope, () async => 0),
        throwsA(isA<TranslationCancelledException>()));
    await expectLater(
        queue.run<int>(1, TranslationScope(), () {
          throw StateError('Sync');
        }),
        throwsStateError);
    expect(await queue.run(2, TranslationScope(), () async => 2), 2);
  });
}

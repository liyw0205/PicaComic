import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';
import 'package:pica_comic/foundation/page_translation/translation_requests.dart';

void main() {
  Future<void> tick() => Future<void>.delayed(Duration.zero);

  test('one request by default, FIFO, no release before response', () async {
    final queue = TranslationRequests();
    final gate = Completer<void>();
    final sent = <int>[];
    final first = queue.run(() async {
      sent.add(0);
      await gate.future;
    });
    final second = queue.run(() async => sent.add(1));
    await tick();
    expect((queue.active, queue.waiting), (1, 1));
    expect(sent, [0]);
    gate.complete();
    await Future.wait([first, second]);
    expect((queue.active, queue.waiting), (0, 0));
    expect(sent, [0, 1]);
  });

  test('increase wakes waiting requests; decrease never interrupts active ones',
      () async {
    final queue = TranslationRequests();
    final gates = [for (var i = 0; i < 3; i++) Completer<void>()];
    final sent = <int>[];
    final calls = [
      for (var i = 0; i < 3; i++)
        queue.run(() async {
          sent.add(i);
          await gates[i].future;
        })
    ];
    await tick();
    queue.concurrency = 2;
    await tick();
    expect((queue.active, queue.waiting), (2, 1));
    expect(sent, [0, 1]);
    queue.concurrency = 1;
    gates[0].complete();
    await calls[0];
    expect((queue.active, queue.waiting), (1, 1));
    expect(sent, [0, 1]);
    gates[1].complete();
    await calls[1];
    await tick();
    expect(sent, [0, 1, 2]);
    gates[2].complete();
    await calls[2];
    expect(queue.active, 0);
  });

  test('queued cancellation removes only that caller and does not send',
      () async {
    final queue = TranslationRequests();
    final gate = Completer<void>();
    final first = queue.run(() => gate.future);
    final scope = TranslationScope();
    var sent = 0;
    final pending = scope.run(() => queue.run(() async => sent++));
    final assertion =
        expectLater(pending, throwsA(isA<TranslationCancelledException>()));
    scope.cancel();
    await assertion;
    expect((queue.active, queue.waiting, sent), (1, 0, 0));
    gate.complete();
    await first;
  });

  test('active cancellation holds the permit until work safely settles',
      () async {
    final queue = TranslationRequests();
    final gate = Completer<void>();
    final scope = TranslationScope();
    final first = queue.run(() => gate.future, scope: scope);
    await tick();
    var sent = false;
    final second = queue.run(() async => sent = true);
    scope.cancel();
    await tick();
    expect((queue.active, queue.waiting, sent), (1, 1, false));
    gate.complete();
    await Future.wait([first, second]);
    expect(sent, isTrue);
  });

  test('bounded queue and failures release without retrying', () async {
    final queue = TranslationRequests(maxWaiting: 1);
    final gate = Completer<void>();
    final first = queue.run(() => gate.future);
    var sent = 0;
    final second = queue.run<void>(() async {
      sent++;
      throw StateError('429');
    });
    final assertion = expectLater(second, throwsStateError);
    await expectLater(
        queue.run(() async => sent++), throwsA(isA<TranslationBusyError>()));
    gate.complete();
    await first;
    await assertion;
    expect((queue.active, queue.waiting, sent), (0, 0, 1));
    expect(await queue.run(() async => ++sent), 2);
  });

  test('cancel before admission and sync failure leave no permit behind',
      () async {
    final queue = TranslationRequests();
    final scope = TranslationScope()..cancel();
    await expectLater(queue.run(() async {}, scope: scope),
        throwsA(isA<TranslationCancelledException>()));
    await expectLater(
        queue.run<void>(() => throw StateError('sync')), throwsStateError);
    expect((queue.active, queue.waiting), (0, 0));
  });

  test('invalid limits are rejected', () {
    expect(() => TranslationRequests(concurrency: 0), throwsArgumentError);
    expect(() => TranslationRequests(concurrency: 3), throwsArgumentError);
    expect(() => TranslationRequests(maxWaiting: -1), throwsArgumentError);
    final queue = TranslationRequests();
    expect(() => queue.concurrency = 3, throwsArgumentError);
    expect(queue.concurrency, 1);
  });
}

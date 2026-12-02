import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';

void main() {
  late Directory root;
  String getPath() => '${root.path}/tasks.db';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pica-chapter-');
  });
  tearDown(() => root.delete(recursive: true));

  test('completed pages survive failure, rate limiting and retry', () async {
    final attempted = <int>[];
    var failing = true;
    final queue = ChapterTasks(
        getPath(),
        (_) async => (i, send) async {
              send();
              attempted.add(i);
              if (i >= 1 && failing) throw StateError('429');
            });
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 6);
    queue.enqueue('a', 'same chapter', {}, 6);
    await queue.idle;
    final paused = queue.list().single;
    expect((paused.state, paused.done, paused.failed),
        (ChapterState.paused, 1, 3));
    expect(attempted, [0, 1, 2, 3]);
    failing = false;
    queue.resume('a');
    await queue.idle;
    expect(attempted, [0, 1, 2, 3, 4, 5]);
    expect(queue.failedPages('a'), [1, 2, 3]);
    queue.retryPage('a', 3);
    await queue.idle;
    expect(queue.failedPages('a'), [1, 2]);
    queue.resume('a', retryFailures: true);
    await queue.idle;
    expect(attempted, [0, 1, 2, 3, 4, 5, 3, 1, 2]);
    expect(queue.list().single.done, 6);
  });

  test('stop before sending leaves page pending', () async {
    final started = Completer<void>(), resume = Completer<void>();
    var requests = 0;
    final queue = ChapterTasks(
        getPath(),
        (_) async => (i, send) async {
              if (!started.isCompleted) started.complete();
              await resume.future;
              send();
              requests++;
            });
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 2);
    await started.future;
    queue.cancel('a');
    resume.complete();
    await queue.idle;
    expect(requests, 0);
    expect(queue.list().single.state, ChapterState.cancelled);
    queue.resume('a');
    await queue.idle;
    expect(requests, 2);
  });

  test(
      'process recovery resumes unsent pages and quarantines outstanding requests',
      () async {
    final attempted = <int>[];
    Future<ProcessTranslationPage> prepare(ChapterTask task) async =>
        (i, send) async {
          send();
          attempted.add(i);
        };
    final first = ChapterTasks(getPath(), prepare);
    first.setEnabled('source', 'book', true);
    first.enqueue('a', 'a', {}, 3);
    first.pause('a');
    await first.idle;
    first.dispose();
    final interrupted = sqlite3.open(getPath());
    interrupted.execute("UPDATE chapters SET state='running'");
    interrupted.execute("UPDATE work SET state='done' WHERE page=0");
    interrupted.execute("UPDATE work SET state='sending' WHERE page=1");
    interrupted.dispose();
    final restored = ChapterTasks(getPath(), prepare);
    expect(restored.enabled('source', 'book'), isTrue);
    expect(restored.enabled('other', 'book'), isFalse);
    addTearDown(restored.dispose);
    restored.start();
    await restored.idle;
    expect(attempted, [2]);
    expect(restored.list().single.uncertain, 1);
    restored.resume('a', retryFailures: true);
    await restored.idle;
    expect(attempted, [2, 1]);
    expect(restored.list().single.state, ChapterState.finished);
  });

  test('restore pauses running and queued chapters before new requests',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    final requests = <String>[];
    final queue = ChapterTasks(
        getPath(),
        (task) async => (i, send) async {
              if (!started.isCompleted) started.complete();
              await release.future;
              send();
              requests.add(task.id);
            });
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 2);
    await started.future;
    queue.enqueue('b', 'b', {}, 2);
    final paused = queue.pauseForRestore();
    release.complete();
    await paused;
    expect(requests, isEmpty);
    expect(queue.list().map((task) => task.state),
        everyElement(ChapterState.paused));
    queue.resume('a');
    await queue.idle;
    expect(requests, ['a', 'a']);
    expect(queue.list().first.state, ChapterState.paused);
  });

  test(
      'current page selection is dynamic and yields after three priority pages',
      () async {
    final attempted = <int>[];
    final priority = <int>[4, 5, 6, 7];
    final queue = ChapterTasks(
        getPath(),
        (_) async => (i, send) async {
              send();
              attempted.add(i);
              if (i == 0) priority.insert(0, 8);
            },
        priorityPages: (_) => priority);
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 9);
    await queue.idle;
    expect(attempted, [4, 5, 6, 0, 8, 7, 1, 2, 3]);
  });

  test('pause and immediate resume do not revive the old unsent operation',
      () async {
    final started = Completer<void>();
    var requests = 0;
    final queue = ChapterTasks(
        getPath(),
        (_) async => (i, send) async {
              final scope = TranslationScope.current!;
              if (!started.isCompleted) {
                started.complete();
                final cancelled = Completer<void>();
                scope.addListener(cancelled.complete);
                await cancelled.future;
              }
              scope.check();
              send();
              requests++;
            });
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 1);
    await started.future;
    queue.pause('a');
    queue.resume('a');
    await queue.idle;
    expect((requests, queue.list().single.state), (1, ChapterState.finished));
  });

  test('visible chapter can run next without interrupting the active request',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    final attempted = <String>[];
    final queue = ChapterTasks(
        getPath(),
        (task) async => (i, send) async {
              send();
              attempted.add('${task.id}:$i');
              if (attempted.length == 1) {
                started.complete();
                await release.future;
              }
            },
        priorityPages: (task) => task.id == 'b' ? [2] : []);
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 2);
    await started.future;
    queue.enqueue('b', 'b', {}, 3);
    expect(attempted, ['a:0']);
    release.complete();
    await queue.idle;
    expect(attempted, ['a:0', 'b:2', 'b:0', 'b:1', 'a:1']);
    expect(
        queue.list().map((t) => t.state), everyElement(ChapterState.finished));
  });

  test(
      'priority chapter yields after three pages to the oldest background chapter',
      () async {
    final attempted = <String>[];
    final queue = ChapterTasks(
        getPath(),
        (task) async => (i, send) async {
              send();
              attempted.add('${task.id}:$i');
            },
        priorityPages: (task) => task.id == 'b' ? [0, 1, 2, 3, 4] : []);
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 2);
    queue.enqueue('b', 'b', {}, 5);
    await queue.idle;
    expect(attempted, ['b:0', 'b:1', 'b:2', 'a:0', 'b:3', 'b:4', 'a:1']);
  });

  test('busy errors after sending require explicit retry, never pending resume',
      () async {
    final queue = ChapterTasks(
        getPath(),
        (_) async => (i, send) async {
              send();
              throw const TranslationBusyError();
            });
    addTearDown(queue.dispose);
    queue.enqueue('a', 'a', {}, 1);
    await queue.idle;
    expect(queue.list().single.failed, 1);
    queue.resume('a');
    await queue.idle;
    expect(queue.list().single.failed, 1);
  });
}

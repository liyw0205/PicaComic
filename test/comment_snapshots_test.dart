import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comment_snapshots/database.dart';
import 'package:pica_comic/foundation/comment_snapshots/store.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late CommentSnapshotStore store;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('comment-snapshots-');
    App.dataPath = root.path;
  });

  setUp(() {
    store = CommentSnapshotStore('${root.path}/comments.db');
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.closeForRestore();
    final database = File('${root.path}/comments.db');
    if (await database.exists()) await database.delete();
  });

  tearDownAll(() async => root.delete(recursive: true));

  CommentSnapshotPage page(int number, String text,
          {int? maxPage, bool endReached = false}) =>
      CommentSnapshotPage(number, [SavedComment(content: text)],
          maxPage: maxPage, endReached: endReached);

  test('scope keys isolate source, subId, chapter and reply identities', () {
    final base = CommentSnapshotScope.comic('src', 'id');
    final sameTextOtherSource = CommentSnapshotScope.comic('other', 'id');
    final sub = CommentSnapshotScope.comic('src', 'id', subId: 'chapter');
    final chapter = CommentSnapshotScope.chapter('src', 'id', 'chapter');
    final reply = base.reply('thread');

    expect({base, sameTextOtherSource, sub, chapter, reply}, hasLength(5));
    expect(CommentSnapshotScope.fromKey(chapter.key), chapter);
    expect(CommentSnapshotScope.fromKey(sub.key), sub);
    expect(CommentSnapshotScope.fromKey(reply.key), reply);
    expect(
        () => CommentSnapshotScope.fromKey(
            jsonEncode([1, 's', 'c', 'chapter', 'sub', 'chapter', null])),
        throwsFormatException);
    expect(() => CommentSnapshotScope.comic(' ', 'id'), throwsFormatException);
  });

  test('page payload validates schema, nesting and encoded size', () {
    final nested = CommentSnapshotPage(1, [
      SavedComment(
          content: 'parent',
          replies: [SavedComment(content: 'child', id: 'reply')])
    ]);
    expect(CommentSnapshotPage.decode(nested.encode()).comments.single.replies,
        hasLength(1));
    expect(() => CommentSnapshotPage.decode('{"version":1,"page":1}'),
        throwsFormatException);
    expect(
        () => CommentSnapshotPage(
                1, [SavedComment(content: List.filled(100001, 'x').join())])
            .encode(),
        throwsFormatException);
    expect(
        () => CommentSnapshotPage.decode(
            List.filled(CommentSnapshotPage.maxEncodedBytes + 1, ' ').join()),
        throwsFormatException);
    expect(() => CommentSnapshotPage(3, [], maxPage: 2), throwsFormatException);
    expect(CommentSnapshotPage(1, [], maxPage: 0).isTerminal, isTrue);
    expect(() => CommentSnapshotPage(2, [], maxPage: 0), throwsFormatException);
  });

  test('first page creates a complete version and later pages join it',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    final writer = store.begin(scope, title: 'Book');
    expect(await store.savePage(writer, page(2, 'second', maxPage: 2)),
        CommentSnapshotSaveResult.missingFirstPage);
    expect(await store.savePage(writer, page(1, 'first', maxPage: 2)),
        CommentSnapshotSaveResult.saved);
    expect(await store.savePage(writer, page(2, 'second', maxPage: 2)),
        CommentSnapshotSaveResult.saved);

    final snapshot = store.snapshot(scope)!;
    expect(snapshot.savedPageCount, 2);
    expect(snapshot.isComplete, isTrue);
    expect(store.readPage(scope, 2)!.comments.single.content, 'second');
  });

  test('terminal page blocks pagination beyond the saved range', () async {
    final scope = CommentSnapshotScope.comic('src', 'empty');
    final writer = store.begin(scope);
    expect(
        await store.savePage(
            writer, CommentSnapshotPage(1, [], endReached: true)),
        CommentSnapshotSaveResult.saved);
    expect(await store.savePage(writer, page(2, 'unexpected')),
        CommentSnapshotSaveResult.afterTerminalPage);
    expect(store.snapshot(scope)!.isComplete, isTrue);
  });

  test('missing pages are partial and book queries paginate without duplicates',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    final writer = store.begin(scope);
    await store.savePage(writer, page(1, 'first', maxPage: 3));
    await store.savePage(writer, page(3, 'last', maxPage: 3));
    expect(store.snapshot(scope)!.isComplete, isFalse);
    await store.savePage(writer, page(2, 'middle', maxPage: 3));
    expect(store.snapshot(scope)!.isComplete, isTrue);
    await store.savePage(store.begin(scope.reply('thread')), page(1, 'reply'));
    final first = store.forBook('src', 'book', limit: 1).single;
    final next =
        store.forBook('src', 'book', limit: 1, afterKey: first.scope.key);
    expect(next, hasLength(1));
    expect(next.single.scope, isNot(first.scope));
    expect(
        store.forBook('src', 'book', afterKey: next.single.scope.key), isEmpty);
  });

  test('queued writes check current scope after maintenance finishes',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    var current = true;
    final writer = store.begin(scope, isCurrent: () => current);
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() => release.future);
    final saved = store.savePage(writer, page(1, 'late'));
    current = false;
    release.complete();
    await maintenance;
    expect(await saved, CommentSnapshotSaveResult.stale);
    expect(store.snapshot(scope), isNull);
  });

  test('source, reply and subId ranges stay separate in SQLite', () async {
    final scopes = [
      CommentSnapshotScope.comic('src', 'book'),
      CommentSnapshotScope.comic('other', 'book'),
      CommentSnapshotScope.comic('src', 'book', subId: 'thread'),
      CommentSnapshotScope.comic('src', 'book').reply('thread'),
      CommentSnapshotScope.chapter('src', 'book', 'thread'),
    ];
    for (var index = 0; index < scopes.length; index++) {
      await store.savePage(store.begin(scopes[index]), page(1, '$index'));
    }

    expect(store.forBook('src', 'book'), hasLength(4));
    for (var index = 0; index < scopes.length; index++) {
      expect(
          store.readPage(scopes[index], 1)!.comments.single.content, '$index');
    }
  });

  test('new first page atomically replaces all pages from the previous version',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    final old = store.begin(scope, title: 'Old');
    await store.savePage(old, page(1, 'old 1', maxPage: 2));
    await store.savePage(old, page(2, 'old 2', maxPage: 2));

    final replacement = store.begin(scope, title: 'New');
    await store.savePage(replacement, page(1, 'new 1', maxPage: 1));
    expect(store.snapshot(scope)!.title, 'New');
    expect(store.snapshot(scope)!.isComplete, isTrue);
    expect(store.readPage(scope, 2), isNull);
    expect(store.readPage(scope, 1)!.comments.single.content, 'new 1');
    expect(await store.savePage(old, page(3, 'stale')),
        CommentSnapshotSaveResult.stale);
  });

  test('locking blocks replacement until explicitly unlocked', () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    await store.savePage(store.begin(scope, title: 'Saved'), page(1, 'kept'));
    expect(await store.setLocked(scope, true), isTrue);
    final blocked = store.begin(scope, title: 'Refresh');
    expect(await store.savePage(blocked, page(1, 'must not replace')),
        CommentSnapshotSaveResult.locked);
    expect(store.snapshot(scope)!.locked, isTrue);
    expect(store.readPage(scope, 1)!.comments.single.content, 'kept');

    expect(await store.setLocked(scope, false), isTrue);
    await store.savePage(store.begin(scope, title: 'Updated'), page(1, 'new'));
    expect(store.readPage(scope, 1)!.comments.single.content, 'new');
  });

  test('stale lock and delete confirmations preserve the newer writer',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    await store.savePage(store.begin(scope), page(1, 'old'));
    final version = store.snapshot(scope)!.version;
    final writer = store.begin(scope);
    await store.savePage(writer, page(1, 'new'));
    expect(
        await store.setLocked(scope, true, expectedVersion: version), isFalse);
    expect(await store.delete(scope, expectedVersion: version), isFalse);
    expect(await store.savePage(writer, page(2, 'still current')),
        CommentSnapshotSaveResult.saved);
    expect(store.snapshot(scope)!.locked, isFalse);
    expect(store.readPage(scope, 1)!.comments.single.content, 'new');
    expect(store.adjacentPage(scope, 1), 2);
    expect(store.adjacentPage(scope, 2, previous: true), 1);
    expect(store.adjacentPage(scope, 2), isNull);
  });

  test('SQLite failure rolls back replacement and preserves old snapshot',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    await store.savePage(store.begin(scope, title: 'Old'), page(1, 'old'));
    final db = sqlite3.open(store.path);
    db.execute('''CREATE TRIGGER reject_comment_page
      BEFORE INSERT ON pages BEGIN SELECT RAISE(ABORT, 'fixture failure'); END''');
    db.dispose();

    final writer = store.begin(scope, title: 'New');
    await expectLater(store.savePage(writer, page(1, 'new')),
        throwsA(isA<SqliteException>()));
    expect(store.snapshot(scope)!.title, 'Old');
    expect(store.readPage(scope, 1)!.comments.single.content, 'old');
    final retry = sqlite3.open(store.path);
    retry.execute('DROP TRIGGER reject_comment_page');
    retry.dispose();
    expect(await store.savePage(writer, page(1, 'retry')),
        CommentSnapshotSaveResult.saved);
    expect(store.readPage(scope, 1)!.comments.single.content, 'retry');
  });

  test('backup merge preserves local extras and locked or newer snapshots',
      () async {
    final archivePath = '${root.path}/archive.db';
    final archive = CommentSnapshotStore(archivePath);
    final newerScope = CommentSnapshotScope.comic('src', 'newer');
    final lockedScope = CommentSnapshotScope.comic('src', 'locked');
    final incomingScope = CommentSnapshotScope.comic('src', 'incoming');
    final localNewerScope = CommentSnapshotScope.comic('src', 'local-newer');
    try {
      await archive.savePage(archive.begin(newerScope, title: 'Backup newer'),
          page(1, 'backup newer'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(3000));
      await archive.savePage(archive.begin(lockedScope, title: 'Backup locked'),
          page(1, 'backup locked'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(3000));
      await archive.savePage(archive.begin(incomingScope), page(1, 'incoming'));
      await archive.savePage(archive.begin(localNewerScope), page(1, 'older'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(1000));
      archive.closeForRestore();

      await store.savePage(
          store.begin(newerScope, title: 'Local older'), page(1, 'local older'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(1000));
      await store.savePage(store.begin(lockedScope, title: 'Local locked'),
          page(1, 'local locked'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(1000));
      await store.setLocked(lockedScope, true);
      final extraScope = CommentSnapshotScope.comic('src', 'extra');
      await store.savePage(store.begin(extraScope), page(1, 'local extra'));
      await store.savePage(
          store.begin(localNewerScope), page(1, 'local newest'),
          savedAt: DateTime.fromMillisecondsSinceEpoch(4000));

      expect(await store.mergeFrom(archivePath), 2);
      expect(store.readPage(newerScope, 1)!.comments.single.content,
          'backup newer');
      expect(store.readPage(lockedScope, 1)!.comments.single.content,
          'local locked');
      expect(store.snapshot(lockedScope)!.locked, isTrue);
      expect(store.readPage(incomingScope, 1)!.comments.single.content,
          'incoming');
      expect(store.readPage(extraScope, 1)!.comments.single.content,
          'local extra');
      expect(store.readPage(localNewerScope, 1)!.comments.single.content,
          'local newest');
      validateCommentSnapshotDatabaseFile(archivePath);
    } finally {
      archive.closeForRestore();
    }
  });

  test('backup validation rejects a snapshot missing its first page', () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    final writer = store.begin(scope);
    await store.savePage(writer, page(1, 'first', maxPage: 2));
    await store.savePage(writer, page(2, 'last', maxPage: 2));
    final corrupt = sqlite3.open(store.path);
    corrupt.execute('DELETE FROM pages WHERE page=1');
    corrupt.dispose();
    expect(() => validateCommentSnapshotDatabaseFile(store.path),
        throwsFormatException);
  });

  test('restore invalidates existing writers and allows database reopen',
      () async {
    final scope = CommentSnapshotScope.comic('src', 'book');
    final writer = store.begin(scope);
    await store.savePage(writer, page(1, 'before'));
    store.closeForRestore();
    expect(() => store.snapshot(scope), throwsStateError);
    store.reopenForRestore();

    expect(await store.savePage(writer, page(2, 'late')),
        CommentSnapshotSaveResult.stale);
    expect(store.readPage(scope, 1)!.comments.single.content, 'before');
    expect(store.readPage(scope, 2), isNull);
  });
}

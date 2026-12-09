import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  int saves = 0;
  bool failSync = false;
  @override
  Future<void> saveData() async {
    saves++;
    if (failSync) throw StateError('fixture sync failure');
  }
}

const _work = (source: 'jm', id: '42');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late _Store store;
  late String path;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('chapter-read-states-');
    App.dataPath = root.path;
    App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    path = '${temp.path}/local.db';
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(databasePath: path, importLegacy: false);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  test('chapter states have independent storage in the existing marks database',
      () {
    final db = sqlite3.open('$path.marks', mode: OpenMode.readOnly);
    try {
      expect(
          db.select("SELECT name FROM sqlite_master "
              "WHERE type='table' AND name='chapter_read_states'"),
          hasLength(1));
      expect(store.folderNames, isEmpty);
    } finally {
      db.dispose();
    }
  });

  ChapterReadScope stable([WorkKey key = _work, List<String>? ids]) =>
      ChapterReadScope.stable(key, ids ?? ['one', 'two', 'three']);

  void sql(String statement, [List<Object?> params = const []]) {
    final db = sqlite3.open('$path.marks');
    try {
      db.execute(statement, params);
    } finally {
      db.dispose();
    }
  }

  test('scope rejects unknown and duplicate IDs and snapshots mutable inputs',
      () {
    expect(() => stable(_work, ['', 'two']), throwsFormatException);
    expect(() => stable(_work, ['same', 'same']), throwsFormatException);
    expect(() => stable((source: '', id: '42')), throwsFormatException);
    expect(() => stable((source: 'jm', id: ' ')), throwsFormatException);
    final ids = ['one', 'two'];
    final scope = stable(_work, ids);
    ids[0] = 'changed';
    expect(scope.chapterKeys, ['s:one', 's:two']);
    expect(() => scope.chapterKeys.clear(), throwsUnsupportedError);
    final positional = ChapterReadScope.positional(_work, ['one', 'one']);
    expect(positional.chapterKeys.toSet(), hasLength(2));
    expect(positional.chapterKeys, isNot(stable(_work, ['one']).chapterKeys));
  });

  test('stable states follow chapter IDs across reorder insertion and removal',
      () async {
    await store.setChapterReadStates(stable(), [0, 2], read: true);
    final changed = stable(_work, ['new', 'three', 'one']);
    expect(store.chapterReadOverrides(changed), {1: true, 2: true});
    expect(store.chapterReadOverrides(stable(_work, ['two'])), isEmpty);
    await store.init(databasePath: path, importLegacy: false);
    expect(store.chapterReadOverrides(changed), {1: true, 2: true});
  });

  test('positional states require the same complete ordered directory',
      () async {
    final titles = ['same', 'same', 'three'];
    final scope = ChapterReadScope.positional(_work, titles);
    titles[0] = 'changed';
    await store.setChapterReadStates(scope, [1], read: true);
    expect(
        store.chapterReadOverrides(
            ChapterReadScope.positional(_work, ['same', 'same', 'three'])),
        {1: true});
    for (final changed in [
      titles,
      ['three', 'same', 'same'],
      ['same', 'same']
    ]) {
      expect(
          store.chapterReadOverrides(
              ChapterReadScope.positional(_work, changed)),
          isEmpty);
    }
    await store.init(databasePath: path, importLegacy: false);
    expect(store.chapterReadOverrides(scope), {1: true});
  });

  test('source work and chapter namespaces remain separate', () async {
    final key = 'p:${'a' * 64}:1';
    final scope = stable(_work, [key, "quote'_%"]);
    await store.setChapterReadStates(scope, [0, 1], read: true);
    expect(store.chapterReadOverrides(scope), {0: true, 1: true});
    expect(store.chapterReadOverrides(stable((source: 'picacg', id: '42'))),
        isEmpty);
    expect(
        store.chapterReadOverrides(stable((source: 'jm', id: '43'))), isEmpty);
    expect(store.readingMark(_work).isEmpty, isTrue);
    expect(store.folderNames, isEmpty);
  });

  test('empty and invalid selection do not write sync or notify', () async {
    final scope = stable();
    final version = store.chapterReadStatesVersion.value;
    await store.setChapterReadStates(scope, [], read: true);
    await store.setChapterReadStates(stable(_work, []), [], read: true);
    for (final indexes in [
      [0, -1],
      [0, 3]
    ]) {
      expect(() => store.setChapterReadStates(scope, indexes, read: true),
          throwsRangeError);
    }
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(store.chapterReadStatesVersion.value, version);
    expect(store.saves, 0);
  });

  test('batch duplicates write once and the returned projection is immutable',
      () async {
    final scope = stable();
    await store.setChapterReadStates(scope, [2, 0, 2], read: true);
    final result = store.chapterReadOverrides(scope);
    expect(result, {0: true, 2: true});
    expect(() => result[1] = true, throwsUnsupportedError);
    expect(store.saves, 1);
    final db = sqlite3.open('$path.marks', mode: OpenMode.readOnly);
    try {
      expect(db.select('SELECT * FROM chapter_read_states'), hasLength(2));
    } finally {
      db.dispose();
    }
  });

  test('manual states never change history browsing work marks or reminders',
      () async {
    final history = HistoryManager.create();
    await history.init(
        databasePath: '${temp.path}/history.db', importLegacy: false);
    try {
      final entry = History(HistoryType.jmComic, DateTime(2025), 'title', '',
          '', 2, 7, '42', {1, 2});
      await history.addHistory(entry);
      final reading = history.getPage().single.toMap();
      final browsing = history.getPage(browsing: true).single.toMap();
      await store.editReadingMarks([_work], state: ReadingState.finished);
      await store.setChapterReadStates(stable(), [0, 1], read: false);
      expect(history.getPage().single.toMap(), reading);
      expect(history.getPage(browsing: true).single.toMap(), browsing);
      expect(store.readingMark(_work).state, ReadingState.finished);
      expect(store.followUpdateRecord(_work), isNull);
      await store.setChapterReadStates(
          stable((source: 'jm', id: 'unread')), [0],
          read: true);
      expect(history.getPage(), hasLength(1));
      expect(history.getPage(browsing: true), hasLength(1));
    } finally {
      history.close();
    }
  });

  test('database failure rolls back the entire batch without notification',
      () async {
    sql("CREATE TRIGGER fail_second BEFORE INSERT ON chapter_read_states "
        "WHEN NEW.chapter = 's:two' BEGIN "
        "SELECT RAISE(FAIL, 'fixture write failure'); END");
    final version = store.chapterReadStatesVersion.value;
    await expectLater(store.setChapterReadStates(stable(), [0, 1], read: true),
        throwsA(isA<SqliteException>()));
    expect(store.chapterReadOverrides(stable()), isEmpty);
    expect(store.chapterReadStatesVersion.value, version);
    expect(store.saves, 0);
  });

  test('snapshots merge explicit unread and cannot revive older read states',
      () async {
    final scope = stable();
    final snapshot = '${temp.path}/snapshot';
    await store.setChapterReadStates(scope, [0], read: true);
    await store.snapshotTo(snapshot);
    await store.setChapterReadStates(scope, [0], read: false);
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(scope), {0: false});
    await store.init(databasePath: path, importLegacy: false);
    expect(store.chapterReadOverrides(scope), {0: false});
    await store.setChapterReadStates(scope, [0], read: true);
    expect(store.chapterReadOverrides(scope), {0: true});
  });

  test('same-time merge is deterministic and explicit unread wins', () async {
    final scope = stable();
    final snapshot = '${temp.path}/snapshot';
    await store.setChapterReadStates(scope, [0], read: false);
    sql('UPDATE chapter_read_states SET updated_at = 123');
    await store.snapshotTo(snapshot);
    sql('UPDATE chapter_read_states SET is_read = 1');
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(scope), {0: false});
    final other = _Store();
    try {
      await other.init(
          databasePath: '${temp.path}/other.db', importLegacy: false);
      await other.mergeFrom(snapshot);
      final readSnapshot = '${temp.path}/read-snapshot';
      sql('UPDATE chapter_read_states SET is_read = 1');
      await store.snapshotTo(readSnapshot);
      await other.mergeFrom(readSnapshot);
      expect(other.chapterReadOverrides(scope), {0: false});
    } finally {
      other.close();
    }
  });

  test('later actions advance beyond a future imported clock', () async {
    final scope = stable();
    await store.setChapterReadStates(scope, [0], read: true);
    sql('UPDATE chapter_read_states SET updated_at = 9000000000000000');
    final snapshot = '${temp.path}/snapshot';
    await store.snapshotTo(snapshot);
    await store.setChapterReadStates(scope, [0], read: false);
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(scope), {0: false});
    await store.setChapterReadStates(scope, [0], read: true);
    final db = sqlite3.open('$path.marks', mode: OpenMode.readOnly);
    try {
      expect(
          db
              .select('SELECT updated_at FROM chapter_read_states')
              .single['updated_at'],
          9000000000000002);
    } finally {
      db.dispose();
    }
  });

  test('legacy marks snapshots without the new table remain compatible',
      () async {
    await store.setChapterReadStates(stable(), [1], read: false);
    await store.editReadingMarks([_work], state: ReadingState.finished);
    final snapshot = '${temp.path}/old';
    await store.snapshotTo(snapshot);
    final db = sqlite3.open('$snapshot.marks');
    db.execute('DROP TABLE chapter_read_states');
    db.dispose();
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(stable()), {1: false});
    expect(store.readingMark(_work).state, ReadingState.finished);
    await File('$snapshot.marks').delete();
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(stable()), {1: false});
  });

  test('corrupt chapter import rolls back previously merged work and chapters',
      () async {
    final other = _Store();
    final snapshot = '${temp.path}/broken';
    try {
      await other.init(
          databasePath: '${temp.path}/other.db', importLegacy: false);
      await other.editReadingMarks([_work], state: ReadingState.finished);
      await other.setChapterReadStates(stable(), [0], read: true);
      await other.snapshotTo(snapshot);
    } finally {
      other.close();
    }
    final db = sqlite3.open('$snapshot.marks');
    db.execute(
        "INSERT INTO chapter_read_states VALUES ('jm', '42', 's:bad', 9, 1)");
    db.dispose();
    final version = store.chapterReadStatesVersion.value;
    await expectLater(store.mergeFrom(snapshot), throwsFormatException);
    expect(store.chapterReadOverrides(stable()), isEmpty);
    expect(store.readingMark(_work).isEmpty, isTrue);
    expect(store.chapterReadStatesVersion.value, version);
  });

  test('clearing global data keeps unread tombstones against old backups',
      () async {
    await store.setChapterReadStates(stable(), [0, 1], read: true);
    final snapshot = '${temp.path}/snapshot';
    await store.snapshotTo(snapshot);
    await store.clearAll();
    await store.mergeFrom(snapshot);
    expect(store.chapterReadOverrides(stable()), {0: false, 1: false});
  });

  test('queued inputs are copied and later caller mutation is ignored',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final held = DataMaintenance.run(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final selected = [0];
    final write = store.setChapterReadStates(stable(), selected, read: true);
    selected[0] = 2;
    release.complete();
    await held;
    await write;
    expect(store.chapterReadOverrides(stable()), {0: true});
  });

  test('queued writes cannot mutate a different reopened storage owner',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final held = DataMaintenance.run(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final write = store.setChapterReadStates(stable(), [0], read: true);
    final rejected = expectLater(write, throwsStateError);
    await store.init(
        databasePath: '${temp.path}/reopened.db', importLegacy: false);
    release.complete();
    await held;
    await rejected;
    expect(store.chapterReadOverrides(stable()), isEmpty);
    expect(store.saves, 0);
  });

  test('sync failure after commit does not discard successful local states',
      () async {
    store.failSync = true;
    final version = store.chapterReadStatesVersion.value;
    await expectLater(store.setChapterReadStates(stable(), [0], read: false),
        throwsStateError);
    expect(store.chapterReadOverrides(stable()), {0: false});
    expect(store.chapterReadStatesVersion.value, version + 1);
    await store.init(databasePath: path, importLegacy: false);
    expect(store.chapterReadOverrides(stable()), {0: false});
  });

  test('the real favorites backup includes chapter states but not history',
      () async {
    final scope = stable();
    await store.setChapterReadStates(scope, [0], read: true);
    await store.setChapterReadStates(scope, [1], read: false);
    final archive = '${temp.path}/favorites.picadata';
    await exportDataToFile(false, archive,
        categories: {BackupCategory.favorites});
    final directory = Directory('${temp.path}/extracted');
    final manifest = await extractDataBackup(archive, directory);
    expect(manifest['formatVersion'], 2);
    expect(File('${directory.path}/history.db').existsSync(), isFalse);
    final other = _Store();
    try {
      await other.init(
          databasePath: '${temp.path}/other.db', importLegacy: false);
      await other.mergeFrom('${directory.path}/local_favorite.db');
      expect(other.chapterReadOverrides(scope), {0: true, 1: false});
      expect(other.folderNames, isEmpty);
    } finally {
      other.close();
    }
  });

  for (final invalid in <List<Object?>>[
    ['', '42', 's:one', 1, 1],
    ['jm', '', 's:one', 1, 1],
    ['jm', '42', 'unknown', 1, 1],
    ['jm', '42', 's: ', 1, 1],
    ['jm', '42', 'p:${'a' * 64}:0', 1, 1],
    ['jm', '42', 'p:${'a' * 64}:999999999999999999999999', 1, 1],
    ['jm', '42', 's:one', 2, 1],
    ['jm', '42', 's:one', 1, 0],
    ['jm', '42', 's:one', 1, 1.5],
    ['jm', '42', 's:one', 1, 0x7fffffffffffffff],
  ].indexed) {
    test('invalid archived chapter state ${invalid.$1} is rejected', () async {
      final snapshot = '${temp.path}/broken';
      await store.snapshotTo(snapshot);
      final db = sqlite3.open('$snapshot.marks');
      db.execute(
          'INSERT INTO chapter_read_states VALUES (?, ?, ?, ?, ?)', invalid.$2);
      db.dispose();
      await expectLater(store.mergeFrom(snapshot), throwsFormatException);
      expect(store.chapterReadOverrides(stable()), isEmpty);
    });
  }

  test('exhausted imported clocks cannot overflow a write or global clear',
      () async {
    await store.setChapterReadStates(stable(), [0], read: true);
    sql('UPDATE chapter_read_states SET updated_at = 9223372036854775806');
    await expectLater(store.setChapterReadStates(stable(), [1, 0], read: false),
        throwsStateError);
    expect(store.chapterReadOverrides(stable()), {0: true});
    await expectLater(store.clearAll(), throwsStateError);
    expect(store.chapterReadOverrides(stable()), {0: true});
  });
}

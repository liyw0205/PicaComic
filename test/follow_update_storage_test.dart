import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

const _pica = (source: 'picacg', id: '42');
const _jm = (source: 'jm', id: '42');

FollowUpdateSnapshot _snapshot(List<String>? ids,
        {WorkKey key = _pica, String title = 'title'}) =>
    FollowUpdateSnapshot(
        sourceKey: key.source,
        comicId: key.id,
        title: title,
        cover: '',
        chapters: ids?.indexed
            .map((e) => FollowUpdateChapter(
                id: e.$2, title: e.$2, readerEpisode: e.$1 + 1))
            .toList());

FavoriteItem _favorite([FavoriteType type = const FavoriteType(0)]) =>
    FavoriteItem(
        target: '42',
        type: type,
        name: 'title',
        author: '',
        tags: [],
        coverPath: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late _Store store;
  late String path;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('follow-storage-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    path = '${temp.path}/local.db';
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(databasePath: path, importLegacy: false);
    store.createFolder('works');
    await store.addComic('works', _favorite(), null, false);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  Future<bool> check(List<String>? ids,
          {String folder = 'works',
          WorkKey key = _pica,
          DateTime? at,
          String title = 'title'}) =>
      store.applyFollowUpdateCheck(store.followUpdateScope(folder), key,
          snapshot: _snapshot(ids, key: key, title: title), attemptedAt: at);
  FollowUpdateRecord record([WorkKey key = _pica]) =>
      store.followUpdateRecord(key)!;
  void sql(String statement) {
    final db = sqlite3.open('$path.marks');
    try {
      db.execute(statement);
    } finally {
      db.dispose();
    }
  }

  test('first baseline, unchanged checks, shared folders and foreign IDs',
      () async {
    store.createFolder('also');
    await store.addComic('also', _favorite(), null, false);
    await store.addComic('works', _favorite(FavoriteType.jm), null, false);
    final at = DateTime.utc(2026, 12, 3);
    await check(['one'], at: at);
    expect(record().hasReminder, isFalse);
    expect(record().checkedAt, at);
    await check(['one'], folder: 'also');
    expect(record().hasReminder, isFalse);
    await check(['one', 'two'], folder: 'also');
    expect(record().pendingChapterIds, ['two']);
    await check(['other'], key: _jm);
    expect(record(_jm).hasReminder, isFalse);
    expect(record().hasReminder, isTrue);
    await store.init(databasePath: path, importLegacy: false);
    expect(record().pendingChapterIds, ['two']);
    expect(record(_jm).baseline!.chapters!.single.id, 'other');
  });

  test(
      'success after an initial failure establishes a baseline without reminder',
      () async {
    await store.applyFollowUpdateCheck(store.followUpdateScope('works'), _pica,
        error: 'failed');
    expect(record().checkedAt, isNull);
    expect(record().baseline, isNull);
    await check(['one']);
    expect(record().problem, isNull);
    expect(record().hasReminder, isFalse);
    expect(record().checkedAt, isNotNull);
  });

  test(
      'failed and unavailable attempts retain successful time, baseline and reminder',
      () async {
    final success = DateTime.utc(2026, 12, 3, 1);
    final attempt = DateTime.utc(2026, 12, 3, 2);
    await check(['one']);
    await check(['one', 'two'], at: success);
    final before = record();
    await store.applyFollowUpdateCheck(store.followUpdateScope('works'), _pica,
        error: 'timeout', attemptedAt: attempt);
    expect(record().checkedAt, success);
    expect(record().lastAttemptAt, attempt);
    expect(record().notificationToken, before.notificationToken);
    expect(record().pendingChapterIds, ['two']);
    await check(null);
    expect(record().unavailable, isTrue);
    expect(record().problem, isNotEmpty);
    expect(record().baseline!.toJson(), before.baseline!.toJson());
    expect(record().checkedAt, success);
    expect(record().notificationToken, before.notificationToken);
    await check(['one', 'two']);
    expect(record().problem, isNull);
    expect(record().notificationToken, before.notificationToken);
  });

  test(
      'pending chapters accumulate, drop removed IDs and survive unchanged checks',
      () async {
    await check(['one']);
    await check(['one', 'two']);
    final first = record().notificationToken!;
    await check(['one', 'two', 'three']);
    expect(record().pendingChapterIds, ['two', 'three']);
    expect(record().notificationToken, isNot(first));
    await check(['one', 'three']);
    expect(record().pendingChapterIds, ['three']);
    await check(['one']);
    expect(record().pendingChapterIds, isEmpty);
    expect(record().change, FollowUpdateChange.informationChanged);
    expect(record().hasReminder, isTrue);
    final token = record().notificationToken;
    await check(['one']);
    expect(record().notificationToken, token);
  });

  test('old confirmation cannot clear new reminders or change reading data',
      () async {
    final history = HistoryManager.create();
    await history.init(
        databasePath: '${temp.path}/history.db', importLegacy: false);
    try {
      await history.addHistory(History(
          HistoryType.picacg, DateTime(2026), '42', '', '', 1, 7, 'title'));
      await store.editReadingMarks([_pica],
          state: ReadingState.reading, addLabels: ['manual']);
      final reading = history.getAll().single.toMap();
      await check(['one']);
      await check(['one', 'two']);
      final old = record().notificationToken!;
      await check(['one', 'two', 'three']);
      final current = record().notificationToken!;
      expect(await store.confirmFollowUpdate(_pica, old), isFalse);
      expect(record().hasReminder, isTrue);
      expect(await store.confirmFollowUpdate(_jm, current), isFalse);
      expect(await store.confirmFollowUpdate(_pica, current), isTrue);
      expect(record().hasReminder, isFalse);
      expect(record().pendingChapterIds, isEmpty);
      final notified = store.followUpdatesVersion.value;
      expect(await store.confirmFollowUpdate(_pica, current), isFalse);
      expect(store.followUpdatesVersion.value, notified);
      expect(history.getAll().single.toMap(), reading);
      expect(store.readingMark(_pica).state, ReadingState.reading);
      expect(store.readingMark(_pica).labels, ['manual']);
      await check(['one', 'two', 'three', 'four']);
      expect(record().pendingChapterIds, ['four']);
      expect(record().hasReminder, isTrue);
    } finally {
      history.close();
    }
  });

  test('metadata changes create information reminders without new chapters',
      () async {
    await check(['one']);
    await check(['one'], title: 'renamed');
    expect(record().change, FollowUpdateChange.informationChanged);
    expect(record().pendingChapterIds, isEmpty);
    expect(record().hasReminder, isTrue);
    expect(FollowUpdateRecord.fromJson(record().toJson()).toJson(),
        record().toJson());
  });

  test(
      'chapter confirmation retains other unread chapters and rejects old tokens',
      () async {
    await check(['one']);
    await check(['one', 'two', 'three']);
    final token = record().notificationToken!;
    final scope = store.followUpdateScope('works');
    await store.editReadingMarks([_pica], state: ReadingState.reading);
    expect(await store.confirmFollowUpdateChapter(_jm, token, 'two'), isFalse);
    expect(await store.confirmFollowUpdateChapter(_pica, token, 'missing'),
        isFalse);
    expect(
        await store.confirmFollowUpdateChapter(_pica, token, 'two',
            scope: scope),
        isTrue);
    expect(record().pendingChapterIds, ['three']);
    expect(record().hasReminder, isTrue);
    expect(FollowUpdateRecord.fromJson(record().toJson()).pendingChapterIds,
        ['three']);
    final version = store.followUpdatesVersion.value;
    expect(
        await store.confirmFollowUpdateChapter(_pica, token, 'two'), isFalse);
    expect(store.followUpdatesVersion.value, version);
    await check(['one', 'two', 'three', 'four']);
    expect(
        await store.confirmFollowUpdateChapter(_pica, token, 'three'), isFalse);
    final current = record().notificationToken!;
    expect(record().pendingChapterIds, ['three', 'four']);
    expect(await store.confirmFollowUpdateChapter(_pica, current, 'three'),
        isTrue);
    expect(record().hasReminder, isTrue);
    expect(
        await store.confirmFollowUpdateChapter(_pica, current, 'four'), isTrue);
    expect(record().hasReminder, isFalse);
    expect(record().confirmedToken, current);
    expect(store.readingMark(_pica).state, ReadingState.reading);
  });

  test(
      'chapter confirmation checks liveness after waiting and rolls back failures',
      () async {
    await check(['one']);
    await check(['one', 'two', 'three']);
    final token = record().notificationToken!;
    final ready = Completer<void>();
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    var current = true;
    final confirmation = store.confirmFollowUpdateChapter(_pica, token, 'two',
        isCurrent: () => current);
    current = false;
    release.complete();
    await maintenance;
    expect(await confirmation, isFalse);
    final before = record().toJson();
    final version = store.followUpdatesVersion.value;
    sql("CREATE TRIGGER fail_chapter BEFORE UPDATE ON follow_updates BEGIN "
        "SELECT RAISE(ABORT, 'fixture'); END;");
    await expectLater(store.confirmFollowUpdateChapter(_pica, token, 'two'),
        throwsA(isA<SqliteException>()));
    expect(record().toJson(), before);
    expect(store.followUpdatesVersion.value, version);
    sql('DROP TRIGGER fail_chapter');
    final oldScope = store.followUpdateScope('works');
    await store.deleteComicWithTarget('works', '42', FavoriteType.picacg);
    await store.addComic('works', _favorite(), null, false);
    expect(await store.confirmFollowUpdate(_pica, token, scope: oldScope),
        isFalse);
    expect(
        await store.confirmFollowUpdateChapter(_pica, token, 'two',
            scope: oldScope),
        isFalse);
    expect(record().toJson(), before);
  });

  test(
      'folder reads batch beyond 128 keys and exclude other folders and sources',
      () async {
    store.createFolder('other');
    for (var i = 0; i < 130; i++) {
      final item = _favorite()..target = 'batch-$i';
      await store.addComic('works', item, null, false);
    }
    await store.addComic('other', _favorite(FavoriteType.jm), null, false);
    await check(['one'], key: _jm, folder: 'other');
    await check(['one', 'two'], key: _jm, folder: 'other');
    await check(['one']);
    await check(['one', 'two']);
    const last = (source: 'picacg', id: 'batch-129');
    await store.applyFollowUpdateCheck(store.followUpdateScope('works'), last,
        snapshot: _snapshot(['a'], key: last));
    await store.applyFollowUpdateCheck(store.followUpdateScope('works'), last,
        snapshot: _snapshot(['a', 'b'], key: last));
    final folder = store.followUpdateFolder('works');
    expect(folder.scope.works.length, 131);
    expect(folder.records.keys.toSet(), {_pica, last});
    expect(folder.reminders, 2);
    expect(store.followUpdateFolder('other').records.keys, [_jm]);
    expect(store.followUpdateFolder('other').reminders, 1);
    expect(() => folder.records.clear(), throwsUnsupportedError);
    await store.deleteComicWithTarget('works', '42', FavoriteType.picacg);
    expect(store.followUpdateFolder('works').reminders, 1);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
  });

  test('removed and readded favorites reject an earlier scope', () async {
    final scope = store.followUpdateScope('works');
    await store.deleteComicWithTarget('works', '42', FavoriteType.picacg);
    await store.addComic('works', _favorite(), null, false);
    expect(
        await store.applyFollowUpdateCheck(scope, _pica,
            snapshot: _snapshot(['one'])),
        isFalse);
    expect(store.followUpdateRecord(_pica), isNull);
    expect(await check(['one']), isTrue);
  });

  test(
      'rename, folder deletion, reopening and foreign owners invalidate scopes',
      () async {
    final scope = store.followUpdateScope('works');
    await store.rename('works', 'renamed');
    expect(store.isFollowUpdateScopeCurrent(scope), isFalse);
    final renamed = store.followUpdateScope('renamed');
    await store.deleteFolder('renamed');
    expect(
        await store.applyFollowUpdateCheck(renamed, _pica,
            snapshot: _snapshot(['one'])),
        isFalse);
    store.createFolder('works');
    await store.addComic('works', _favorite(), null, false);
    final closing = store.followUpdateScope('works');
    await store.init(databasePath: path, importLegacy: false);
    expect(
        await store.applyFollowUpdateCheck(closing, _pica,
            snapshot: _snapshot(['one'])),
        isFalse);
    final other = _Store();
    try {
      await other.init(databasePath: '${temp.path}/other', importLegacy: false);
      expect(other.isFollowUpdateScopeCurrent(store.followUpdateScope('works')),
          isFalse);
    } finally {
      other.close();
    }
  });

  test('cancellation is checked inside the maintenance queue', () async {
    final ready = Completer<void>();
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    var current = true;
    final queued = store.applyFollowUpdateCheck(
        store.followUpdateScope('works'), _pica,
        snapshot: _snapshot(['one']), isCurrent: () => current);
    current = false;
    release.complete();
    await maintenance;
    expect(await queued, isFalse);
    expect(store.followUpdateRecord(_pica), isNull);
  });

  test(
      'SQLite write and confirmation failures roll back, do not notify and can retry',
      () async {
    await check(['one']);
    final before = record().toJson();
    final version = store.followUpdatesVersion.value;
    const trigger =
        "CREATE TRIGGER fail_update BEFORE UPDATE ON follow_updates BEGIN SELECT RAISE(ABORT, 'fixture'); END;";
    sql(trigger);
    await expectLater(check(['one', 'two']), throwsA(isA<SqliteException>()));
    expect(record().toJson(), before);
    expect(store.followUpdatesVersion.value, version);
    sql('DROP TRIGGER fail_update');
    await check(['one', 'two']);
    final reminder = record().toJson();
    final notified = store.followUpdatesVersion.value;
    sql(trigger);
    await expectLater(
        store.confirmFollowUpdate(_pica, record().notificationToken!),
        throwsA(isA<SqliteException>()));
    expect(record().toJson(), reminder);
    expect(store.followUpdatesVersion.value, notified);
    sql('DROP TRIGGER fail_update');
    expect(await store.confirmFollowUpdate(_pica, record().notificationToken!),
        isTrue);
  });

  test(
      'snapshot imports fill missing records but retain local reminders and confirmations',
      () async {
    await check(['one']);
    await check(['one', 'two']);
    final archive = '${temp.path}/archive';
    await store.snapshotTo(archive);
    final other = _Store();
    try {
      await other.init(
          databasePath: '${temp.path}/merged', importLegacy: false);
      await other.mergeFrom(archive);
      expect(other.followUpdateRecord(_pica)!.pendingChapterIds, ['two']);
      await other.applyFollowUpdateCheck(
          other.followUpdateScope('works'), _pica,
          snapshot: _snapshot(['one', 'two', 'three']));
      final newer = other.followUpdateRecord(_pica)!.toJson();
      await other.mergeFrom(archive);
      expect(other.followUpdateRecord(_pica)!.toJson(), newer);
      await other.confirmFollowUpdate(
          _pica, other.followUpdateRecord(_pica)!.notificationToken!);
      final confirmed = other.followUpdateRecord(_pica)!.toJson();
      await other.mergeFrom(archive);
      expect(other.followUpdateRecord(_pica)!.toJson(), confirmed);
      await other.init(
          databasePath: '${temp.path}/merged', importLegacy: false);
      expect(other.followUpdateRecord(_pica)!.toJson(), confirmed);
    } finally {
      other.close();
    }
  });

  test('old backups without a follow table or sidecar remain compatible',
      () async {
    final archive = '${temp.path}/old';
    await store.snapshotTo(archive);
    final db = sqlite3.open('$archive.marks');
    db.execute('DROP TABLE follow_updates');
    db.dispose();
    await check(['one']);
    await check(['one', 'two']);
    final reminder = record().toJson();
    await store.mergeFrom(archive);
    expect(record().toJson(), reminder);
    await File('$archive.marks').delete();
    await store.mergeFrom(archive);
    expect(record().toJson(), reminder);
  });

  test('corrupt imports roll back earlier follow records and reading marks',
      () async {
    await store.addComic('works', _favorite(FavoriteType.jm), null, false);
    await check(['one']);
    await check(['one'], key: _jm);
    await store.editReadingMarks([_pica], state: ReadingState.finished);
    final archive = '${temp.path}/broken';
    await store.snapshotTo(archive);
    final db = sqlite3.open('$archive.marks');
    final original = jsonDecode(db.select(
        'SELECT record FROM follow_updates WHERE source = ?',
        ['jm']).single['record'] as String) as Map<String, dynamic>;
    original['comicId'] = 'different';
    db.execute('UPDATE follow_updates SET record = ? WHERE source = ?',
        [jsonEncode(original), 'jm']);
    db.dispose();
    final other = _Store();
    try {
      await other.init(databasePath: '${temp.path}/fresh', importLegacy: false);
      final version = other.followUpdatesVersion.value;
      await expectLater(other.mergeFrom(archive), throwsFormatException);
      expect(other.followUpdateRecord(_pica), isNull);
      expect(other.followUpdateRecord(_jm), isNull);
      expect(other.readingMark(_pica).isEmpty, isTrue);
      expect(other.folderNames, isEmpty);
      expect(other.followUpdatesVersion.value, version);
    } finally {
      other.close();
    }
  });

  test('invalid serialized combinations are rejected before import', () async {
    await check(['one']);
    await check(['one', 'two']);
    final valid = record().toJson();
    for (final replacement in <Map<String, Object?>>[
      {'formatVersion': 2},
      {'checkedAt': null},
      {'baseline': null},
      {'lastAttemptAt': '2026-02-30T00:00:00Z'},
      {
        'pendingChapterIds': ['missing']
      },
      {
        'pendingChapterIds': ['two', 'two']
      },
      {'pendingChapterIds': []},
      {'unavailable': true},
      {'problem': ''},
      {'notificationToken': null},
      {'notificationToken': ''},
    ]) {
      expect(() => FollowUpdateRecord.fromJson({...valid, ...replacement}),
          throwsFormatException,
          reason: '$replacement');
    }
  });

  test('clear is atomic and deferred notifications reveal only final reopen',
      () async {
    await check(['one']);
    await check(['one', 'two']);
    final before = record().toJson();
    final observed = <Map<String, Object?>?>[];
    void changed() => observed.add(store.followUpdateRecord(_pica)?.toJson());
    store.followUpdatesVersion.addListener(changed);
    try {
      final resume = store.deferFollowUpdateNotifications();
      final nested = store.deferFollowUpdateNotifications();
      await store.init(
          databasePath: '${temp.path}/intermediate', importLegacy: false);
      nested();
      nested();
      expect(observed, isEmpty);
      await store.init(databasePath: path, importLegacy: false);
      resume();
      resume();
      expect(observed, [before]);
      final scope = store.followUpdateScope('works');
      await store.clearAll();
      expect(store.folderNames, isEmpty);
      expect(store.followUpdateRecord(_pica), isNull);
      expect(store.isFollowUpdateScopeCurrent(scope), isFalse);
      expect(observed.last, isNull);
    } finally {
      store.followUpdatesVersion.removeListener(changed);
    }
  });
}

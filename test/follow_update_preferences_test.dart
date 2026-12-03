import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late _Store store;
  late String path;
  final at = DateTime.utc(2026, 12, 3);
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('follow-preferences-');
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
    await store.init(databasePath: path, importLegacy: false);
    store.createFolder('works');
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    await temp.delete(recursive: true);
  });
  Future<void> configure(
          {String? folder = 'works', bool automatic = true, int hours = 3}) =>
      store.configureFollowUpdates(
          folder: folder, automatic: automatic, intervalHours: hours);

  test('automatic checks default off, validate settings and persist selection',
      () async {
    expect(store.followUpdatePreferences.automatic, isFalse);
    expect(await store.claimAutomaticFollowCheck(at), isNull);
    await expectLater(configure(folder: 'missing'), throwsStateError);
    await expectLater(configure(folder: null), throwsArgumentError);
    await expectLater(configure(hours: 0), throwsArgumentError);
    await expectLater(configure(hours: 169), throwsArgumentError);
    await configure();
    await store.init(databasePath: path, importLegacy: false);
    expect(store.followUpdatePreferences.folder, 'works');
    expect(store.followUpdatePreferences.automatic, isTrue);
    expect(store.followUpdatePreferences.intervalHours, 3);
  });

  test(
      'claims persist across restart, honor exact interval and serialize duplicate triggers',
      () async {
    await configure();
    expect(
        await Future.wait([
          store.claimAutomaticFollowCheck(at),
          store.claimAutomaticFollowCheck(at)
        ]),
        ['works', null]);
    await store.init(databasePath: path, importLegacy: false);
    expect(
        await store.claimAutomaticFollowCheck(
            at.add(const Duration(hours: 3, microseconds: -1))),
        isNull);
    expect(
        await store
            .claimAutomaticFollowCheck(at.subtract(const Duration(hours: 1))),
        isNull);
    expect(
        await store.claimAutomaticFollowCheck(at.add(const Duration(hours: 3))),
        'works');
    await configure(automatic: false);
    expect(
        await store.claimAutomaticFollowCheck(at.add(const Duration(days: 10))),
        isNull);
  });

  test(
      'folder rename follows selection, deletion disables it and clear removes settings',
      () async {
    await configure();
    await store.claimAutomaticFollowCheck(at);
    await store.rename('works', 'renamed');
    expect(store.followUpdatePreferences.folder, 'renamed');
    expect(store.followUpdatePreferences.lastAutomaticAt, at);
    await store.deleteFolder('renamed');
    expect(store.followUpdatePreferences.folder, isNull);
    expect(store.followUpdatePreferences.automatic, isFalse);
    expect(
        await store.claimAutomaticFollowCheck(at.add(const Duration(days: 1))),
        isNull);
    store.createFolder('next');
    await configure(folder: 'next');
    await store.clearAll();
    expect(store.followUpdatePreferences.folder, isNull);
    expect(store.followUpdatePreferences.automatic, isFalse);
  });

  test(
      'failed claim preserves interval, emits no notification and permits retry',
      () async {
    await configure();
    final db = sqlite3.open('$path.marks');
    try {
      db.execute(
          "CREATE TRIGGER fail_claim BEFORE UPDATE ON follow_settings BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
      final version = store.followUpdatesVersion.value;
      await expectLater(
          store.claimAutomaticFollowCheck(at), throwsA(isA<SqliteException>()));
      expect(store.followUpdatePreferences.lastAutomaticAt, isNull);
      expect(store.followUpdatesVersion.value, version);
      db.execute('DROP TRIGGER fail_claim');
      expect(await store.claimAutomaticFollowCheck(at), 'works');
    } finally {
      db.dispose();
    }
  });

  test('failed folder deletion rolls back settings and all folder tables',
      () async {
    await configure();
    final db = sqlite3.open('$path.marks');
    try {
      db.execute(
          "CREATE TRIGGER fail_preferences BEFORE UPDATE ON follow_settings BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
      final version = store.followUpdatesVersion.value;
      await expectLater(
          store.deleteFolder('works'), throwsA(isA<SqliteException>()));
      expect(store.folderNames, ['works']);
      expect(store.followUpdatePreferences.folder, 'works');
      expect(store.followUpdatePreferences.automatic, isTrue);
      expect(store.followUpdatesVersion.value, version);
    } finally {
      db.dispose();
    }
  });

  test(
      'backup imports selection with auto off and preserves existing local preferences',
      () async {
    await configure();
    await store.claimAutomaticFollowCheck(at);
    final backup = '${temp.path}/backup';
    await store.snapshotTo(backup);
    final other = _Store();
    try {
      await other.init(
          databasePath: '${temp.path}/merged', importLegacy: false);
      await other.mergeFrom(backup);
      expect(other.followUpdatePreferences.folder, 'works');
      expect(other.followUpdatePreferences.automatic, isFalse);
      expect(other.followUpdatePreferences.lastAutomaticAt, isNull);
      expect(other.followUpdatePreferences.intervalHours, 3);
      other.createFolder('local');
      await other.configureFollowUpdates(
          folder: 'local', automatic: true, intervalHours: 24);
      await other.mergeFrom(backup);
      expect(other.followUpdatePreferences.folder, 'local');
      expect(other.followUpdatePreferences.automatic, isTrue);
      expect(other.followUpdatePreferences.intervalHours, 24);
    } finally {
      other.close();
    }
  });

  test('old backups without preference tables work, corrupt settings roll back',
      () async {
    await configure();
    final backup = '${temp.path}/backup';
    await store.snapshotTo(backup);
    final db = sqlite3.open('$backup.marks');
    db.execute('UPDATE follow_settings SET interval_hours = 0');
    db.dispose();
    final other = _Store();
    try {
      await other.init(
          databasePath: '${temp.path}/merged', importLegacy: false);
      await expectLater(other.mergeFrom(backup), throwsFormatException);
      expect(other.folderNames, isEmpty);
      expect(other.followUpdatePreferences.folder, isNull);
      final old = sqlite3.open('$backup.marks');
      old.execute('DROP TABLE follow_settings');
      old.dispose();
      await other.mergeFrom(backup);
      expect(other.folderNames, ['works']);
      expect(other.followUpdatePreferences.automatic, isFalse);
    } finally {
      other.close();
    }
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/checker.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

class _Appdata extends Appdata {
  bool failNextWrite = false;
  @override
  Future<void> writeData([bool sync = true]) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('fixture failure after restored databases reopen');
    }
    await super.writeData(sync);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'real category restore keeps unselected and newer data, and rolls back without intermediate notifications',
      () async {
    final root = await Directory.systemTemp.createTemp('follow-restore-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
    SharedPreferences.setMockInitialValues({});
    final data = _Appdata();
    appdata = data;
    data.settings[22] = '${root.path}/downloads';
    data.settings[96] = '0';
    data.settings = SettingsSchema.decode(data.settings, Appdata().settings);
    final store = _Store();
    final history = HistoryManager.create();
    LocalFavoritesManager.cache = store;
    HistoryManager.cache = history;
    final cookies = SingleInstanceCookieJar('${root.path}/cookies.db');
    const key = (source: 'picacg', id: '42');
    final observed = <Map<String, Object?>?>[];
    void changed() => observed.add(store.followUpdateRecord(key)?.toJson());
    Future<void> check(int chapters) => store
        .applyFollowUpdateCheck(store.followUpdateScope('works'), key,
            snapshot: FollowUpdateSnapshot(
                sourceKey: key.source,
                comicId: key.id,
                title: 'title',
                cover: '',
                chapters: List.generate(
                    chapters,
                    (i) => FollowUpdateChapter(
                        id: '$i', title: '$i', readerEpisode: i + 1))))
        .then((_) {});
    Future<void> favorite() async {
      store.createFolder('works');
      await store.addComic(
          'works',
          FavoriteItem(
              target: '42',
              type: FavoriteType.picacg,
              name: 'title',
              author: '',
              tags: [],
              coverPath: ''),
          null,
          false);
    }

    try {
      await store.init(importLegacy: false);
      await history.init(importLegacy: false);
      await JsEngine().init(throwOnError: true);
      await DownloadManager().init();
      await favorite();
      await check(1);
      await check(2);
      await store.configureFollowUpdates(
          folder: 'works', automatic: true, intervalHours: 6);
      final archive = '${root.path}/follow.picadata';
      await exportDataToFile(false, archive, categories: {
        BackupCategory.favorites,
        BackupCategory.settings,
        BackupCategory.browsing,
      });
      final old = store.followUpdateRecord(key)!.toJson();
      await check(3);
      final newer = store.followUpdateRecord(key)!.toJson();
      store.followUpdatesVersion.addListener(changed);
      expect(
          await importDataResult(archive, chooseCategories: (_) async {
            expect(FollowUpdateChecker.instance.pausedForRestore, isTrue);
            return {BackupCategory.browsing};
          }),
          DataImportResult.imported);
      expect(store.followUpdateRecord(key)!.toJson(), newer);
      expect(observed, isEmpty);
      expect(store.followUpdatePreferences.automatic, isTrue);
      expect(FollowUpdateChecker.instance.pausedForRestore, isFalse);
      expect(
          await importDataResult(archive,
              chooseCategories: (_) async => {BackupCategory.favorites}),
          DataImportResult.imported);
      expect(store.followUpdateRecord(key)!.toJson(), newer);
      expect(observed, [newer]);

      await store.clearAll();
      observed.clear();
      final before = data.settings.toList();
      data.failNextWrite = true;
      expect(
          await importDataResult(archive,
              chooseCategories: (_) async =>
                  {BackupCategory.favorites, BackupCategory.settings}),
          DataImportResult.failed);
      expect(store.followUpdateRecord(key), isNull);
      expect(store.folderNames, isEmpty);
      expect(data.settings, before);
      expect(observed, [null]);
      expect(store.followUpdatePreferences.folder, isNull);
      expect(store.followUpdatePreferences.automatic, isFalse);
      expect(FollowUpdateChecker.instance.pausedForRestore, isFalse);
      expect(
          File('${root.path}/data-restore/journal.json').existsSync(), isFalse);

      observed.clear();
      expect(
          await importDataResult(archive,
              chooseCategories: (_) async => {BackupCategory.favorites}),
          DataImportResult.imported);
      expect(store.followUpdateRecord(key)!.toJson(), old);
      expect(observed, [old]);
      expect(store.followUpdatePreferences.folder, 'works');
      expect(store.followUpdatePreferences.automatic, isFalse);
      expect(store.followUpdatePreferences.intervalHours, 6);
      expect(store.folderNames, isEmpty);
      await favorite();
      final staleScope = store.followUpdateScope('works');
      expect(
          await importDataResult(archive,
              chooseCategories: (_) async => {BackupCategory.favorites}),
          DataImportResult.imported);
      expect(store.isFollowUpdateScopeCurrent(staleScope), isFalse);
    } finally {
      store.followUpdatesVersion.removeListener(changed);
      await DataMaintenance.waitForIdle();
      await DownloadManager().dispose();
      JsEngine().dispose();
      cookies.dispose();
      store.close();
      history.close();
      LocalFavoritesManager.cache = null;
      HistoryManager.cache = null;
      await root.delete(recursive: true);
    }
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalFavoritesManager store;
  LocalFavoritesManager? previousStore;
  late SecretStore previousSecrets;
  late String previousSync;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('eh-subtitle-backup-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
    SharedPreferences.setMockInitialValues({});
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    previousSecrets = SecretStoreRegistry.instance;
    SecretStoreRegistry.configure(MemorySecretStore());
    previousStore = LocalFavoritesManager.cache;
    store = LocalFavoritesManager.create();
    LocalFavoritesManager.cache = store;
    await store.init(importLegacy: false);
  });

  tearDownAll(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = previousStore;
    SecretStoreRegistry.configure(previousSecrets);
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  test(
      'favorites-only archive restores Japanese subtitle through production flow',
      () async {
    store.createFolder('Favorites');
    final item = FavoriteItem(
      target: 'https://e-hentai.org/g/42/token/',
      name: 'Translated title',
      author: 'Uploader',
      subtitle: '日本語の副題',
      type: FavoriteType.ehentai,
      tags: ['language:japanese'],
      coverPath: '',
    )..time = '2026-01-01 00:00:00';
    await store.addComic('Favorites', item, 7, false);
    final archive = '${root.path}/favorites.picadata';
    await exportDataToFile(false, archive,
        categories: {BackupCategory.favorites});
    final extracted = Directory('${root.path}/extracted');
    await extractDataBackup(archive, extracted);
    final snapshot = sqlite3.open('${extracted.path}/local_favorite.db',
        mode: OpenMode.readOnly);
    try {
      expect(snapshot.select('select subtitle from Favorites;').single[0],
          item.subtitle);
    } finally {
      snapshot.dispose();
    }
    final fixture = sqlite3.open('${root.path}/local_favorite.db');
    fixture.execute('update Favorites set subtitle = null;');
    fixture.dispose();
    await store.addComic(
        'Favorites',
        FavoriteItem(
          target: 'keep',
          name: 'Local only',
          author: 'Author',
          type: FavoriteType.picacg,
          tags: [],
          coverPath: '',
        ),
        null,
        false);
    expect(
        await importDataResult(archive, chooseCategories: (available) async {
          expect(available, {BackupCategory.favorites});
          return available;
        }),
        DataImportResult.imported);
    final restored = store.search('副題', folder: 'Favorites').single.comic;
    expect(restored.subtitle, item.subtitle);
    expect(restored.author, item.author);
    expect(restored.time, item.time);
    expect(store.count('Favorites'), 2);
    final persisted =
        sqlite3.open('${root.path}/local_favorite.db', mode: OpenMode.readOnly);
    try {
      expect(
          persisted.select(
              'select display_order from Favorites where target = ?;',
              [item.target]).single[0],
          7);
    } finally {
      persisted.dispose();
    }
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/ehentai/eh_gallery_page.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';
import 'package:sqlite3/sqlite3.dart';

class _GalleryNetwork extends Fake implements EhNetwork {
  _GalleryNetwork(this.gallery);
  final Gallery gallery;
  int loads = 0;

  @override
  Future<String> getCookies(bool setNW, [String? url]) async => '';

  @override
  Future<Res<Gallery>> getGalleryInfo(String link, [bool setNW = true]) async {
    loads++;
    return Res(gallery);
  }
}

class _NoCover extends Fake implements ImageManager {
  int calls = 0;

  @override
  Stream<DownloadProgress> getImage(String url,
      [Map<String, String>? headers]) {
    calls++;
    return const Stream.empty();
  }
}

Gallery gallery({String? subtitle = '日本語の副題'}) => Gallery(
      'Translated title',
      'Manga',
      '2026-12-09',
      'Uploader',
      4,
      null,
      'https://example.invalid/cover.jpg',
      {
        'language': ['japanese']
      },
      [],
      null,
      false,
      'https://e-hentai.org/g/42/token/',
      '12',
      20,
      [],
      'jpg',
      100,
      subtitle,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dataRoot;
  late Directory root;
  late String previousSync;
  late LocalFavoritesManager store;

  setUpAll(() async {
    dataRoot = await Directory.systemTemp.createTemp('eh-favorite-data-');
    App.dataPath = dataRoot.path;
  });

  tearDownAll(() => dataRoot.delete(recursive: true));

  setUp(() async {
    root = await dataRoot.createTemp('case-');
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    store = LocalFavoritesManager.create();
    await store.init(
        databasePath: '${root.path}/favorites.db', importLegacy: false);
    store.createFolder('Favorites');
    await DataMaintenance.waitForIdle();
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  test('EH detail retains its Japanese title separately from the uploader', () {
    final item = FavoriteItem.fromEhentai(gallery().toBrief());
    expect(item.name, 'Translated title');
    expect(item.author, 'Uploader');
    expect(item.toJson()['subtitle'], '日本語の副題');
    final restored = FavoriteItem.fromJson(item.toJson());
    expect(restored.toJson()['subtitle'], '日本語の副題');
  });

  test('EH favorite search matches the subtitle in folder and global scopes',
      () async {
    final item = FavoriteItem.fromEhentai(gallery().toBrief());
    await store.addComic('Favorites', item, null, false);
    expect(store.search('副題', folder: 'Favorites').single.comic.target,
        item.target);
    expect(store.search('日本語').single.comic.author, 'Uploader');
    expect(store.search('Uploader').single.comic.target, item.target);
    expect(store.search('Translated 副題').single.comic.target, item.target);
    expect(store.search('%'), isEmpty);
  });

  test('missing and blank subtitles are compatible with old JSON', () {
    final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
    expect(old.subtitle, isNull);
    expect(FavoriteItem.fromJson(old.toJson()).subtitle, isNull);
    expect(
        FavoriteItem.fromJson({...old.toJson(), 'subtitle': ' \n '}).subtitle,
        isNull);
    expect(gallery().toBrief().subTitle, 'Uploader');
  });

  test('subtitle is persisted across database reopen and JSON folder import',
      () async {
    final item = FavoriteItem.fromEhentai(gallery().toBrief())
      ..time = '2026-01-01 00:00:00';
    await store.addComic('Favorites', item, 7, false);
    await store.init(
        databasePath: '${root.path}/favorites.db', importLegacy: false);
    expect(
        store.getComic('Favorites', item.target, item.type).subtitle, '日本語の副題');
    expect(store.getComic('Favorites', item.target, item.type).time, item.time);
    final input = File('${root.path}/favorites.json');
    await input.writeAsString(jsonEncode({
      'Imported': [item.toJson()]
    }));
    await store.mergeLegacyJson(input.path);
    expect(store.search('副題', folder: 'Imported').single.comic.subtitle,
        item.subtitle);
    final exported = store.folderToJsonString('Favorites');
    expect((await store.loadFolderData(exported)).$1, isFalse);
    expect(store.getAllComics('Favorites0').single.subtitle, item.subtitle);
  });

  for (final existingSubtitle in [false, true]) {
    test(
        'legacy key migration retains ${existingSubtitle ? 'known' : 'missing'} subtitle',
        () async {
      final path = '${root.path}/legacy.db';
      final old = sqlite3.open(path);
      try {
        old.execute('''
          create table Legacy(target text primary key, name text, author text,
            type int, tags text, cover_path text, time text, display_order int
            ${existingSubtitle ? ', subtitle text' : ''});
        ''');
        old.execute('''
          insert into Legacy(target, name, author, type, tags, cover_path,
            time, display_order ${existingSubtitle ? ', subtitle' : ''})
          values(?, ?, ?, ?, ?, ?, ?, ? ${existingSubtitle ? ', ?' : ''});
        ''', [
          gallery().link,
          'Legacy',
          'Uploader',
          FavoriteType.ehentai.key,
          'language:japanese',
          '',
          '2026-01-01 00:00:00',
          7,
          if (existingSubtitle) '日本語の副題',
        ]);
      } finally {
        old.dispose();
      }
      await store.init(databasePath: path, importLegacy: false);
      final item = store.getAllComics('Legacy').single;
      expect(item.subtitle, existingSubtitle ? '日本語の副題' : null);
      expect(item.author, 'Uploader');
      expect(item.time, '2026-01-01 00:00:00');
      final migrated = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        expect(
            migrated.select('select display_order from Legacy;').single[0], 7);
        expect(migrated.select('PRAGMA user_version;').single[0], 2);
      } finally {
        migrated.dispose();
      }
      await store
          .fillMissingSubtitle(FavoriteItem.fromEhentai(gallery().toBrief()));
      expect(store.search('副題').single.comic.target, item.target);
    });
  }

  test('old read-only SQLite snapshot is merged without modifying the source',
      () async {
    final path = '${root.path}/old-snapshot.db';
    final old = sqlite3.open(path);
    old.execute('''
      create table Legacy(target text, name text, author text, type int,
        tags text, cover_path text, time text, display_order int,
        primary key(target, type));
    ''');
    old.execute('insert into Legacy values (?, ?, ?, ?, ?, ?, ?, ?);', [
      gallery().link,
      'Legacy',
      'Uploader',
      FavoriteType.ehentai.key,
      '',
      '',
      '2026-01-01 00:00:00',
      7,
    ]);
    old.dispose();
    final bytes = await File(path).readAsBytes();
    await store.mergeFrom(path);
    expect(store.getAllComics('Legacy').single.subtitle, isNull);
    expect(await File(path).readAsBytes(), bytes);
  });

  test('duplicate add only fills missing subtitle without changing metadata',
      () async {
    final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief())
      ..time = '2026-01-01 00:00:00';
    await store.addComic('Favorites', old, 7, false);
    final known = FavoriteItem.fromEhentai(gallery().toBrief())
      ..name = 'Do not replace'
      ..time = '2026-12-01 00:00:00';
    final previousImages = ImageManager.cache;
    final images = _NoCover();
    ImageManager.cache = images;
    try {
      await store.addComic('Favorites', known, 99);
      expect(images.calls, 0);
    } finally {
      ImageManager.cache = previousImages;
    }
    await store.addComic('Favorites', old, null, false);
    final item = store.getComic('Favorites', old.target, old.type);
    expect(item.subtitle, known.subtitle);
    expect(item.name, old.name);
    expect(item.time, old.time);
    expect(store.count('Favorites'), 1);
    final db =
        sqlite3.open('${root.path}/favorites.db', mode: OpenMode.readOnly);
    try {
      expect(db.select('select display_order from Favorites;').single[0], 7);
    } finally {
      db.dispose();
    }
  });

  test('snapshot merge preserves known subtitles against old or blank metadata',
      () async {
    final source = LocalFavoritesManager.create();
    final item = FavoriteItem.fromEhentai(gallery().toBrief())
      ..time = '2026-06-01 00:00:00';
    await store.addComic('Favorites', item, 7, false);
    try {
      await source.init(
          databasePath: '${root.path}/source.db', importLegacy: false);
      source.createFolder('Favorites');
      final remote = FavoriteItem.fromEhentai(gallery(subtitle: ' ').toBrief())
        ..time = '2026-12-01 00:00:00';
      await source.addComic('Favorites', remote, null, false);
      final archive = '${root.path}/unknown.db';
      await source.snapshotTo(archive);
      await store.mergeFrom(archive);
      expect(store.getComic('Favorites', item.target, item.type).subtitle,
          item.subtitle);
      remote.subtitle = '古い副題';
      remote.time = '2026-01-01 00:00:00';
      source.updateInfo('Favorites', remote);
      final stale = '${root.path}/stale.db';
      final fixture = sqlite3.open('${root.path}/source.db');
      fixture.execute('update Favorites set time = ?;', [remote.time]);
      fixture.dispose();
      await source.snapshotTo(stale);
      await store.mergeFrom(stale);
      expect(store.getComic('Favorites', item.target, item.type).subtitle,
          item.subtitle);
      remote.subtitle = '新しい副題';
      final newer = sqlite3.open('${root.path}/source.db');
      newer.execute('update Favorites set subtitle = ?, time = ?;',
          [remote.subtitle, '2026-12-31 00:00:00']);
      newer.dispose();
      final fresh = '${root.path}/fresh.db';
      await source.snapshotTo(fresh);
      await store.mergeFrom(fresh);
      expect(store.getComic('Favorites', item.target, item.type).subtitle,
          remote.subtitle);
    } finally {
      source.close();
    }
  });

  for (final time in ['2026-01-01 00:00:00', '2026-06-01 00:00:00']) {
    test('known subtitle enriches a missing record from branch time $time',
        () async {
      final local = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief())
        ..time = '2026-06-01 00:00:00';
      await store.addComic('Favorites', local, null, false);
      final source = LocalFavoritesManager.create();
      try {
        await source.init(
            databasePath: '${root.path}/branch.db', importLegacy: false);
        source.createFolder('Favorites');
        final known = FavoriteItem.fromEhentai(gallery().toBrief())
          ..time = time;
        await source.addComic('Favorites', known, null, false);
        final archive = '${root.path}/branch-snapshot.db';
        await source.snapshotTo(archive);
        await store.mergeFrom(archive);
        final item = store.getComic('Favorites', local.target, local.type);
        expect(item.subtitle, known.subtitle);
        expect(item.time, local.time);
      } finally {
        source.close();
      }
    });
  }

  test(
      'actual EH detail favorite lookup backfills only existing matching works',
      () async {
    final previous = LocalFavoritesManager.cache;
    LocalFavoritesManager.cache = store;
    try {
      final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
      await store.addComic('Favorites', old, null, false);
      store.createFolder('Other');
      await store.addComic(
          'Other',
          FavoriteItem(
            target: old.target,
            name: 'Other source',
            author: 'Other',
            coverPath: '',
            tags: [],
            type: FavoriteType.picacg,
          ),
          null,
          false);
      final page = EhGalleryPage.fromLink(old.target);
      expect(await page.loadFavorite(gallery()..favorite = true), isTrue);
      expect(
          store.getComic('Favorites', old.target, old.type).subtitle, '日本語の副題');
      expect(store.getAllComics('Other').single.subtitle, isNull);
      final uncollected = gallery()..link = 'https://e-hentai.org/g/99/token/';
      expect(await page.loadFavorite(uncollected), isFalse);
      expect(store.count('Favorites'), 1);
    } finally {
      LocalFavoritesManager.cache = previous;
    }
  });

  test('multiple-folder subtitle enrichment rolls back and can be retried',
      () async {
    final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
    await store.addComic('Favorites', old, null, false);
    store.createFolder('Other');
    await store.addComic('Other', old, null, false);
    final fixture = sqlite3.open('${root.path}/favorites.db');
    try {
      fixture.execute('''
        create trigger reject_subtitle before update of subtitle on Other
        begin select raise(abort, 'fixture failure'); end;
      ''');
      await expectLater(
          store.fillMissingSubtitle(
              FavoriteItem.fromEhentai(gallery().toBrief())),
          throwsA(isA<SqliteException>()));
      expect(store.getAllComics('Favorites').single.subtitle, isNull);
      expect(store.getAllComics('Other').single.subtitle, isNull);
      fixture.execute('drop trigger reject_subtitle;');
      await store
          .fillMissingSubtitle(FavoriteItem.fromEhentai(gallery().toBrief()));
      expect(store.search('副題').length, 2);
      expect(DataMaintenance.lastStats!.syncRequests, 1);
    } finally {
      fixture.dispose();
    }
  });

  test('queued enrichment cannot write a reopened database', () async {
    final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
    await store.addComic('Favorites', old, null, false);
    final entered = Completer<void>();
    final release = Completer<void>();
    final busy = DataMaintenance.run(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final known = FavoriteItem.fromEhentai(gallery().toBrief());
    final pending = store.fillMissingSubtitle(known);
    known.subtitle = 'Do not use this mutation';
    await store.init(
        databasePath: '${root.path}/reopened.db', importLegacy: false);
    release.complete();
    await busy;
    await pending;
    expect(store.folderNames, isEmpty);
  });

  test('queued enrichment snapshots the original subtitle', () async {
    final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
    await store.addComic('Favorites', old, null, false);
    final entered = Completer<void>();
    final release = Completer<void>();
    final busy = DataMaintenance.run(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final known = FavoriteItem.fromEhentai(gallery().toBrief());
    final pending = store.fillMissingSubtitle(known);
    known.subtitle = 'Do not use this mutation';
    release.complete();
    await busy;
    await pending;
    expect(store.getAllComics('Favorites').single.subtitle, '日本語の副題');
  });

  test(
      'enrichment is idempotent and unknown updates do not erase a known title',
      () async {
    final known = FavoriteItem.fromEhentai(gallery().toBrief());
    await store.addComic('Favorites', known, null, false);
    await store.fillMissingSubtitle(known);
    expect(DataMaintenance.lastStats!.syncRequests, 0);
    store.updateInfo('Favorites',
        FavoriteItem.fromEhentai(gallery(subtitle: ' ').toBrief()));
    expect(store.getAllComics('Favorites').single.subtitle, known.subtitle);
  });

  test('explicit EH favorite info refresh keeps the Japanese title', () async {
    final previousStore = LocalFavoritesManager.cache;
    final previousNetwork = EhNetwork.cache;
    final network = _GalleryNetwork(gallery());
    LocalFavoritesManager.cache = store;
    EhNetwork.cache = network;
    try {
      final old = FavoriteItem.fromEhentai(gallery(subtitle: null).toBrief());
      await store.addComic('Favorites', old, null, false);
      expect(await old.updateInfo('Favorites'), isTrue);
      expect(network.loads, 1);
      expect(store.getAllComics('Favorites').single.subtitle, '日本語の副題');
    } finally {
      LocalFavoritesManager.cache = previousStore;
      EhNetwork.cache = previousNetwork;
    }
  });
}

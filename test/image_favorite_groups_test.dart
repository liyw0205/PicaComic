import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String path;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pica_image_groups_');
    path = '${directory.path}/history.db';
    await HistoryManager().init(databasePath: path, importLegacy: false);
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    HistoryManager().close();
    await directory.delete(recursive: true);
  });

  void write(void Function(Database db) operation) {
    final db = sqlite3.open(path);
    try {
      operation(db);
    } finally {
      db.dispose();
    }
  }

  void insert(String id, int page,
      {String title = 'Title', String? time, String? other}) {
    write((db) => db.execute(
          'insert into image_favorites values (?, ?, ?, ?, ?, ?);',
          [
            id,
            title,
            'image-$page.jpg',
            1,
            page,
            other ?? jsonEncode({if (time != null) 'favoriteTime': time})
          ],
        ));
  }

  Future<List<ImageFavoriteGroup>> all(ImageFavoriteGroupQuery query,
      {int limit = 2}) async {
    final result = <ImageFavoriteGroup>[];
    ImageFavoriteGroupCursor? cursor;
    do {
      final page = await ImageFavoriteManager.getGroups(
          query: query, limit: limit, after: cursor);
      result.addAll(page.items);
      cursor = page.nextCursor;
    } while (cursor != null);
    expect(result.map((group) => group.key).toSet().length, result.length);
    return result;
  }

  test('groups the whole database, separates sources and pages within a book',
      () async {
    write((db) {
      for (var page = 1; page <= 145; page++) {
        db.execute('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
            ['nhentai-42', 'Same title', '$page.jpg', 1, page, '{}']);
      }
    });
    insert('jm-42', 1, title: 'Same title');
    insert('unknown-42', 1);
    insert('unknown-42', 2);
    final groups = await ImageFavoriteManager.getGroups();
    expect(groups.totalCount, 4);
    final nh = groups.items
        .singleWhere((group) => group.identity?.sourceKey == 'nhentai');
    expect(nh.count, 145);
    expect(nh.representative.page, 145);
    expect(nh.latestCollection, isNull);
    final images = <ImageFavorite>[];
    int? cursor;
    do {
      final page = await ImageFavoriteManager.getGroupImages(nh.key,
          limit: 17, afterRowId: cursor);
      expect(page.items.length, lessThanOrEqualTo(17));
      images.addAll(page.items);
      cursor = page.nextCursor;
    } while (cursor != null);
    expect(images.map((image) => image.page),
        List.generate(145, (index) => 145 - index));
    expect(images.every((image) => image.id == 'nhentai-42'), isTrue);
  });

  test('search matches any saved title without truncating group counts',
      () async {
    insert('nhentai-42', 1, title: 'Old title');
    insert('nhentai-42', 2, title: 'New name');
    insert('nhentai-42', 3, title: 'New name');
    insert('jm-42', 1, title: 'Other');
    final page = await ImageFavoriteManager.getGroups(
        query: const ImageFavoriteGroupQuery(keyword: ' OLD '));
    expect(page.totalCount, 1);
    expect(page.items.single.count, 3);
    expect(page.items.single.title, 'New name');
  });

  test(
      'time and count conditions intersect and exclude unknown time only '
      'when a time condition is active', () async {
    insert('nhentai-1', 1, time: '2026-11-02T00:00:00Z');
    insert('nhentai-1', 2, time: '2026-12-02T08:00:00+08:00');
    insert('nhentai-2', 1, time: '2026-12-02T00:00:00Z');
    insert('nhentai-3', 1, time: '2026-10-01T00:00:00Z');
    insert('nhentai-3', 2, time: '2026-10-02T00:00:00Z');
    insert('nhentai-4', 1, time: 'broken');
    insert('nhentai-4', 2);
    final page = await ImageFavoriteManager.getGroups(
        query: ImageFavoriteGroupQuery(
      minImages: 2,
      maxImages: 2,
      since: DateTime.utc(2026, 12, 2),
      until: DateTime.utc(2026, 12, 2),
    ));
    expect(page.items.single.identity?.comicId, '1');
    expect(page.items.single.earliestCollection, DateTime.utc(2026, 11, 2));
    expect(page.items.single.latestCollection, DateTime.utc(2026, 12, 2));
    final countsOnly = await ImageFavoriteManager.getGroups(
        query: const ImageFavoriteGroupQuery(minImages: 2));
    expect(countsOnly.totalCount, 3);
    expect(countsOnly.items.last.identity?.comicId, '4');
    expect(
        (await ImageFavoriteManager.getGroups(
                query:
                    const ImageFavoriteGroupQuery(minImages: 3, maxImages: 1)))
            .items,
        isEmpty);
  });

  test('all sorts use stable keyset ties and put unknown times last', () async {
    insert('nhentai-a', 1, title: 'Zulu', time: '2026-12-02T00:00:00Z');
    insert('nhentai-a', 2, title: 'Zulu', time: '2026-10-01T00:00:00Z');
    insert('nhentai-b', 1, title: 'alpha', time: '2026-12-01T00:00:00Z');
    insert('nhentai-c', 1, title: 'ALPHA', time: '2026-12-01T00:00:00Z');
    insert('nhentai-d', 1, title: 'Beta');
    insert('nhentai-e', 1, title: 'Beta');
    final expected = {
      ImageFavoriteGroupSort.newest: ['a', 'b', 'c', 'd', 'e'],
      ImageFavoriteGroupSort.oldest: ['a', 'b', 'c', 'd', 'e'],
      ImageFavoriteGroupSort.title: ['b', 'c', 'd', 'e', 'a'],
      ImageFavoriteGroupSort.mostImages: ['a', 'b', 'c', 'd', 'e'],
      ImageFavoriteGroupSort.leastImages: ['b', 'c', 'd', 'e', 'a'],
    };
    for (final sort in ImageFavoriteGroupSort.values) {
      final groups = await all(ImageFavoriteGroupQuery(sort: sort), limit: 1);
      expect(groups.map((group) => group.identity?.comicId), expected[sort]);
    }
    final first = await ImageFavoriteManager.getGroups(limit: 1);
    expect(
        () => ImageFavoriteManager.getGroups(
            after: first.nextCursor,
            query: const ImageFavoriteGroupQuery(keyword: 'changed')),
        throwsArgumentError);
  });

  test(
      'external SQL writes invalidate cached identity, time and title '
      'without requiring a connection-local Dart function', () async {
    insert('unknown-42', 1);
    expect(
        (await ImageFavoriteManager.getGroups()).items.single.identity, isNull);
    write(
        (db) => db.execute('update image_favorites set title = ?, other = ?;', [
              'Updated',
              jsonEncode({
                'sourceKey': 'custom',
                'comicId': 'real-42',
                'favoriteTime': '2026-12-02T00:00:00Z'
              })
            ]));
    final updated = (await ImageFavoriteManager.getGroups()).items.single;
    expect(updated.identity?.sourceKey, 'custom');
    expect(updated.identity?.comicId, 'real-42');
    expect(updated.title, 'Updated');
    expect(updated.latestCollection, DateTime.utc(2026, 12, 2));
    write((db) => db.execute('delete from image_favorites;'));
    insert('jm-42', 1, title: 'Replacement');
    final replaced = (await ImageFavoriteManager.getGroups()).items.single;
    expect(replaced.identity?.sourceKey, 'jm');
    expect(replaced.latestCollection, isNull);
    expect(
        await ImageFavoriteManager.getGroupImages(updated.key),
        isA<ImageFavoritePage>()
            .having((page) => page.items, 'items', isEmpty));
  });

  test('corrupt metadata remains accessible and aliases merge by identity',
      () async {
    insert('htManga-42', 1);
    insert('htmanga-42', 2);
    insert('unknown', 1, other: '{broken');
    insert('unknown', 2, other: '[]');
    final page = await ImageFavoriteManager.getGroups();
    expect(page.totalCount, 3);
    final alias = page.items.singleWhere((group) => group.count == 2);
    expect(alias.identity?.sourceKey, 'htmanga');
    for (final group in page.items.where((group) => group.count == 1)) {
      expect(
          (await ImageFavoriteManager.getGroupImages(group.key))
              .items
              .single
              .otherInfo,
          isEmpty);
    }
  });

  test('category snapshots omit derived tables and rebuild groups on import',
      () async {
    insert('nhentai-42', 1);
    insert('nhentai-42', 2);
    await ImageFavoriteManager.getGroups();
    final snapshot = '${directory.path}/images.db';
    await HistoryManager().snapshotCategoriesTo(snapshot,
        reading: false, browsing: false, images: true);
    final exported = sqlite3.open(snapshot, mode: OpenMode.readOnly);
    expect(
        exported.select("select name from sqlite_master where name like "
            "'image_favorites_group_%';"),
        isEmpty);
    exported.dispose();
    write((db) => db.execute('delete from image_favorites;'));
    expect((await ImageFavoriteManager.getGroups()).totalCount, 0);
    await HistoryManager().mergeFrom(snapshot,
        reading: false, visits: false, imageFavorites: true);
    final restored = (await ImageFavoriteManager.getGroups()).items.single;
    expect(restored.count, 2);
    expect(restored.latestCollection, isNull);
    HistoryManager().close();
    await HistoryManager().init(databasePath: path, importLegacy: false);
    expect((await ImageFavoriteManager.getGroups()).items.single.key,
        restored.key);
  });

  test(
      'initial indexing yields between batches and catches concurrent '
      'external insertions', () async {
    write((db) {
      db.execute('begin;');
      for (var i = 0; i < 800; i++) {
        db.execute('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
            ['nhentai-$i', 'Title', '', 1, 1, '{}']);
      }
      db.execute('commit;');
    });
    var observedPartialIndex = false;
    final inserted = Completer<void>();
    Timer.run(() {
      write((db) {
        final count = db
            .select('select count(*) from '
                'image_favorites_group_index;')
            .single[0] as int;
        observedPartialIndex = count > 0 && count < 800;
      });
      insert('nhentai-late', 1);
      inserted.complete();
    });
    final page = await ImageFavoriteManager.getGroups(limit: 10000);
    await inserted.future;
    expect(observedPartialIndex, isTrue);
    expect(page.totalCount, 801);
    expect(page.items.length, lessThanOrEqualTo(256));
    expect(page.hasMore, isTrue);
    expect(DataMaintenance.lastStats?.syncRequests, 0);
  });

  test(
      'whole-group removal snapshots all selected images, excludes new '
      'favorites and publishes only one mutation', () async {
    write((db) {
      for (var page = 1; page <= 130; page++) {
        db.execute('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
            ['nhentai-42', 'Title', '$page.jpg', 1, page, '{}']);
      }
    });
    insert('jm-42', 1);
    final groups = await ImageFavoriteManager.getGroups();
    final key = groups.items.singleWhere((group) => group.count == 130).key;
    final selected = await ImageFavoriteManager.prepareGroupRemoval([key, key]);
    expect(selected.imageCount, 130);
    insert('nhentai-42', 131);
    final stats = await DataMaintenance.run(() async {
      expect(await selected.delete(), 130);
      expect(await selected.delete(), 130);
      return DataMaintenance.currentStats!.snapshot();
    }, suppressSync: true);
    expect(stats.syncRequests, 1);
    expect(ImageFavoriteManager.length, 2);
    expect(ImageFavoriteManager.exist('jm-42', 1, 1), isTrue);
    expect(ImageFavoriteManager.exist('nhentai-42', 1, 131), isTrue);
    final remaining = await ImageFavoriteManager.getGroups();
    expect(remaining.items.every((group) => group.count == 1), isTrue);
    await selected.release();
  });

  test('bulk failure rolls back every selected row and remains retryable',
      () async {
    insert('nhentai-42', 1);
    insert('nhentai-42', 2);
    insert('jm-42', 1);
    final images = ImageFavoriteManager.getAll()
        .where((image) => image.id == 'nhentai-42');
    final selected = await ImageFavoriteManager.prepareImageRemoval(images);
    write((db) => db.execute('''
      create trigger reject_second_selected_image before delete on image_favorites
      when old.id = 'nhentai-42' and old.page = 2
      begin select raise(abort, 'fixture deletion failure'); end;
    '''));
    await expectLater(selected.delete(), throwsA(isA<SqliteException>()));
    expect(ImageFavoriteManager.length, 3);
    final groups = await ImageFavoriteManager.getGroups();
    expect(
        groups.items
            .singleWhere((group) => group.count == 2)
            .identity
            ?.sourceKey,
        'nhentai');
    write((db) => db.execute('drop trigger reject_second_selected_image;'));
    await DataMaintenance.run(() async {
      expect(await selected.delete(), 2);
    }, suppressSync: true);
    expect(ImageFavoriteManager.getAll().single.id, 'jm-42');
  });

  test('selection guards rowid reuse, cancellation and replaced databases',
      () async {
    insert('nhentai-42', 1);
    final selected = await ImageFavoriteManager.prepareImageRemoval(
        ImageFavoriteManager.getAll());
    write((db) => db.execute('delete from image_favorites;'));
    insert('jm-42', 1);
    await DataMaintenance.run(() async {
      expect(await selected.delete(), 0);
      expect(DataMaintenance.currentStats?.syncRequests, 0);
    }, suppressSync: true);
    expect(ImageFavoriteManager.getAll().single.id, 'jm-42');
    final cancelled = await ImageFavoriteManager.prepareImageRemoval(
        ImageFavoriteManager.getAll());
    await cancelled.release();
    await expectLater(cancelled.delete(), throwsStateError);
    final stale = await ImageFavoriteManager.prepareImageRemoval(
        ImageFavoriteManager.getAll());
    HistoryManager().close();
    await HistoryManager().init(databasePath: path, importLegacy: false);
    await expectLater(stale.delete(), throwsStateError);
    await stale.release();
    expect(ImageFavoriteManager.getAll().single.id, 'jm-42');
  });

  test(
      'removal excludes a deleted and recreated image with the same rowid '
      'and composite identity', () async {
    insert('nhentai-42', 1);
    final selected = await ImageFavoriteManager.prepareImageRemoval(
        ImageFavoriteManager.getAll());
    write((db) => db.execute('delete from image_favorites;'));
    insert('nhentai-42', 1);
    await DataMaintenance.run(() async {
      expect(await selected.delete(), 0);
    }, suppressSync: true);
    expect(ImageFavoriteManager.length, 1);
  });

  test('bulk removal waits for maintenance and keeps the original image file',
      () async {
    insert('nhentai-42', 1);
    final file = File('${directory.path}/image-1.jpg');
    await file.writeAsBytes([1, 2, 3]);
    write((db) =>
        db.execute('update image_favorites set cover = ?;', [file.path]));
    final selected = await ImageFavoriteManager.prepareImageRemoval(
        ImageFavoriteManager.getAll());
    final entered = Completer<void>();
    final gate = Completer<void>();
    final blocking = DataMaintenance.run(() async {
      entered.complete();
      await gate.future;
    });
    await entered.future;
    final removing = selected.delete();
    expect(ImageFavoriteManager.length, 1);
    gate.complete();
    await blocking;
    await removing;
    expect(ImageFavoriteManager.length, 0);
    expect(await file.readAsBytes(), [1, 2, 3]);
  });
}

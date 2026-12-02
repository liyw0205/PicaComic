import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('explicit identities survive missing sources and delimiter collisions',
      () {
    final a = ImageFavoriteIdentity.resolve(
        'a-b-c', {'sourceKey': 'a-b', 'comicId': 'c'}, const []);
    final b = ImageFavoriteIdentity.resolve(
        'a-b-c', {'sourceKey': 'a', 'comicId': 'b-c'}, const []);
    expect(a!.key, isNot(b!.key));
    expect(a.sourceKey, 'a-b');
    expect(a.comicId, 'c');
    expect(ImageFavoriteIdentity.resolve('a-b-c', {}, ['a', 'a-b']), isNull);
    final resolved = ImageFavoriteIdentity.resolve('a-b-c', {}, ['a-b', 'a-b']);
    expect(resolved!.key, a.key);
    expect(
        ImageFavoriteIdentity.resolve(
            'a-b-c', {'sourceKey': 'missing'}, ['a-b']),
        isNull);
  });

  test('unknown legacy entries stay separate and source aliases normalize', () {
    const unknown = ImageFavorite('unknown-123', '', 'same', 1, 1, {});
    const another = ImageFavorite('unknown-123', '', 'same', 1, 2, {});
    expect(unknown.identity, isNull);
    expect(unknown.groupKey, isNot(another.groupKey));
    const alias = ImageFavorite('htManga-123', '', 'old', 1, 1, {});
    const current = ImageFavorite('htmanga-123', '', 'new', 2, 2, {});
    const other = ImageFavorite('nhentai-123', '', 'new', 1, 1, {});
    expect(alias.groupKey, current.groupKey);
    expect(alias.groupKey, isNot(other.groupKey));
    expect(alias.identity!.sourceKey, 'htmanga');
    expect(
        ImageFavoriteIdentity.resolve(
                alias.id, {'sourceKey': 'htmanga'}, const [])!
            .key,
        current.groupKey);
  });

  test('missing and malformed dates stay unknown, provided dates keep time',
      () {
    for (final raw in [null, '', 'invalid', 123, true, []]) {
      expect(imageFavoriteTime({'favoriteTime': raw}), isNull);
    }
    expect(imageFavoriteTime({}), isNull);
    expect(imageFavoriteTime({'favoriteTime': '2026-12-03T10:20:30+08:00'}),
        DateTime.utc(2026, 12, 3, 2, 20, 30));
  });

  test('new dates persist through snapshots and merges without dating old rows',
      () async {
    final root = await Directory.systemTemp.createTemp('image-metadata-');
    final previous = HistoryManager.cache;
    final previousData = appdata;
    final history = HistoryManager.create();
    try {
      App.dataPath = root.path;
      appdata = Appdata();
      HistoryManager.cache = history;
      await history.init(
          databasePath: '${root.path}/history.db', importLegacy: false);
      final before = DateTime.now().toUtc();
      const metadata = {'sourceKey': 'source-with-dashes', 'comicId': 'book'};
      await ImageFavoriteManager.add(const ImageFavorite(
          'source-with-dashes-book', 'picture', 'New', 1, 1, metadata));
      final saved = ImageFavoriteManager.getAll().single;
      expect(metadata.containsKey('favoriteTime'), isFalse);
      expect(saved.collectedAt, isNotNull);
      expect(saved.collectedAt!.isBefore(before), isFalse);
      expect(saved.collectedAt!.isAfter(DateTime.now().toUtc()), isFalse);
      expect(saved.identity!.sourceKey, 'source-with-dashes');
      final db = sqlite3.open('${root.path}/history.db');
      try {
        db.execute('''
          insert into image_favorites(id,title,cover,ep,page,other)
          values('nhentai-old','Old','old-picture',1,1,'{}');
        ''');
      } finally {
        db.dispose();
      }
      final snapshot = '${root.path}/backup.db';
      await history.snapshotTo(snapshot);
      history.close();
      await history.init(
          databasePath: '${root.path}/restored.db', importLegacy: false);
      await history.mergeFrom(snapshot, reading: false, visits: false);
      final restored = {
        for (final image in ImageFavoriteManager.getAll()) image.id: image
      };
      expect(restored[saved.id]!.collectedAt, saved.collectedAt);
      expect(restored[saved.id]!.groupKey, saved.groupKey);
      expect(restored['nhentai-old']!.collectedAt, isNull);
      expect(jsonEncode(restored['nhentai-old']!.otherInfo), '{}');
      expect(restored['nhentai-old']!.imagePath, 'old-picture');
    } finally {
      await DataMaintenance.waitForIdle();
      history.close();
      HistoryManager.cache = previous;
      appdata = previousData;
      await root.delete(recursive: true);
    }
  });
}

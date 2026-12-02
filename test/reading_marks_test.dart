import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/pages/favorites/reading_mark_editor.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory temp;
  late _Store store;
  const nh = (source: 'nhentai', id: '42');
  const jm = (source: 'jm', id: '42');

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('reading-marks');
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(databasePath: '${temp.path}/local.db', importLegacy: false);
  });

  tearDown(() async {
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  test('old favorite folders and different sources keep separate data', () async {
    store.createFolder('works');
    final item = FavoriteItem(target: '42', type: FavoriteType('nhentai'.hashCode),
        name: 'title', author: '', tags: ['folder tag'], coverPath: '');
    await store.addComic('works', item, null, false);
    expect(favoriteWorkKey(item), nh);
    expect(workKey('hitomi', 'https://hitomi.la/galleries/42.html'),
        workKey('hitomi', '42'));
    await store.editReadingMarks([nh], state: ReadingState.finished,
        addLabels: ['later', 'later']);
    expect(store.readingMark(jm).isEmpty, isTrue);
    await store.editReadingMarks([jm, nh], addLabels: ['both']);
    expect(store.readingMark(nh).labels, ['both', 'later']);
    expect(store.readingMark(jm).labels, ['both']);
    await store.init(databasePath: '${temp.path}/local.db', importLegacy: false);
    expect(store.folderNames, ['works']);
    expect(store.getAllComics('works').single.tags, ['folder tag']);
    expect(store.readingMark(nh).state, ReadingState.finished);
    expect(store.readingMark(jm).state, ReadingState.unread);
  });

  test('snapshots merge old and new formats and retain newer removals', () async {
    final path = '${temp.path}/snapshot';
    await store.editReadingMarks([nh], state: ReadingState.reading, addLabels: ['tag']);
    await store.snapshotTo(path);
    final other = _Store();
    addTearDown(other.close);
    await other.init(databasePath: '${temp.path}/merged.db', importLegacy: false);
    await other.mergeFrom(path);
    expect(other.readingMark(nh).labels, ['tag']);
    await other.editReadingMarks([nh], state: ReadingState.unread, removeLabels: ['tag']);
    await other.mergeFrom(path);
    expect(other.readingMark(nh).isEmpty, isTrue);
    await File('$path.marks').delete();
    await other.mergeFrom(path);
    expect(other.readingMark(nh).isEmpty, isTrue);
  });

  test('invalid mark rolls back earlier rows in the import', () async {
    final path = '${temp.path}/broken';
    await store.snapshotTo(path);
    final db = sqlite3.open('$path.marks');
    db.execute("INSERT INTO works VALUES ('nhentai','42',1,'[]',1), "
        "('jm','42',2,'broken',2)");
    db.dispose();
    await expectLater(store.mergeFrom(path), throwsA(isA<FormatException>()));
    expect(store.readingMark(nh).isEmpty, isTrue);
  });

  testWidgets('editor saves a global state and typed label without favoriting', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showReadingMarkEditor(context, [nh]),
          child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('看完'));
    await tester.enterText(find.byType(TextField), 'remember');
    final onSave = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '保存')).onPressed!;
    await tester.runAsync(() async => onSave());
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.readingMark(nh).state, ReadingState.finished);
    expect(store.readingMark(nh).labels, ['remember']);
    expect(store.folderNames, isEmpty);
  });
}

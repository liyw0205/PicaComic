import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:sqlite3/sqlite3.dart';

const _tree = 'content://fixture/tree/root';
String _document(String id) => '$_tree/document/${Uri.encodeComponent(id)}';

List<LocalScanBook> _scan(
        {List<String> chapters = const ['one', 'two'],
        List<String> pages = const ['1', '2'],
        String title = 'Same'}) =>
    [
      LocalScanBook(_document('root'), title, [
        for (final chapter in chapters)
          LocalScanChapter(_document(chapter), 'Same chapter', [
            for (final page in pages)
              LocalDirectoryEntry(_document('$chapter:$page'), '$page.jpg',
                  isDirectory: false)
          ])
      ])
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late String path;
  late LocalLibraryIndex index;
  late LocalLibraryLocation location;
  late int notices;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local-library-index-');
    path = '${temp.path}/index.db';
    index = LocalLibraryIndex(path);
    location = LocalLibraryLocation.document(_tree, _document('root'), 'Book');
    notices = 0;
    index.addListener(() => notices++);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    index.close();
    await temp.delete(recursive: true);
  });
  Future<bool> apply(List<LocalScanBook> books) async => index.applyScan(
      await index.beginScan(location, LocalScanMode.book), books);
  LocalLibraryBook book() => index.books(index.roots.single.id).single;
  void sql(String statement) {
    final db = sqlite3.open(path);
    try {
      db.execute(statement);
    } finally {
      db.dispose();
    }
  }

  test(
      'new scan commits identities and immutable snapshots; reopen preserves them',
      () async {
    expect(index.roots, isEmpty);
    expect(await apply(_scan()), isTrue);
    final root = index.roots.single;
    final saved = book();
    expect(saved.id, startsWith('local-folder:'));
    expect(saved.pageCount, 4);
    expect(saved.rootId, root.id);
    expect(saved.coverPageId, saved.chapters.first.pages.first.id);
    expect(index.book(saved.id)!.toJson(), saved.toJson());
    expect(notices, 1);
    expect(() => index.roots.clear(), throwsUnsupportedError);
    expect(() => saved.chapters.clear(), throwsUnsupportedError);
    expect(() => saved.chapters.first.pages.clear(), throwsUnsupportedError);
    index.close();
    index = LocalLibraryIndex(path);
    expect(index.roots.single.location.toJson(), root.location.toJson());
    expect(book().toJson(), saved.toJson());
  });

  test(
      'reorder and rename preserve chapter and page identity independently of positions',
      () async {
    await apply(_scan());
    final before = book();
    await apply(
        _scan(chapters: ['two', 'one'], pages: ['2', '1'], title: 'Renamed'));
    final after = book();
    expect(after.id, before.id);
    expect(after.title, 'Renamed');
    expect(after.chapters.first.id, before.chapters.last.id);
    expect(after.chapters.first.pages.first.id,
        before.chapters.last.pages.last.id);
    expect(before.chapters.first.reference, _document('one'));
    expect(before.chapters.first.pages.first.name, '1.jpg');
    expect(after.pageCount, before.pageCount);
    expect(notices, 2);
  });

  test(
      'empty successful rescan hides old books and preserves IDs when they reappear',
      () async {
    await apply(_scan());
    final before = book();
    await apply([]);
    expect(index.roots.length, 1);
    expect(index.book(before.id), isNull);
    expect(index.books(index.roots.single.id), isEmpty);
    await apply(_scan());
    expect(book().toJson(), before.toJson());
  });

  test(
      'removed and returned chapters reuse their IDs without rewriting old snapshots',
      () async {
    await apply(_scan());
    final before = book();
    await apply(_scan(chapters: ['two']));
    expect(book().chapters.single.id, before.chapters.last.id);
    await apply(_scan());
    expect(book().toJson(), before.toJson());
  });

  test(
      'latest scan replaces older scope and committed scopes cannot be replayed',
      () async {
    final old = await index.beginScan(location, LocalScanMode.book);
    final current = await index.beginScan(location, LocalScanMode.book);
    expect(await index.applyScan(old, _scan()), isFalse);
    expect(index.roots, isEmpty);
    expect(await index.applyScan(current, _scan()), isTrue);
    expect(await index.applyScan(current, []), isFalse);
    expect(book().pageCount, 4);
    expect(notices, 1);
  });

  test(
      'remove invalidates pending scan and readding preserves original identities',
      () async {
    await apply(_scan());
    final before = book(), root = index.roots.single;
    final pending = await index.beginScan(location, LocalScanMode.book);
    expect(await index.remove(root.id), isTrue);
    expect(index.roots, isEmpty);
    expect(index.book(before.id), isNull);
    expect(await index.applyScan(pending, _scan()), isFalse);
    expect(await index.remove(root.id), isFalse);
    await apply(_scan());
    expect(index.roots.single.id, root.id);
    expect(book().toJson(), before.toJson());
  });

  test('closed or different index owners cannot commit old scopes', () async {
    final pending = await index.beginScan(location, LocalScanMode.book);
    final first = index;
    index.close();
    index = LocalLibraryIndex(path);
    expect(first.isCurrent(pending), isFalse);
    expect(await first.applyScan(pending, _scan()), isFalse);
    expect(await index.applyScan(pending, _scan()), isFalse);
    expect(index.roots, isEmpty);
  });

  test(
      'waiting for maintenance rechecks cancellation before creating any record',
      () async {
    final scope = await index.beginScan(location, LocalScanMode.book);
    final ready = Completer<void>(), release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    var current = true;
    final pending = index.applyScan(scope, _scan(), isCurrent: () => current);
    current = false;
    release.complete();
    await maintenance;
    expect(await pending, isFalse);
    expect(index.roots, isEmpty);
    expect(notices, 0);
  });

  for (final initial in [true, false]) {
    test(
        'failed ${initial ? 'registration' : 'rescan'} rolls back all rows and notifications',
        () async {
      if (!initial) await apply(_scan());
      final before = initial ? null : book().toJson();
      final count = notices;
      sql("CREATE TRIGGER fail_book BEFORE INSERT ON books BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
      final scope = await index.beginScan(location, LocalScanMode.book);
      await expectLater(index.applyScan(scope, _scan(chapters: ['new'])),
          throwsA(isA<SqliteException>()));
      expect(notices, count);
      if (initial) {
        expect(index.roots, isEmpty);
        final db = sqlite3.open(path);
        expect(db.select('SELECT * FROM identities'), isEmpty);
        db.dispose();
      } else {
        expect(book().toJson(), before);
      }
      expect(index.isCurrent(scope), isTrue);
      sql('DROP TRIGGER fail_book');
      expect(await index.applyScan(scope, _scan(chapters: ['new'])), isTrue);
      expect(book().chapters.single.reference, _document('new'));
    });
  }

  for (final invalid in [
    'duplicate',
    'empty-book',
    'empty-chapter',
    'foreign',
    'page-dir'
  ]) {
    test('invalid $invalid scan cannot replace valid index', () async {
      await apply(_scan());
      final before = book().toJson();
      final List<LocalScanBook> result;
      switch (invalid) {
        case 'duplicate':
          result = _scan(chapters: ['one', 'one']);
        case 'empty-book':
          result = [LocalScanBook(_document('root'), '', [])];
        case 'empty-chapter':
          result = [
            LocalScanBook(_document('root'), '',
                [LocalScanChapter(_document('one'), '', [])])
          ];
        case 'foreign':
          result = [
            LocalScanBook('content://other/tree/root/document/root', '',
                _scan().single.chapters)
          ];
        default:
          result = [
            LocalScanBook(_document('root'), '', [
              LocalScanChapter(_document('one'), '', [
                LocalDirectoryEntry(_document('page'), '1.jpg',
                    isDirectory: true)
              ])
            ])
          ];
      }
      await expectLater(apply(result), throwsFormatException);
      expect(book().toJson(), before);
      expect(notices, 1);
    });
  }

  test(
      'same titles in different roots never share identity or invalidate each other',
      () async {
    await apply(_scan());
    final original = book();
    final pending = await index.beginScan(location, LocalScanMode.book);
    final other = LocalLibraryLocation.document('content://other/tree/root',
        'content://other/tree/root/document/root', 'Book');
    final scanned = [
      LocalScanBook(other.root.reference, 'Same', [
        LocalScanChapter(other.root.reference, 'Same', [
          const LocalDirectoryEntry(
              'content://other/tree/root/document/page', '1.jpg',
              isDirectory: false)
        ])
      ])
    ];
    await index.applyScan(
        await index.beginScan(other, LocalScanMode.book), scanned);
    final second = index.books(index.roots.last.id).single;
    expect(second.id, isNot(original.id));
    await index.remove(second.rootId);
    expect(index.isCurrent(pending), isTrue);
    expect(await index.applyScan(pending, _scan()), isTrue);
    expect(book().id, original.id);
  });

  test('collection reorder is persisted without changing book IDs', () async {
    LocalScanBook value(String name) => LocalScanBook(_document(name), 'Same', [
          LocalScanChapter(_document(name), 'Same', [
            LocalDirectoryEntry(_document('$name:1'), '1.jpg',
                isDirectory: false)
          ])
        ]);
    await apply([value('book2'), value('book10')]);
    final root = index.roots.single;
    final ids = index.books(root.id).map((book) => book.id).toList();
    await apply([value('book10'), value('book2')]);
    expect(index.books(root.id).map((book) => book.id), ids.reversed);
  });

  test(
      'file URI and normalized path share root identity; removing index keeps media',
      () async {
    final media = await Directory('${temp.path}/Book').create();
    final image = File('${media.path}/1.jpg');
    await image.writeAsString('fixture');
    location = LocalLibraryLocation.file('${media.path}/./', 'Book');
    final scanner = LocalLibraryScanner(LocalFileDirectoryAccess());
    await apply(await scanner.scan(location.root, mode: LocalScanMode.book));
    final original = book();
    location = LocalLibraryLocation.file(media.uri.toString(), 'Renamed');
    await apply(await scanner.scan(location.root, mode: LocalScanMode.book));
    expect(index.roots.length, 1);
    expect(book().id, original.id);
    expect(book().chapters.first.pages.first.id,
        original.chapters.first.pages.first.id);
    expect(location.identityReference(image.path), jsonEncode(['1.jpg']));
    expect(() => location.identityReference('${media.path}-other/1.jpg'),
        throwsFormatException);
    expect(() => location.identityReference('${media.path}/../1.jpg'),
        throwsFormatException);
    await index.remove(index.roots.single.id);
    expect(await image.readAsString(), 'fixture');
  });
}

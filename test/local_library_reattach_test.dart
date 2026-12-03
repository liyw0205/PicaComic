import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/local_library/scan_task.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late LocalLibraryIndex index;
  late String database;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local-reattach-');
    database = '${temp.path}/index';
    index = LocalLibraryIndex(database);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    index.close();
    await temp.delete(recursive: true);
  });

  Future<LocalLibraryLocation> create(String name,
      [List<String> pages = const ['1', '2']]) async {
    final directory =
        await Directory('${temp.path}/$name/Chapter').create(recursive: true);
    for (final page in pages) {
      await File('${directory.path}/$page.png').writeAsBytes([1]);
    }
    return LocalLibraryLocation.file('${temp.path}/$name', name);
  }

  Future<LocalLibraryBook> apply(LocalLibraryLocation location,
      {String? reattachRootId}) async {
    final task = LocalLibraryScanTask(
        index: index,
        location: location,
        access: LocalFileDirectoryAccess(),
        mode: LocalScanMode.book,
        reattachRootId: reattachRootId);
    await task.scan();
    expect(await task.commit(), isTrue);
    return index
        .books(index.roots
            .firstWhere((root) => root.location.key == location.key)
            .id)
        .single;
  }

  test(
      'explicit file reattachment preserves IDs and position across directory moves and process reopen',
      () async {
    final original = await create('Original');
    final before = await apply(original);
    await index.savePosition(before, 1, 2);
    final root = index.roots.single;
    final moved =
        await Directory(original.root.reference).rename('${temp.path}/Moved');
    final location = LocalLibraryLocation.file(moved.path, 'Moved');
    final after = await apply(location, reattachRootId: root.id);
    expect(after.id, before.id);
    expect(after.title, 'Moved');
    expect(after.chapters.single.id, before.chapters.single.id);
    expect(after.chapters.single.pages.map((page) => page.id),
        before.chapters.single.pages.map((page) => page.id));
    expect(after.chapters.single.pages.first.reference, startsWith(moved.path));
    expect(index.position(after.id), (
      chapter: before.chapters.single.id,
      page: before.chapters.single.pages.last.id
    ));
    index.close();
    index = LocalLibraryIndex(database);
    expect(index.roots.single.id, root.id);
    expect((await apply(location)).toJson(), after.toJson());
    expect(index.root(root.id)!.scannedAt.isAfter(root.scannedAt), isTrue);
  });

  test(
      'a new ordinary registration never merges matching titles and reattachment rejects occupied roots',
      () async {
    final first = await create('First'), second = await create('Second');
    final before = await apply(first);
    final other = await apply(second);
    expect(other.id, isNot(before.id));
    await expectLater(
        index.beginScan(second, LocalScanMode.book,
            reattachRootId: before.rootId),
        throwsStateError);
    expect(index.roots.length, 2);
    expect(index.book(before.id)!.toJson(), before.toJson());
    expect(index.book(other.id)!.toJson(), other.toJson());
  });

  test(
      'cancel, deletion and newer scans invalidate pending relocation without moving the old root',
      () async {
    final first = await create('First'), next = await create('Next');
    final before = await apply(first);
    LocalLibraryScanTask task() => LocalLibraryScanTask(
        index: index,
        location: next,
        access: LocalFileDirectoryAccess(),
        mode: LocalScanMode.book,
        reattachRootId: before.rootId);
    final cancelled = task();
    await cancelled.scan();
    await cancelled.cancel();
    expect(await cancelled.commit(), isFalse);
    expect(index.root(before.rootId)!.location.key, first.key);
    final stale = task();
    await stale.scan();
    await index.beginScan(first, LocalScanMode.book);
    expect(await stale.commit(), isFalse);
    final removed = task();
    await removed.scan();
    await index.remove(before.rootId);
    expect(await removed.commit(), isFalse);
    expect(index.roots, isEmpty);
  });

  test(
      'relocation transaction failure keeps old references, identities and saved page',
      () async {
    final first = await create('First'), next = await create('Next');
    final before = await apply(first);
    await index.savePosition(before, 1, 2);
    final db = sqlite3.open(database);
    db.execute(
        "CREATE TRIGGER fail_path BEFORE INSERT ON identity_paths BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
    db.dispose();
    await expectLater(apply(next, reattachRootId: before.rootId),
        throwsA(isA<SqliteException>()));
    expect(index.root(before.rootId)!.location.key, first.key);
    expect(index.book(before.id)!.toJson(), before.toJson());
    expect(
        index.position(before.id)!.page, before.chapters.single.pages.last.id);
    final cleanup = sqlite3.open(database);
    cleanup.execute('DROP TRIGGER fail_path');
    cleanup.dispose();
    final after = await apply(next, reattachRootId: before.rootId);
    expect(after.id, before.id);
  });

  test(
      'document reattachment uses explicitly confirmed relative names and retains absent-page identity until it returns',
      () async {
    LocalLibraryLocation location(String tree) => LocalLibraryLocation.document(
        'content://fixture/tree/$tree',
        'content://fixture/tree/$tree/document/$tree',
        tree);
    List<LocalScanBook> scan(LocalLibraryLocation root, List<String> pages) => [
          LocalScanBook(root.root.reference, root.root.name, [
            LocalScanChapter(
                '${root.tree}/document/${root.root.name}-chapter', 'Chapter', [
              for (final page in pages)
                LocalDirectoryEntry(
                    '${root.tree}/document/${root.root.name}-$page',
                    '$page.png',
                    isDirectory: false)
            ])
          ])
        ];
    final first = location('old'), next = location('new');
    await index.applyScan(await index.beginScan(first, LocalScanMode.book),
        scan(first, ['1', '2']));
    final before = index.books(index.roots.single.id).single;
    await index.savePosition(before, 1, 2);
    await index.applyScan(
        await index.beginScan(next, LocalScanMode.book,
            reattachRootId: before.rootId),
        scan(next, ['1']));
    final after = index.book(before.id)!;
    expect(after.chapters.single.id, before.chapters.single.id);
    expect(after.chapters.single.pages.single.id,
        before.chapters.single.pages.first.id);
    await index.applyScan(await index.beginScan(next, LocalScanMode.book),
        scan(next, ['1', '2']));
    expect(index.book(before.id)!.chapters.single.pages.last.id,
        before.chapters.single.pages.last.id);
    expect(
        index.position(before.id)!.page, before.chapters.single.pages.last.id);
  });
}

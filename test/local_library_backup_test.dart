import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

class _FailingSecrets extends MemorySecretStore {
  bool fail = false;
  @override
  Future<void> write(String key, String value) async {
    if (fail && key == translationConfigSecret) {
      fail = false;
      throw StateError('fixture credentials failure');
    }
    await super.write(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, media;
  late LocalLibrary library;
  late _FailingSecrets secrets;
  late String oldSync;
  const oldConfig =
      TranslationConfig('https://example.org', 'old', 'old-key', 'English');
  const newConfig =
      TranslationConfig('https://example.org', 'new', 'new-key', 'English');
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('local-backup-');
    App.dataPath = App.cachePath = root.path;
    library = LocalLibrary.instance;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secrets = _FailingSecrets();
    SecretStoreRegistry.configure(secrets);
    await oldConfig.save();
    oldSync = appdata.settings[45];
    appdata.settings[45] = '';
    await HistoryManager().init(importLegacy: false);
    media = await root.createTemp('Book-');
    await Directory('${media.path}/Chapter').create();
    for (final name in ['1', '2']) {
      await File('${media.path}/Chapter/$name.png')
          .writeAsBytes([int.parse(name)]);
    }
  });
  void clearLocal() {
    library.index.closeForRestore();
    File('${root.path}/local_library.db').deleteSync();
    library.index.reopenForRestore();
  }

  tearDown(() async {
    clearLocal();
    HistoryManager().close();
    HistoryManager.cache = null;
    await File('${root.path}/history.db').delete();
    appdata.settings[45] = oldSync;
    await media.delete(recursive: true);
  });
  tearDownAll(() async {
    library.images.close();
    library.index.close();
    await root.delete(recursive: true);
  });

  Future<LocalLibraryBook> register() async {
    final task = library.scan(
        LocalLibraryLocation.file(media.path, 'Book'), LocalScanMode.book);
    await task.scan();
    await task.commit();
    return library.index.books(library.index.roots.single.id).single;
  }

  Future<void> addReading(LocalLibraryBook book) async {
    await HistoryManager().addHistory(History(HistoryType.localFolder,
        DateTime(2026), book.title, '', library.cover(book), 1, 2, book.id));
    await library.index.savePosition(book, 1, 2);
  }

  Future<String> export(String name, Set<BackupCategory> categories) async {
    final path = '${root.path}/$name.picadata';
    await exportDataToFile(false, path, categories: categories);
    return path;
  }

  Future<Directory> inspect(String path, String name) async {
    final directory = Directory('${root.path}/$name');
    await extractDataBackup(path, directory);
    return directory;
  }

  test(
      'index and reading archives are separate and contain no access references or media',
      () async {
    final book = await register();
    await addReading(book);
    final indexArchive = await export('index', {BackupCategory.localLibrary});
    final index = await inspect(indexArchive, 'inspect-index');
    final payload =
        jsonDecode(await File('${index.path}/appdata').readAsString()) as Map;
    expect(
        inspectBackupCategories(index, payload), {BackupCategory.localLibrary});
    final json =
        await File('${index.path}/$localLibraryBackupName').readAsString();
    expect(json, isNot(contains(media.path)));
    expect(json, isNot(contains('content://')));
    expect(json, isNot(contains('reading_positions')));
    expect(File('${index.path}/$localReadingBackupName').existsSync(), isFalse);
    expect(File('${index.path}/history.db').existsSync(), isFalse);
    expect(index.listSync().whereType<Directory>(), isEmpty);
    final backup = LocalLibraryBackup.decode(jsonDecode(json));
    expect(backup.roots.single.books.single.book.id, book.id);

    final readingArchive = await export('reading', {BackupCategory.reading});
    final reading = await inspect(readingArchive, 'inspect-reading');
    expect(
        File('${reading.path}/$localLibraryBackupName').existsSync(), isFalse);
    final positions = LocalReadingBackup.decode(jsonDecode(
        await File('${reading.path}/$localReadingBackupName').readAsString()));
    expect(positions.positions[book.id], library.index.position(book.id));
  });

  test(
      'restored index is pending, reattachment preserves IDs, unselected reading stays unchanged',
      () async {
    final book = await register();
    final rootId = book.rootId;
    await addReading(book);
    final path = await export(
        'both', {BackupCategory.localLibrary, BackupCategory.reading});
    final position = library.index.position(book.id);
    clearLocal();
    await HistoryManager().clearHistory();
    expect(
        await importDataResult(path,
            chooseCategories: (_) async => {BackupCategory.localLibrary}),
        DataImportResult.imported);
    final pending = library.index.roots.single;
    expect(pending.id, rootId);
    expect(pending.needsReattach, isTrue);
    expect(pending.location.root.reference, isNot(media.path));
    expect(library.index.position(book.id), isNull);
    expect(HistoryManager().findSync(book.id), isNull);
    final stored = library.index.book(book.id)!;
    await expectLater(
        library.images.load(pending, stored.chapters.single.pages.first).single,
        throwsA(isA<FileSystemException>()));
    await expectLater(library.index.beginScan(pending.location, pending.mode),
        throwsStateError);
    final task = library.scan(
        LocalLibraryLocation.file(media.path, 'Book'), pending.mode,
        reattachRootId: rootId);
    await task.scan();
    await task.commit();
    final actual = library.index.book(book.id)!;
    expect(library.index.roots.single.needsReattach, isFalse);
    expect(actual.chapters.single.id, book.chapters.single.id);
    expect(actual.chapters.single.pages.last.id,
        book.chapters.single.pages.last.id);
    expect(
        (await library.images
                .load(library.index.roots.single,
                    actual.chapters.single.pages.last)
                .single)
            .data,
        [2]);
    expect(
        await importDataResult(path,
            chooseCategories: (_) async => {BackupCategory.reading}),
        DataImportResult.imported);
    expect(library.index.position(book.id), position);
    expect(library.index.roots.single.needsReattach, isFalse);
    expect(
        LocalFolderReadingData(actual, library.index.roots.single,
                library.index, library.images)
            .resume(),
        (ep: 1, page: 2));
    expect(await File('${media.path}/Chapter/2.png').readAsBytes(), [2]);
  });

  test(
      'reading-only restore retains orphan position without registering directories',
      () async {
    final book = await register();
    await addReading(book);
    final position = library.index.position(book.id);
    final path = await export('only-reading', {BackupCategory.reading});
    clearLocal();
    await HistoryManager().clearHistory();
    expect(await importDataResult(path), DataImportResult.imported);
    expect(library.index.roots, isEmpty);
    expect(library.index.position(book.id), position);
    expect(HistoryManager().findSync(book.id)!.type, HistoryType.localFolder);
  });

  test(
      'unselected index and reading remain intact and local records win reimports',
      () async {
    final book = await register();
    await addReading(book);
    final path = await export('selection', {
      BackupCategory.localLibrary,
      BackupCategory.reading,
      BackupCategory.browsing
    });
    await library.index.savePosition(book, 1, 1);
    final position = library.index.position(book.id);
    final snapshot = library.index.exportLibrary();
    expect(
        await importDataResult(path,
            chooseCategories: (_) async => {BackupCategory.browsing}),
        DataImportResult.imported);
    expect(library.index.exportLibrary(), snapshot);
    expect(library.index.position(book.id), position);
    expect(await importDataResult(path), DataImportResult.imported);
    expect(library.index.exportLibrary(), snapshot);
    expect(library.index.position(book.id), position);
  });

  test(
      'later restore failure rolls back index and position and invalidates old scan',
      () async {
    final book = await register();
    await addReading(book);
    await newConfig.save();
    final path = await export('rollback', {
      BackupCategory.localLibrary,
      BackupCategory.reading,
      BackupCategory.translationCredentials
    });
    clearLocal();
    await HistoryManager().clearHistory();
    await oldConfig.save();
    final scan = library.scan(
        LocalLibraryLocation.file(media.path, 'Book'), LocalScanMode.book);
    await scan.scan();
    final observed = <List<String>>[];
    void observe() =>
        observed.add(library.index.roots.map((root) => root.id).toList());
    library.index.addListener(observe);
    secrets.fail = true;
    expect(await importDataResult(path), DataImportResult.failed);
    library.index.removeListener(observe);
    expect(library.index.roots, isEmpty);
    expect(library.index.position(book.id), isNull);
    expect(HistoryManager().findSync(book.id), isNull);
    expect((await TranslationConfig.load())!.key, 'old-key');
    expect(observed, [<String>[]]);
    expect(await scan.commit(), isFalse);
    expect(
        File('${root.path}/data-restore/journal.json').existsSync(), isFalse);
    expect(await importDataResult(path), DataImportResult.imported);
    expect(library.index.roots.single.needsReattach, isTrue);
  });

  test(
      'removing reading history clears stable positions and preserves registered media',
      () async {
    final book = await register();
    await addReading(book);
    await HistoryManager().clearBrowsingHistory();
    expect(library.index.position(book.id), isNotNull);
    await HistoryManager().remove(book.id);
    expect(library.index.position(book.id), isNull);
    expect(library.index.book(book.id), isNotNull);
    await addReading(book);
    final staged = HistoryManager.create();
    await staged.init(
        databasePath: '${root.path}/staged-history', importLegacy: false);
    try {
      await staged.clearHistory();
      expect(library.index.position(book.id), isNotNull);
    } finally {
      staged.close();
    }
    await HistoryManager().clearHistory();
    expect(library.index.position(book.id), isNull);
    expect(library.index.book(book.id), isNotNull);
    expect(await File('${media.path}/Chapter/2.png').readAsBytes(), [2]);
  });

  for (final clear in [false, true]) {
    for (final failedDatabase in ['history', 'local_library']) {
      test(
          'history ${clear ? 'clear' : 'remove'} rolls back both databases when $failedDatabase deletion fails',
          () async {
        final book = await register();
        await addReading(book);
        final position = library.index.position(book.id);
        final table =
            failedDatabase == 'history' ? 'history' : 'reading_positions';
        final faultDb = sqlite3.open('${root.path}/$failedDatabase.db');
        faultDb.execute('''CREATE TRIGGER reject_delete BEFORE DELETE ON $table
          BEGIN SELECT RAISE(ABORT, 'fixture deletion failure'); END;''');
        faultDb.dispose();
        var notifications = 0;
        void changed() => notifications++;
        HistoryManager.readingChanges.addListener(changed);
        try {
          await expectLater(
              clear
                  ? HistoryManager().clearHistory()
                  : HistoryManager().remove(book.id),
              throwsA(isA<SqliteException>()));
          expect(HistoryManager().findSync(book.id)?.page, 2);
          expect(library.index.position(book.id), position);
          expect(HistoryManager().count(browsing: true), 1);
          expect(notifications, 0);
          expect(await File('${media.path}/Chapter/2.png').readAsBytes(), [2]);
        } finally {
          HistoryManager.readingChanges.removeListener(changed);
          final retryDb = sqlite3.open('${root.path}/$failedDatabase.db');
          retryDb.execute('DROP TRIGGER reject_delete');
          retryDb.dispose();
        }
        if (clear) {
          await HistoryManager().clearHistory();
        } else {
          await HistoryManager().remove(book.id);
        }
        expect(HistoryManager().findSync(book.id), isNull);
        expect(library.index.position(book.id), isNull);
        expect(HistoryManager().count(browsing: true), 1);
        expect(library.index.book(book.id), isNotNull);
      });
    }
  }

  test(
      'reading backup rejects a known page associated with a different chapter',
      () async {
    final book = await register();
    final staged = LocalLibraryIndex('${root.path}/bad-relations');
    try {
      final libraryBackup =
          LocalLibraryBackup.decode(library.index.exportLibrary());
      final reading = LocalReadingBackup.decode({
        'version': 1,
        'positions': [
          {
            'book': book.id,
            'chapter': const Uuid().v4(),
            'page': book.chapters.single.pages.first.id
          }
        ]
      });
      expect(
          () => staged.mergeBackup(
              library: libraryBackup,
              reading: reading,
              pendingDirectory: '${root.path}/pending'),
          throwsFormatException);
      expect(staged.roots, isEmpty);
      expect(staged.position(book.id), isNull);
    } finally {
      staged.close();
    }
  });

  test('malformed identity relationships fail before modifying the live index',
      () async {
    await register();
    final data = library.index.exportLibrary();
    final roots = data['roots'] as List;
    final entry = roots.single as Map;
    (entry['identities'] as List).add((entry['identities'] as List).first);
    final stage = await Directory('${root.path}/bad-index').create();
    await File('${stage.path}/appdata').writeAsString(jsonEncode({
      'backupCategories': ['localLibrary']
    }));
    await File('${stage.path}/$localLibraryBackupName')
        .writeAsString(jsonEncode(data));
    await writeBackupManifest(stage, selective: true);
    final path = '${root.path}/bad.picadata';
    await writeDataBackupArchive(stage, path);
    final before = library.index.exportLibrary();
    expect(await importDataResult(path), DataImportResult.failed);
    expect(library.index.exportLibrary(), before);
  });
}

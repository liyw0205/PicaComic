import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comment_snapshots/database.dart';
import 'package:pica_comic/foundation/comment_snapshots/store.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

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
  late Directory root;
  late HistoryManager histories;
  setUpAll(() async {
    AppTranslation.translations = {};
    root = await Directory.systemTemp.createTemp('backup-categories');
    App.cachePath = root.path;
    App.dataPath = root.path;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    histories = HistoryManager.create();
    HistoryManager.cache = histories;
    await histories.init(
        databasePath: '${root.path}/original', importLegacy: false);
  });
  tearDown(() async {
    histories.close();
    HistoryManager.cache = null;
  });
  tearDownAll(() async {
    await DataMaintenance.waitForIdle();
    CommentSnapshotStore.instance.closeForRestore();
    await root.delete(recursive: true);
  });
  History entry(String id) =>
      History(HistoryType.picacg, DateTime(2025), id, '', '', 1, 1, id);

  test(
      'visits-only archive contains only selected rows and applies only visits',
      () async {
    await histories.addHistory(entry('read'));
    await histories.clearBrowsingHistory();
    await histories.addBrowsingHistory(entry('visited'));
    final out = '${root.path}/only.picadata';
    await exportDataToFile(false, out, categories: {BackupCategory.browsing});
    final extracted = Directory('${root.path}/extracted');
    final manifest = await extractDataBackup(out, extracted);
    expect(manifest['formatVersion'], 2);
    final payload =
        jsonDecode(await File('${extracted.path}/appdata').readAsString())
            as Map;
    expect(payload.containsKey('settings'), isFalse);
    expect(
        inspectBackupCategories(extracted, payload), {BackupCategory.browsing});
    expect(File('${extracted.path}/local_favorite.db').existsSync(), isFalse);
    final db =
        sqlite3.open('${extracted.path}/history.db', mode: OpenMode.readOnly);
    expect(db.select('SELECT * FROM history'), isEmpty);
    expect(db.select('SELECT title FROM browsing_history').single['title'],
        'visited');
    expect(
        db.select(
            "SELECT name FROM sqlite_master WHERE name LIKE 'image_favorites%'"),
        isEmpty);
    db.dispose();
    final destination = HistoryManager.create();
    addTearDown(destination.close);
    await destination.init(
        databasePath: '${root.path}/destination', importLegacy: false);
    await destination.addHistory(entry('keep'));
    await destination.mergeFrom('${extracted.path}/history.db',
        reading: false, visits: true, imageFavorites: false);
    expect(destination.getPage().single.target, 'keep');
    expect(destination.getPage(browsing: true).map((h) => h.target),
        containsAll(['keep', 'visited']));
    final result =
        await importDataResult(out, chooseCategories: (available) async {
      expect(available, {BackupCategory.browsing});
      return null;
    });
    expect(result, DataImportResult.cancelled);
    expect(histories.getPage().single.target, 'read');
    await histories.clearBrowsingHistory();
    expect(
        await importDataResult(out,
            chooseCategories: (available) async => available),
        DataImportResult.imported);
    expect(histories.getPage(browsing: true).single.target, 'visited');
    expect(histories.getPage().single.target, 'read');
  });

  test(
      'comment snapshots export and restore only when their category is chosen',
      () async {
    final snapshots = CommentSnapshotStore.instance;
    final savedScope = CommentSnapshotScope.comic('source', 'saved');
    final localScope = CommentSnapshotScope.comic('source', 'local');
    await snapshots.savePage(snapshots.begin(savedScope, title: 'Saved'),
        CommentSnapshotPage(1, [SavedComment(content: 'archive text')]),
        savedAt: DateTime.fromMillisecondsSinceEpoch(3000));
    final out = '${root.path}/comments.picadata';
    await exportDataToFile(false, out,
        categories: {BackupCategory.browsing, BackupCategory.commentSnapshots});

    final extracted = Directory('${root.path}/comments-extracted');
    await extractDataBackup(out, extracted);
    final payload =
        jsonDecode(await File('${extracted.path}/appdata').readAsString())
            as Map;
    expect(inspectBackupCategories(extracted, payload),
        {BackupCategory.browsing, BackupCategory.commentSnapshots});
    validateCommentSnapshotDatabaseFile(
        '${extracted.path}/$commentSnapshotDatabaseName');

    await snapshots.delete(savedScope);
    await snapshots.savePage(snapshots.begin(localScope, title: 'Local'),
        CommentSnapshotPage(1, [SavedComment(content: 'local text')]));
    expect(
        await importDataResult(out,
            chooseCategories: (available) async => {BackupCategory.browsing}),
        DataImportResult.imported);
    expect(snapshots.snapshot(savedScope), isNull);
    expect(snapshots.readPage(localScope, 1)!.comments.single.content,
        'local text');

    expect(
        await importDataResult(out,
            chooseCategories: (available) async =>
                {BackupCategory.commentSnapshots}),
        DataImportResult.imported);
    expect(snapshots.readPage(savedScope, 1)!.comments.single.content,
        'archive text');
    expect(snapshots.readPage(localScope, 1)!.comments.single.content,
        'local text');
  });

  test('incomplete selective archive fails validation', () async {
    final stage = await Directory('${root.path}/stage').create();
    await File('${stage.path}/appdata')
        .writeAsString('{"backupCategories":["favorites"]}');
    await writeBackupManifest(stage, selective: true);
    final out = '${root.path}/broken.picadata';
    await writeDataBackupArchive(stage, out);
    await expectLater(extractDataBackup(out, Directory('${root.path}/broken')),
        throwsFormatException);
  });

  test('legacy archive without comments keeps snapshots and active writer',
      () async {
    final snapshots = CommentSnapshotStore.instance;
    final scope = CommentSnapshotScope.comic('source', 'legacy-kept');
    final writer = snapshots.begin(scope);
    await snapshots.savePage(
        writer, CommentSnapshotPage(1, [SavedComment(content: 'kept')]));
    final stage = await root.createTemp('legacy-');
    await File('${stage.path}/appdata')
        .writeAsString(jsonEncode(appdata.toJson()));
    await histories.snapshotCategoriesTo('${stage.path}/history.db',
        reading: false, browsing: true, images: false);
    final out = '${root.path}/legacy.picadata';
    await writeDataBackupArchive(stage, out);
    expect(
        await importDataResult(out, chooseCategories: (available) async {
          expect(available, isNot(contains(BackupCategory.commentSnapshots)));
          return {BackupCategory.browsing};
        }),
        DataImportResult.imported);
    expect(snapshots.readPage(scope, 1)!.comments.single.content, 'kept');
    expect(
        await snapshots.savePage(writer,
            CommentSnapshotPage(2, [SavedComment(content: 'still current')])),
        CommentSnapshotSaveResult.saved);
  });

  test('corrupt comment archive fails before changing local data or writers',
      () async {
    final snapshots = CommentSnapshotStore.instance;
    final scope = CommentSnapshotScope.comic('source', 'corrupt-kept');
    final writer = snapshots.begin(scope);
    await snapshots.savePage(
        writer, CommentSnapshotPage(1, [SavedComment(content: 'kept')]));
    final out = '${root.path}/comments-corrupt.picadata';
    await exportDataToFile(false, out,
        categories: {BackupCategory.commentSnapshots});
    final stage = Directory('${root.path}/corrupt-extracted');
    await extractDataBackup(out, stage);
    final db = sqlite3.open('${stage.path}/$commentSnapshotDatabaseName');
    db.execute('DELETE FROM pages WHERE scope=? AND page=1', [scope.key]);
    db.dispose();
    await writeBackupManifest(stage, selective: true);
    await writeDataBackupArchive(stage, out);
    expect(await importDataResult(out), DataImportResult.failed);
    expect(snapshots.readPage(scope, 1)!.comments.single.content, 'kept');
    expect(
        await snapshots.savePage(writer,
            CommentSnapshotPage(2, [SavedComment(content: 'still current')])),
        CommentSnapshotSaveResult.saved);
  });

  test('later restore failure rolls back comments and invalidates old writer',
      () async {
    final previousSecrets = SecretStoreRegistry.instance;
    final secrets = _FailingSecrets();
    SecretStoreRegistry.configure(secrets);
    addTearDown(() => SecretStoreRegistry.configure(previousSecrets));
    const incoming = TranslationConfig(
        'https://example.org', 'new-model', 'new-key', 'English');
    const original = TranslationConfig(
        'https://example.org', 'old-model', 'old-key', 'English');
    await incoming.save();
    final snapshots = CommentSnapshotStore.instance;
    final scope = CommentSnapshotScope.comic('source', 'rollback');
    await snapshots.savePage(snapshots.begin(scope),
        CommentSnapshotPage(1, [SavedComment(content: 'incoming')]),
        savedAt: DateTime.fromMillisecondsSinceEpoch(3000));
    final out = '${root.path}/comments-rollback.picadata';
    await exportDataToFile(false, out, categories: {
      BackupCategory.commentSnapshots,
      BackupCategory.translationCredentials
    });
    await original.save();
    final writer = snapshots.begin(scope);
    await snapshots.savePage(
        writer, CommentSnapshotPage(1, [SavedComment(content: 'original')]),
        savedAt: DateTime.fromMillisecondsSinceEpoch(1000));
    final observed = <String>[];
    void observe() =>
        observed.add(snapshots.readPage(scope, 1)!.comments.single.content);
    snapshots.addListener(observe);
    addTearDown(() => snapshots.removeListener(observe));
    secrets.fail = true;
    expect(await importDataResult(out), DataImportResult.failed);
    expect(snapshots.readPage(scope, 1)!.comments.single.content, 'original');
    expect(observed, ['original']);
    expect((await TranslationConfig.load())!.key, original.key);
    expect(
        await snapshots.savePage(
            writer, CommentSnapshotPage(2, [SavedComment(content: 'late')])),
        CommentSnapshotSaveResult.stale);
    expect(snapshots.readPage(scope, 2), isNull);
  });

  test('image category restores referenced picture bytes and keeps other files',
      () async {
    final bytes = utf8.encode('sample picture bytes');
    final name = '${sha256.convert(bytes)}.webp';
    final images = await Directory('${root.path}/images').create();
    final file = await File('${images.path}/$name').writeAsBytes(bytes);
    final keep = await File('${images.path}/keep').writeAsString('local');
    await ImageFavoriteManager.add(
        ImageFavorite('book', name, 'image', 1, 1, {}));
    final out = '${root.path}/images.picadata';
    await exportDataToFile(false, out, categories: {BackupCategory.images});
    final preview = Directory('${root.path}/image-archive');
    await extractDataBackup(out, preview);
    expect(
        File('${preview.path}/favorite_images/$name').readAsBytesSync(), bytes);
    expect(File('${preview.path}/favorite_images/keep').existsSync(), isFalse);
    await file.delete();
    expect(await importDataResult(out), DataImportResult.imported);
    expect(file.readAsBytesSync(), bytes);
    expect(keep.readAsStringSync(), 'local');
  });

  testWidgets('restore preview starts with credentials and downloads unchecked',
      (tester) async {
    Set<BackupCategory>? selection;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      selection = await selectBackupCategories(
                          context, BackupCategory.values.toSet(), '恢复');
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final category in [
      BackupCategory.cookies,
      BackupCategory.sources,
      BackupCategory.translationCredentials,
      BackupCategory.translationScripts,
      BackupCategory.downloads
    ]) {
      expect(
          tester
              .widget<CheckboxListTile>(
                  find.widgetWithText(CheckboxListTile, category.title))
              .value,
          isFalse);
    }
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(selection, contains(BackupCategory.browsing));
    expect(selection, isNot(contains(BackupCategory.cookies)));
    expect(selection, isNot(contains(BackupCategory.translationScripts)));
  });

  testWidgets(
      'export preview shows script source only when any saved profile has a script',
      (tester) async {
    SecretStoreRegistry.configure(MemorySecretStore());
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => exportDataSetting(context),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(BackupCategory.translationScripts.title), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    const normal =
        TranslationConfig('https://fixture.example', 'model', '', 'English');
    const script = TranslationConfig(
        'https://fixture.example', '', '', 'English',
        service: TranslationService.script,
        script: 'function translate({texts}) { return {texts}; }');
    await TranslationProfiles('normal', [
      const TranslationProfile('normal', 'Normal', normal),
      const TranslationProfile('script', 'Script', script)
    ]).save();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(BackupCategory.translationScripts.title), findsOneWidget);
    expect(
        tester
            .widget<CheckboxListTile>(find.widgetWithText(
                CheckboxListTile, BackupCategory.translationScripts.title))
            .value,
        isFalse);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

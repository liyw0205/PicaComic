import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HistoryManager histories;
  setUpAll(() async {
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
  tearDownAll(() => root.delete(recursive: true));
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
    AppTranslation.translations = {};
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
  });
}

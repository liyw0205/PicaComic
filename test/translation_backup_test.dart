import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_glossary.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _FailOnceStore extends MemorySecretStore {
  bool fail = false;
  bool failCleanup = false;
  @override
  Future<void> write(String key, String value) async {
    if (key == translationConfigSecret && fail) {
      fail = false;
      throw StateError('secret storage unavailable');
    }
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    if (failCleanup && key.startsWith('data-restore.translation.')) {
      failCleanup = false;
      throw StateError('snapshot cleanup unavailable');
    }
    await super.delete(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PageTranslation library;
  late _FailOnceStore secrets;
  const oldConfig =
      TranslationConfig('https://example.org', 'old', 'local-key', 'English');
  const newConfig = TranslationConfig(
      'https://example.org', 'imported', 'backup-key', '简体中文');
  const scriptIncoming = TranslationConfig(
      'https://fixture.example/api', '', 'fixture-imported-key', 'English',
      service: TranslationService.script,
      script: 'throw new Error("fixture-source-incoming-do-not-execute");',
      profileId: 'script');
  const scriptLocal = TranslationConfig(
      'https://fixture.example/api', '', 'fixture-local-key', 'English',
      service: TranslationService.script,
      script: 'throw new Error("fixture-source-local-do-not-execute");',
      profileId: 'script');
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-backup-');
    App.cachePath = App.dataPath = root.path;
    library = PageTranslation.instance;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secrets = _FailOnceStore();
    SecretStoreRegistry.configure(secrets);
    await library.clearResults(clearGlossaries: true);
    await oldConfig.save();
  });
  tearDownAll(() async {
    library.close();
    await root.delete(recursive: true);
  });

  void insert(String book, String text, {String? scriptDigest}) {
    final db = sqlite3.open('${root.path}/page_translation.db');
    try {
      db.execute('INSERT OR REPLACE INTO results VALUES (?, ?, ?)', [
        jsonEncode([
          'source',
          book,
          'chapter',
          0,
          'English',
          if (scriptDigest != null) {'script': scriptDigest}
        ]),
        'a' * 64,
        jsonEncode([
          {
            'rect': [0, 0, 100, 30],
            'lines': [],
            'original': 'Hello',
            'translation': text,
            'vertical': false,
            'background': 0xffffff,
            'foreground': 0
          }
        ])
      ]);
    } finally {
      db.dispose();
    }
  }

  Future<String> export(String name, Set<BackupCategory> categories) async {
    final path = '${root.path}/$name.picadata';
    await exportDataToFile(false, path, categories: categories);
    return path;
  }

  test(
      'translation-only backup merges missing pages and keeps local corrections and Key',
      () async {
    insert('1', 'backup');
    insert('2', 'second');
    library.saveGlossary(
        'source', '1', 'English', TranslationGlossary({'name': 'Name'}));
    final path = await export('translations', {BackupCategory.translations});
    final extracted = Directory('${root.path}/translation-inspect');
    await extractDataBackup(path, extracted);
    final payload =
        jsonDecode(await File('${extracted.path}/appdata').readAsString())
            as Map;
    expect(inspectBackupCategories(extracted, payload),
        {BackupCategory.translations});
    expect(File('${extracted.path}/translation-provider.json').existsSync(),
        isFalse);
    await library.clearResults(clearGlossaries: true);
    insert('1', 'local correction');
    appdata.settings[27] = '7';
    final result =
        await importDataResult(path, chooseCategories: (available) async {
      expect(available, {BackupCategory.translations});
      return available;
    });
    expect(result, DataImportResult.imported);
    expect(library.libraryEntries(search: 'local correction').single.page.book,
        '1');
    expect(library.libraryEntries(search: 'second').single.page.book, '2');
    expect(library.glossary('source', '1', 'English').terms, {'name': 'Name'});
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(appdata.settings[27], '7');
    expect(
        File('${root.path}/data-restore/journal.json').existsSync(), isFalse);
  });

  test('mixed archive restores only selected translations or credentials',
      () async {
    insert('incoming', 'incoming text');
    library.saveGlossary(
        'source', 'incoming', 'English', TranslationGlossary({'a': 'backup'}));
    await newConfig.save();
    final path = await export('mixed',
        {BackupCategory.translations, BackupCategory.translationCredentials});
    await library.clearResults(clearGlossaries: true);
    insert('local', 'local text');
    library.saveGlossary(
        'source', 'incoming', 'English', TranslationGlossary({'a': 'local'}));
    await oldConfig.save();
    expect(
        await importDataResult(path,
            chooseCategories: (_) async => {BackupCategory.translations}),
        DataImportResult.imported);
    expect(library.libraryEntries().length, 2);
    expect(library.glossary('source', 'incoming', 'English').terms,
        {'a': 'local'});
    expect((await TranslationConfig.load())?.key, 'local-key');
    await library.clearResults(clearGlossaries: true);
    insert('local', 'local text');
    expect(
        await importDataResult(path,
            chooseCategories: (_) async =>
                {BackupCategory.translationCredentials}),
        DataImportResult.imported);
    expect(library.libraryEntries().single.page.book, 'local');
    expect((await TranslationConfig.load())?.key, 'backup-key');
  });

  test('credentials are a separately selected sensitive category', () async {
    await newConfig.save();
    final path =
        await export('credentials', {BackupCategory.translationCredentials});
    final inspect = Directory('${root.path}/credential-inspect');
    final manifest = await extractDataBackup(path, inspect);
    expect(manifest['sensitive'], contains('translation-provider.json'));
    expect(File('${inspect.path}/page_translation.db').existsSync(), isFalse);
    insert('keep', 'keep text');
    await oldConfig.save();
    expect(await importDataResult(path, chooseCategories: (_) async => null),
        DataImportResult.cancelled);
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(await importDataResult(path), DataImportResult.imported);
    expect((await TranslationConfig.load())?.key, 'backup-key');
    expect(library.libraryEntries().single.page.book, 'keep');
  });

  test('credential archive round-trips every profile and the active selection',
      () async {
    await TranslationProfiles('b', [
      const TranslationProfile('a', 'Local', oldConfig),
      const TranslationProfile('b', 'Imported', newConfig)
    ]).save();
    final path =
        await export('profiles', {BackupCategory.translationCredentials});
    await TranslationProfiles(
        'a', [const TranslationProfile('a', 'Only', oldConfig)]).save();
    expect(await importDataResult(path), DataImportResult.imported);
    final profiles = (await TranslationProfiles.load())!;
    expect(profiles.entries.map((entry) => entry.name), ['Local', 'Imported']);
    expect(profiles.entries.first.config.key, 'local-key');
    expect(profiles.activeConfig.key, 'backup-key');
    expect(profiles.active, 'b');
  });

  test('failed secure storage restores both live database and old credentials',
      () async {
    insert('incoming', 'incoming text');
    await newConfig.save();
    final path = await export('combined',
        {BackupCategory.translations, BackupCategory.translationCredentials});
    await library.clearResults(clearGlossaries: true);
    insert('local', 'local text');
    await oldConfig.save();
    secrets.fail = true;
    expect(await importDataResult(path), DataImportResult.failed);
    expect(library.libraryEntries().single.page.book, 'local');
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(
        File('${root.path}/data-restore/journal.json').existsSync(), isFalse);
  });

  test(
      'startup recovery rolls credentials back without putting them in the journal',
      () async {
    final transaction = await DataRestoreTransaction.prepare(root.path, {},
        restoreTranslationConfig: true);
    final id = transaction.state['id'];
    transaction.apply();
    await newConfig.save();
    final journal = await transaction.journal.readAsString();
    expect(journal, isNot(contains('local-key')));
    expect(journal, isNot(contains('backup-key')));
    await recoverPendingDataRestore(root.path);
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(await secrets.read('data-restore.translation.$id'), isNull);
  });

  test('rollback removes imported credentials when no previous Key existed',
      () async {
    await secrets.delete(translationConfigSecret);
    final transaction = await DataRestoreTransaction.prepare(root.path, {},
        restoreTranslationConfig: true);
    transaction.apply();
    await newConfig.save();
    await recoverPendingDataRestore(root.path);
    expect(await TranslationConfig.load(), isNull);
  });

  test('credential rollback and snapshot cleanup can be retried after failure',
      () async {
    final transaction = await DataRestoreTransaction.prepare(root.path, {},
        restoreTranslationConfig: true);
    final snapshotKey = 'data-restore.translation.${transaction.state['id']}';
    transaction.apply();
    await newConfig.save();
    secrets.fail = true;
    await expectLater(recoverPendingDataRestore(root.path), throwsStateError);
    expect(transaction.journal.existsSync(), isTrue);
    expect(await secrets.read(snapshotKey), isNotNull);
    secrets.failCleanup = true;
    await expectLater(recoverPendingDataRestore(root.path), throwsStateError);
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(transaction.journal.existsSync(), isTrue);
    await recoverPendingDataRestore(root.path);
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(await secrets.read(snapshotKey), isNull);
    expect(transaction.journal.existsSync(), isFalse);
  });

  test('committed credentials remain imported when cleanup is retried',
      () async {
    final transaction = await DataRestoreTransaction.prepare(root.path, {},
        restoreTranslationConfig: true);
    final snapshotKey = 'data-restore.translation.${transaction.state['id']}';
    transaction.apply();
    await newConfig.save();
    transaction.commit();
    secrets.failCleanup = true;
    await expectLater(transaction.recover(), throwsStateError);
    expect((await TranslationConfig.load())?.key, 'backup-key');
    expect(await secrets.read(snapshotKey), isNotNull);
    await recoverPendingDataRestore(root.path);
    expect((await TranslationConfig.load())?.key, 'backup-key');
    expect(await secrets.read(snapshotKey), isNull);
    expect(transaction.journal.existsSync(), isFalse);
  });

  test('invalid translation data is rejected before touching local data or Key',
      () async {
    insert('invalid', 'text');
    final stage = await Directory('${root.path}/invalid-stage').create();
    library.snapshotTo('${stage.path}/page_translation.db');
    final db = sqlite3.open('${stage.path}/page_translation.db');
    db.execute("UPDATE results SET digest='bad'");
    db.dispose();
    await File('${stage.path}/appdata')
        .writeAsString('{"backupCategories":["translations"]}');
    await writeBackupManifest(stage, selective: true);
    final path = '${root.path}/invalid.picadata';
    await writeDataBackupArchive(stage, path);
    expect(await importDataResult(path), DataImportResult.failed);
    expect(library.libraryEntries().single.page.book, 'invalid');
    expect((await TranslationConfig.load())?.key, 'local-key');
  });

  test('script source and Key archives are separate sensitive categories',
      () async {
    await scriptIncoming.save();
    final path = await export('script-both', {
      BackupCategory.translationCredentials,
      BackupCategory.translationScripts
    });
    final inspect = Directory('${root.path}/script-inspect');
    final manifest = await extractDataBackup(path, inspect);
    expect(manifest['sensitive'],
        containsAll(['translation-provider.json', 'translation-scripts.json']));
    final credentialText =
        await File('${inspect.path}/translation-provider.json').readAsString();
    final sourceText =
        await File('${inspect.path}/translation-scripts.json').readAsString();
    expect(credentialText, contains('fixture-imported-key'));
    expect(credentialText, isNot(contains('do-not-execute')));
    expect(sourceText, contains('fixture-source-incoming-do-not-execute'));
    expect(sourceText, isNot(contains('fixture-imported-key')));
    expect(sourceText, isNot(contains('local-key')));
  });

  test(
      'source-only restore clears a changed script Key and preserves other profiles',
      () async {
    await scriptIncoming.save();
    final path =
        await export('script-source', {BackupCategory.translationScripts});
    await scriptLocal.save();
    expect(await importDataResult(path), DataImportResult.imported);
    final profiles = (await TranslationProfiles.load())!;
    expect(profiles.activeConfig.script, scriptIncoming.script);
    expect(profiles.activeConfig.key, isEmpty);
    expect(profiles.entries.first.config.key, 'local-key');
    await scriptIncoming.withKey('fixture-kept-key').save();
    expect(await importDataResult(path), DataImportResult.imported);
    expect((await TranslationConfig.load())?.key, 'fixture-kept-key');
  });

  test(
      'Key-only restore rejects missing source before changing data; matching source allows it',
      () async {
    await scriptIncoming.save();
    final path = await export(
        'script-credentials', {BackupCategory.translationCredentials});
    await scriptLocal.save();
    insert('keep-script', 'local text');
    expect(await importDataResult(path), DataImportResult.failed);
    expect((await TranslationConfig.load())?.script, scriptLocal.script);
    expect((await TranslationConfig.load())?.key, 'fixture-local-key');
    expect(library.libraryEntries().single.page.book, 'keep-script');
    await scriptIncoming.withKey('').save();
    expect(await importDataResult(path), DataImportResult.imported);
    expect((await TranslationConfig.load())?.key, 'fixture-imported-key');
    expect((await TranslationConfig.load())?.script, scriptIncoming.script);
  });

  test(
      'source-only collision fails before mutation; combined restore is explicit',
      () async {
    await scriptIncoming.save();
    final path = await export('script-collision', {
      BackupCategory.translationCredentials,
      BackupCategory.translationScripts,
      BackupCategory.translations
    });
    await oldConfig.withProfile('script').save();
    insert('collision-local-page', 'keep local text');
    expect(
        await importDataResult(path,
            chooseCategories: (_) async => {BackupCategory.translationScripts}),
        DataImportResult.failed);
    expect(
        (await TranslationConfig.load())?.service, TranslationService.openai);
    expect((await TranslationConfig.load())?.key, 'local-key');
    expect(library.libraryEntries().single.page.book, 'collision-local-page');
    expect(await importDataResult(path), DataImportResult.imported);
    expect((await TranslationConfig.load())?.script, scriptIncoming.script);
    expect((await TranslationConfig.load())?.key, 'fixture-imported-key');
  });

  test(
      'combined restore saves source without execution and rollback restores source and Key',
      () async {
    await scriptIncoming.save();
    insert('script-backup-page', 'incoming text');
    final path = await export('script-combined', {
      BackupCategory.translationCredentials,
      BackupCategory.translationScripts,
      BackupCategory.translations
    });
    await scriptLocal.save();
    await library.clearResults();
    insert('script-local-page', 'local text');
    secrets.fail = true;
    expect(await importDataResult(path), DataImportResult.failed);
    expect((await TranslationConfig.load())?.script, scriptLocal.script);
    expect((await TranslationConfig.load())?.key, 'fixture-local-key');
    expect(library.libraryEntries().single.page.book, 'script-local-page');
    expect(await importDataResult(path), DataImportResult.imported);
    expect((await TranslationConfig.load())?.script, scriptIncoming.script);
    expect((await TranslationConfig.load())?.key, 'fixture-imported-key');
  });

  test('startup rollback keeps source and credentials out of its journal',
      () async {
    await scriptLocal.save();
    final transaction = await DataRestoreTransaction.prepare(root.path, {},
        restoreTranslationConfig: true);
    transaction.apply();
    await scriptIncoming.save();
    final journal = await transaction.journal.readAsString();
    expect(journal, isNot(contains('do-not-execute')));
    expect(journal, isNot(contains('fixture-local-key')));
    expect(journal, isNot(contains('fixture-imported-key')));
    await recoverPendingDataRestore(root.path);
    expect((await TranslationConfig.load())?.script, scriptLocal.script);
    expect((await TranslationConfig.load())?.key, 'fixture-local-key');
  });

  test(
      'translation archive keeps legacy and both script variants without source or Key',
      () async {
    final a = scriptIncoming.scriptDigest!, b = scriptLocal.scriptDigest!;
    insert('variants', 'legacy');
    insert('variants', 'first script', scriptDigest: a);
    insert('variants', 'second script', scriptDigest: b);
    final path =
        await export('script-variant-results', {BackupCategory.translations});
    await library.clearResults();
    insert('variants', 'local correction', scriptDigest: a);
    expect(await importDataResult(path), DataImportResult.imported);
    final entries = library.libraryEntries();
    expect(entries, hasLength(3));
    expect(entries.map((e) => e.scriptDigest).toSet(), {null, a, b});
    expect(
        entries
            .singleWhere((e) => e.scriptDigest == a)
            .blocks
            .single
            .translation,
        'local correction');
    expect((await TranslationConfig.load())?.key, 'local-key');
  });
}

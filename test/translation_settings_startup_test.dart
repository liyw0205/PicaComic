import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('settings startup preserves provider and previously translated pages',
      () async {
    final root = await Directory.systemTemp.createTemp('translation-startup-');
    addTearDown(() => root.delete(recursive: true));
    App.cachePath = App.dataPath = root.path;
    final db = sqlite3.open('${root.path}/page_translation.db');
    addTearDown(db.dispose);
    db.execute(
        'CREATE TABLE results(id TEXT PRIMARY KEY, digest TEXT, blocks TEXT)');
    db.execute('INSERT INTO results VALUES (?, ?, ?)', ['p1', 'd', '[]']);
    SecretStoreRegistry.configure(MemorySecretStore());
    await const TranslationConfig(
            'https://example.org', 'test', 'fixture', 'English')
        .save();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await Appdata().readSettings(prefs);
    expect(db.select('SELECT id FROM results').single['id'], 'p1');
    expect((await TranslationConfig.load())?.key, 'fixture');
  });
}

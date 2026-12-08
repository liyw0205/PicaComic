import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reader enqueues distinct source snapshots without persisting the Key',
      () async {
    final root = await Directory.systemTemp.createTemp('reader-script-tasks-');
    App.dataPath = App.cachePath = root.path;
    SecretStoreRegistry.configure(MemorySecretStore());
    const first = TranslationConfig(
        'https://fixture.example/api', '', 'fixture-first-key', 'English',
        service: TranslationService.script,
        profileId: 'script',
        script: 'function translate({texts}) { return {texts}; }');
    const second = TranslationConfig(
        'https://fixture.example/api', '', 'fixture-second-key', 'English',
        service: TranslationService.script,
        profileId: 'script',
        script:
            'function translate({texts}) { return {texts:texts.reverse()}; }');
    final book = NhentaiReadingData('Fixture', 'fixture');
    final queue = ReaderTranslationTasks.queue;
    addTearDown(() async {
      await queue.clear();
      queue.dispose();
      PageTranslation.instance.close();
      await root.delete(recursive: true);
    });
    await first.save();
    ReaderTranslationTasks.enqueue(book, 0, 1, first);
    final oldId = queue.list().single.id;
    queue.pause(oldId);
    await queue.idle;
    await second.save();
    ReaderTranslationTasks.enqueue(book, 0, 1, second);
    final newId = queue.list().singleWhere((t) => t.id != oldId).id;
    queue.pause(newId);
    await queue.idle;
    ReaderTranslationTasks.enqueue(book, 0, 1, second);
    expect(queue.list(), hasLength(2));
    final persisted = ChapterTasks(
        ReaderTranslationTasks.path, (_) => throw StateError('No execution'));
    try {
      final profiles = (await TranslationProfiles.load())!;
      for (final task in persisted.list()) {
        final expected = task.id == oldId ? first : second;
        expect(
            (jsonDecode(task.id) as List)
                .whereType<Map>()
                .singleWhere((item) => item.containsKey('script')),
            {'script': expected.scriptDigest});
        expect(task.context['script'], expected.scriptDefinition!.toJson());
        expect(jsonEncode(task.context), isNot(contains('fixture-first-key')));
        expect(jsonEncode(task.context), isNot(contains('fixture-second-key')));
        final resolved = profiles.forTask(task.context)!;
        expect(resolved.script, expected.script);
        expect(resolved.scriptDigest, expected.scriptDigest);
        expect(resolved.key, 'fixture-second-key');
      }
    } finally {
      persisted.dispose();
    }
  });
}

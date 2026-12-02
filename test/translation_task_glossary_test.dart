import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_glossary.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('chapter tasks keep their glossary snapshot and distinct revisions',
      () async {
    final root = await Directory.systemTemp.createTemp('task-glossary-');
    App.cachePath = App.dataPath = root.path;
    final library = PageTranslation.instance;
    final queue = ReaderTranslationTasks.queue;
    addTearDown(() async {
      await queue.clear();
      queue.dispose();
      library.close();
      await root.delete(recursive: true);
    });
    final book = NhentaiReadingData('Test book', '1');
    const config =
        TranslationConfig('https://example.org', 'test', 'secret', 'English');
    void enqueueAndPause([TranslationConfig value = config]) {
      ReaderTranslationTasks.enqueue(book, 1, 2, value);
      for (final task in queue.list()) {
        queue.pause(task.id);
      }
    }

    enqueueAndPause();
    await queue.idle;
    final legacyId =
        jsonEncode(['nhentai', '1', '1', 'English', config.base, config.model]);
    expect(queue.list().single.id, legacyId);
    final glossary = TranslationGlossary({'name': 'Name'});
    library.saveGlossary('nhentai', '1', 'English', glossary);
    enqueueAndPause();
    await queue.idle;
    final task = queue.list().first;
    expect(task.context['glossary'], {'name': 'Name'});
    expect(task.context.toString(), isNot(contains('secret')));
    library.saveGlossary(
        'nhentai', '1', 'English', TranslationGlossary({'name': 'Renamed'}));
    enqueueAndPause();
    await queue.idle;
    expect(queue.list().length, 3);
    expect(queue.list().first.context['glossary'], {'name': 'Renamed'});
    expect(queue.list().first.id, isNot(task.id));
    expect(
        queue
            .list()
            .firstWhere((item) => item.id == task.id)
            .context['glossary'],
        {'name': 'Name'});
    const withPrompt = TranslationConfig(
        'https://example.org', 'test', 'secret', 'English',
        prompt: 'Use short dialogue.', profileId: 'named');
    enqueueAndPause(withPrompt);
    await queue.idle;
    final configured = queue.list().first;
    expect(configured.context['profile'], 'named');
    expect(configured.context['prompt'], 'Use short dialogue.');
    expect(configured.context.toString(), isNot(contains('secret')));
    expect(queue.list().length, 4);
    await library.clearResults();
    expect(
        library.glossary('nhentai', '1', 'English').terms, {'name': 'Renamed'});
    await library.clearResults(clearGlossaries: true);
    expect(library.glossary('nhentai', '1', 'English').terms, isEmpty);
  });
}

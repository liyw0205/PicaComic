import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'chapter execution uses the old script snapshot and shares the single-page cache identity',
      () async {
    final root =
        await Directory.systemTemp.createTemp('reader-script-chapter-');
    App.dataPath = App.cachePath = root.path;
    SecretStoreRegistry.configure(MemorySecretStore());
    final directory =
        await Directory('${root.path}/Book/1').create(recursive: true);
    final bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
    await File('${directory.path}/1.png').writeAsBytes(bytes);
    final library = LocalLibrary.instance;
    final scan = library.scan(
        LocalLibraryLocation.file('${root.path}/Book', 'Book'),
        LocalScanMode.book);
    await scan.scan();
    await scan.commit();
    final location = library.index.roots.single;
    final book = LocalFolderReadingData(library.index.books(location.id).single,
        location, library.index, library.images);
    const first = TranslationConfig(
        'https://fixture.example', '', 'fixture-first-key', 'English',
        service: TranslationService.script,
        profileId: 'script',
        script:
            'function translate({texts}) { return {texts:texts.map(t => "Old snapshot: " + t), glossary:{Hello:"Suggested"}}; }');
    const second = TranslationConfig(
        'https://fixture.example', '', 'fixture-second-key', 'English',
        service: TranslationService.script,
        profileId: 'script',
        script:
            'function translate({texts}) { return {texts:texts.map(t => "New snapshot: " + t)}; }');
    final page = book.translationPage(1, 0);
    final seed = PageTranslation(
        '${root.path}/page_translation.db',
        (_) async => [
              TextBlock(
                  rect: const PixelRect(80, 60, 250, 140),
                  lines: [],
                  text: 'Hello',
                  vertical: false,
                  background: 0xffffff,
                  foreground: 0)
            ]);
    await seed.translate(
        page, 'English', () async => bytes, (_) async => ['Legacy']);
    seed.close();
    final queue = ReaderTranslationTasks.queue;
    addTearDown(() async {
      await queue.clear();
      queue.dispose();
      PageTranslation.instance.close();
      library.images.close();
      library.index.close();
      await root.delete(recursive: true);
    });
    await first.save();
    ReaderTranslationTasks.enqueue(book, 1, 1, first);
    final oldId = queue.list().single.id;
    queue.pause(oldId);
    await queue.idle;
    await second.save();
    final oldTask = queue.list().single;
    final oldProcess = await queue.prepare(oldTask);
    await oldProcess(0, () {});
    final translations = PageTranslation.instance;
    expect(
        translations
            .libraryEntries()
            .singleWhere((e) => e.scriptDigest == first.scriptDigest)
            .blocks
            .single
            .translation,
        'Old snapshot: Hello');
    ReaderTranslationTasks.enqueue(book, 1, 1, second);
    final newTask = queue.list().singleWhere((t) => t.id != oldId);
    queue.pause(newTask.id);
    await queue.idle;
    final newProcess = await queue.prepare(newTask);
    await newProcess(0, () {});
    expect(translations.libraryEntries(), hasLength(3));
    expect(
        translations
            .libraryEntries()
            .singleWhere((e) => e.scriptDigest == second.scriptDigest)
            .blocks
            .single
            .translation,
        'New snapshot: Hello');
    expect(
        await translations.translate(page, 'English', () async => bytes,
            (_) => fail('Single-page call should join the chapter cache'),
            scriptDigest: first.scriptDigest),
        isNotNull);
    expect(translations.glossary(page.source, page.book, 'English').terms,
        isEmpty);
    expect(translations.libraryEntries().map((e) => e.rawBlocks).join(),
        isNot(contains('fixture-first-key')));
    expect(translations.libraryEntries().map((e) => e.rawBlocks).join(),
        isNot(contains('fixture-second-key')));
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'persisted local translation resumes from the index and rejects changed pages or removed roots',
      () async {
    final temp = await Directory.systemTemp.createTemp('local-translation-');
    App.dataPath = App.cachePath = temp.path;
    SecretStoreRegistry.configure(MemorySecretStore());
    const config = TranslationConfig(
        'https://example.org', 'fixture', 'secret', 'English');
    await config.save();
    final directory =
        await Directory('${temp.path}/Book/2').create(recursive: true);
    for (final page in ['2', '10']) {
      await File('${directory.path}/$page.png').writeAsBytes([1]);
    }
    final other = await Directory('${temp.path}/Book/3').create();
    await File('${other.path}/1.png').writeAsBytes([1]);
    final library = LocalLibrary.instance;
    final location = LocalLibraryLocation.file('${temp.path}/Book', 'Book');
    Future<void> rescan() async {
      final task = library.scan(location, LocalScanMode.book);
      await task.scan();
      await task.commit();
    }

    await rescan();
    final root = library.index.roots.single;
    final original = library.index.books(root.id).single;
    final data =
        LocalFolderReadingData(original, root, library.index, library.images);
    final queue = ReaderTranslationTasks.queue;
    addTearDown(() async {
      await queue.clear();
      queue.dispose();
      PageTranslation.instance.close();
      library.images.close();
      library.index.close();
      await temp.delete(recursive: true);
    });
    ReaderTranslationTasks.enqueue(data, 1, 2, config);
    final id = queue.list().single.id;
    queue.pause(id);
    await queue.idle;
    final saved = queue.list().single;
    expect(saved.context['book']['source'], 'local-folder');
    expect(saved.context.toString(), isNot(contains('secret')));
    expect(await queue.prepare(saved), isA<Function>());
    await File('${other.path}/2.png').writeAsBytes([2]);
    await rescan();
    expect(await queue.prepare(saved), isA<Function>());
    await Directory('${temp.path}/Book/1').create();
    await File('${temp.path}/Book/1/1.png').writeAsBytes([1]);
    await rescan();
    expect(await queue.prepare(saved), isA<Function>());
    await File('${directory.path}/2.png').rename('${directory.path}/20.png');
    await rescan();
    await expectLater(queue.prepare(saved), throwsA(isA<TranslationError>()));
    await library.index.remove(root.id);
    await expectLater(queue.prepare(saved), throwsA(isA<TranslationError>()));
    expect(queue.list().single.state.name, 'paused');
  });
}

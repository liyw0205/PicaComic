import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

class _Network extends PicacgNetwork {
  _Network() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);
  final chapters = <(String, String, int)>[];

  @override
  Future<Res<List<String>>> getComicContentForChapter(
      String id, String chapterId, int expectedOrder) async {
    chapters.add((id, chapterId, expectedOrder));
    return const Res.error('fixture stops before OCR');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'persisted translation contexts preserve stable chapters and source reads',
      () async {
    final root = await Directory.systemTemp.createTemp('follow-translation-');
    App.cachePath = App.dataPath = root.path;
    SecretStoreRegistry.configure(MemorySecretStore());
    const config = TranslationConfig(
        'https://example.org', 'fixture', 'secret', 'English');
    await config.save();
    final queue = ReaderTranslationTasks.queue;
    final network = _Network();
    final previousNetwork = PicacgNetwork.cache;
    PicacgNetwork.cache = network;
    final customChapters = <String>[];
    final source = ComicSource.named(
        name: 'Fixture',
        key: 'fixture',
        filePath: 'fixture',
        loadComicPages: (_, chapter) async {
          customChapters.add(chapter!);
          return const Res.error('fixture stops before OCR');
        });
    ComicSource.sources.add(source);
    addTearDown(() async {
      await queue.clear();
      queue.dispose();
      PageTranslation.instance.close();
      PicacgNetwork.cache = previousNetwork;
      ComicSource.sources.remove(source);
      await root.delete(recursive: true);
    });
    final books = <ReadingData>[
      PicacgReadingData.fromChapters(
          'Pica', 'book', {'new': 'Same', 'old': 'Same'}),
      CustomReadingData(
          'book', 'Custom', source, {'new': 'Same', 'old': 'Same'})
    ];
    for (final book in books) {
      book.useDownloadedChapters = false;
      ReaderTranslationTasks.enqueue(book, 1, 1, config);
      final task = queue.list().first;
      queue.pause(task.id);
      await queue.idle;
      // Preparation reconstructs the book from the SQLite JSON context.
      await expectLater(queue.prepare(queue.list().first), throwsStateError);
      expect(task.context['book']['useDownloadedChapters'], isFalse);
      expect(task.context.toString(), isNot(contains('secret')));
    }
    expect(network.chapters, [('book', 'new', 1)]);
    expect(customChapters, ['new']);
  });
}

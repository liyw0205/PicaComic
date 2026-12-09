import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PageTranslation library;
  late String dbPath;
  int recognized = 0, sent = 0;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('translation-library-');
    App.cachePath = App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    recognized = sent = 0;
    dbPath = '${root.path}/${DateTime.now().microsecondsSinceEpoch}.db';
    library = PageTranslation(dbPath, (_) async {
      recognized++;
      const rect = PixelRect(80, 60, 250, 140);
      return [
        TextBlock(
            rect: rect,
            lines: [],
            text: 'Hello',
            vertical: false,
            background: 0xffffff,
            foreground: 0)
      ];
    },
        renderStyle: () =>
            const TranslationStyle(removal: TranslationRemoval.plate));
  });
  tearDown(() => library.close());
  const first = (source: 'source-a', book: '42', chapter: 'c1', index: 0);
  const second = (source: 'source-b', book: '42', chapter: 'c1', index: 0);
  Future<List<String>> request(List<String> lines) async {
    sent++;
    return ['你好'];
  }

  Future<Uint8List> bytes() =>
      File('test/fixtures/page_translation/sample_page.png').readAsBytes();

  test('search, scope filters, pagination and title metadata survive reopening',
      () async {
    final original = await bytes();
    await library.translate(first, '简体中文', () async => original, request,
        bookTitle: 'First book');
    await library.translate(second, 'English', () async => original, request,
        bookTitle: 'Other book');
    expect(library.libraryEntries().length, 2);
    expect(library.librarySources, ['source-a', 'source-b']);
    expect(library.libraryLanguages, ['English', '简体中文']);
    expect(library.libraryEntries(search: 'HELLO').length, 2);
    expect(library.libraryEntries(search: '你好').length, 2);
    expect(
        library.libraryEntries(search: 'first').single.page.source, 'source-a');
    expect(
        library.libraryEntries(source: 'source-b').single.title, 'Other book');
    expect(library.libraryEntries(language: '简体中文').single.page, first);
    expect(library.libraryEntries(limit: 1).single.page, second);
    expect(library.libraryEntries(limit: 1, offset: 1).single.page, first);
    expect(library.libraryEntries(search: 'missing'), isEmpty);
    library.close();
    library = PageTranslation(dbPath, (_) => fail('should not run OCR'));
    expect(
        library.libraryEntries(search: 'first').single.page.source, 'source-a');
  });

  test('manual edits invalidate only rendered images and preserve original OCR',
      () async {
    final original = await bytes();
    final before =
        await library.translate(first, '简体中文', () async => original, request);
    final entry = library.libraryEntries().single;
    await library.editEntry(entry, ['  校对后的译文  ']);
    expect(library.libraryEntries().single.blocks.single.translation, '校对后的译文');
    final image =
        await library.cachedImage(first, '简体中文', () async => original);
    expect(image, isNotNull);
    expect(image, isNot(before));
    await library.translate(first, '简体中文', () async => original, request);
    expect((recognized, sent), (1, 1));
    await expectLater(
        library.editEntry(entry, ['stale']), throwsA(isA<TranslationError>()));
    final current = library.libraryEntries().single;
    await expectLater(
        library.editEntry(current, ['  ']), throwsA(isA<TranslationError>()));
    expect(library.libraryEntries().single.blocks.single.translation, '校对后的译文');
  });

  test('deleting one language preserves other sources, languages and OCR',
      () async {
    final original = await bytes();
    await library.translate(first, 'English', () async => original, request);
    await library.translate(first, '简体中文', () async => original, request);
    await library.translate(second, 'English', () async => original, request);
    final entry =
        library.libraryEntries(source: 'source-a', language: 'English').single;
    await library.deleteEntries({entry.id});
    expect(library.libraryEntries().length, 2);
    expect(library.libraryEntries(source: 'source-a', language: 'English'),
        isEmpty);
    await library.translate(first, 'English', () async => original, request);
    expect((recognized, sent), (2, 4));
  });

  test('deleting an active result waits until its replacement finishes',
      () async {
    final original = await bytes();
    await library.translate(first, 'English', () async => original, request);
    final entry = library.libraryEntries().single;
    final sending = Completer<void>(), release = Completer<List<String>>();
    final pending =
        library.translate(first, 'English', () async => original, (_) {
      sending.complete();
      return release.future;
    }, replace: true);
    await sending.future;
    var deleted = false;
    final deletion =
        library.deleteEntries({entry.id}).then((_) => deleted = true);
    await Future<void>.delayed(Duration.zero);
    expect(deleted, isFalse);
    release.complete(['replacement']);
    await pending;
    await deletion;
    expect(library.libraryEntries(), isEmpty);
  });

  test('restore drains cached rendering and rejects concurrent mutations',
      () async {
    final original = await bytes();
    await library.translate(first, 'English', () async => original, request);
    final entry = library.libraryEntries().single;
    final image = Completer<Uint8List>();
    final pending = library.cachedImage(first, 'English', () => image.future);
    var restored = false;
    final restoring = library.beginRestore().then((_) => restored = true);
    await Future<void>.delayed(Duration.zero);
    expect(restored, isFalse);
    await expectLater(library.clearResults(), throwsA(isA<TranslationError>()));
    await expectLater(library.editEntry(entry, ['blocked']),
        throwsA(isA<TranslationError>()));
    await expectLater(
        library.deleteEntries({entry.id}), throwsA(isA<TranslationError>()));
    expect(await library.cachedImage(first, 'English', bytes), isNull);
    image.complete(original);
    expect(await pending, isNotNull);
    await restoring;
    library.closeForRestore();
    expect(library.libraryEntries(), isEmpty);
    expect(library.librarySources, isEmpty);
    library.reopenForRestore();
    await expectLater(
        library.deleteEntries({entry.id}), throwsA(isA<TranslationError>()));
    library.finishRestore();
    expect(library.libraryEntries().single.rawBlocks, entry.rawBlocks);
  });

  test('edits and deletions already waiting for a page cannot cross a restore',
      () async {
    final original = await bytes();
    await library.translate(first, 'English', () async => original, request);
    final entry = library.libraryEntries().single;
    final sending = Completer<void>(), release = Completer<List<String>>();
    final pending =
        library.translate(first, 'English', () async => original, (_) {
      sending.complete();
      return release.future;
    }, replace: true);
    await sending.future;
    final edit = expectLater(
        library.editEntry(entry, ['stale']), throwsA(isA<TranslationError>()));
    final deletion = expectLater(
        library.deleteEntries({entry.id}), throwsA(isA<TranslationError>()));
    final restoring = library.beginRestore();
    release.complete(['replacement']);
    await Future.wait([pending, edit, deletion, restoring]);
    library.finishRestore();
    expect(library.libraryEntries().single.blocks.single.translation,
        'replacement');
  });
}

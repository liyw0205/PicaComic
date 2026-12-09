import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_backup.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  const style = TranslationStyle(removal: TranslationRemoval.plate);
  TestWidgetsFlutterBinding.ensureInitialized();
  const page = (source: 'fixture', book: 'book', chapter: 'chapter', index: 0);
  const first = TranslationConfig('https://fixture.example', '', '', 'English',
      service: TranslationService.script,
      script:
          'function translate({texts}) { return {texts:texts.map(t => "A:" + t)}; }');
  const second = TranslationConfig('https://fixture.example', '', '', 'English',
      service: TranslationService.script,
      script:
          'function translate({texts}) { return {texts:texts.map(t => "Second fixture translated " + t)}; }');

  test(
      'script variants preserve legacy results and reuse OCR across restart and restore',
      () async {
    final root = await Directory.systemTemp.createTemp('script-cache-');
    App.dataPath = App.cachePath = root.path;
    final path = '${root.path}/pages.db';
    final original =
        await File('test/fixtures/page_translation/sample_page.png')
            .readAsBytes();
    var ocr = 0;
    var library = PageTranslation(path, (_) async {
      ocr++;
      return [
        TextBlock(
            rect: const PixelRect(80, 60, 250, 140),
            lines: [],
            text: 'Hello',
            vertical: false,
            background: 0xffffff,
            foreground: 0)
      ];
    }, renderStyle: () => style);
    try {
      final legacy = await library.translate(
          page, 'English', () async => original, (_) async => ['Legacy']);
      final imageA = await library.translate(
          page, 'English', () async => original, first.translate,
          scriptDigest: first.scriptDigest);
      final imageB = await library.translate(
          page, 'English', () async => original, second.translate,
          scriptDigest: second.scriptDigest);
      expect(imageA, isNot(imageB));
      expect(imageA, isNot(legacy));
      expect(ocr, 1);
      expect(library.libraryEntries().map((e) => e.scriptDigest).toSet(),
          {null, first.scriptDigest, second.scriptDigest});
      library.close();
      library = PageTranslation(path, (_) => fail('No OCR after restart'),
          renderStyle: () => style);
      expect(
          await library.cachedImage(
              page, 'English', () => throw const SocketException('offline'),
              scriptDigest: first.scriptDigest),
          imageA);
      await CacheManager().deleteKeyword('translation-v1-');
      expect(
          await library.cachedImage(page, 'English', () async => original,
              scriptDigest: second.scriptDigest),
          imageB);
      expect(
          await library.translate(page, 'English', () async => original,
              (_) => fail('Cached script never executes'),
              scriptDigest: first.scriptDigest),
          imageA);
      expect(await library.cachedImage(page, 'English', () async => original),
          legacy);
      validateTranslationBackup(path);
      final restoredPath = '${root.path}/restored.db';
      mergeTranslationBackup(restoredPath, path);
      final restored = PageTranslation(
          restoredPath, (_) => fail('No restored OCR'),
          renderStyle: () => style);
      try {
        expect(restored.libraryEntries(), hasLength(3));
        expect(
            await restored.cachedImage(page, 'English', () async => original,
                scriptDigest: first.scriptDigest),
            imageA);
        expect(
            await restored.cachedImage(page, 'English', () async => original,
                scriptDigest: second.scriptDigest),
            imageB);
        final entryB = restored
            .libraryEntries()
            .singleWhere((e) => e.scriptDigest == second.scriptDigest);
        await restored.editEntry(entryB, ['Corrected B']);
        expect(
            await restored.cachedImage(page, 'English', () async => original,
                scriptDigest: second.scriptDigest),
            isNot(imageB));
        expect(
            await restored.cachedImage(page, 'English', () async => original,
                scriptDigest: first.scriptDigest),
            imageA);
        final entryA = restored
            .libraryEntries()
            .singleWhere((e) => e.scriptDigest == first.scriptDigest);
        await restored.deleteEntries({entryA.id});
        expect(restored.libraryEntries(), hasLength(2));
        expect(
            await restored.cachedImage(
                page, 'English', () => fail('Missing variant'),
                scriptDigest: first.scriptDigest),
            isNull);
        await restored.translate(
            page, 'English', () async => original, first.translate,
            scriptDigest: first.scriptDigest);
        expect(restored.libraryEntries(), hasLength(3));
      } finally {
        restored.close();
      }
      expect(ocr, 1);
    } finally {
      library.close();
      await root.delete(recursive: true);
    }
  });

  test(
      'backup accepts only strict five or six dimensions, excluding OCR variants',
      () async {
    final root =
        await Directory.systemTemp.createTemp('script-key-validation-');
    final path = '${root.path}/pages.db';
    PageTranslation(path, (_) => fail('No execution')).close();
    final db = sqlite3.open(path);
    final prefix = ['fixture', 'book', 'chapter', 0, 'English'];
    try {
      for (final key in [
        prefix,
        [
          ...prefix,
          {'script': first.scriptDigest}
        ]
      ]) {
        db.execute('INSERT OR REPLACE INTO results VALUES (?, ?, ?)',
            [jsonEncode(key), 'a' * 64, '[]']);
        expect(() => validateTranslationBackup(path), returnsNormally);
      }
      for (final variant in [
        null,
        'a' * 64,
        {},
        {'script': 'a' * 63},
        {'script': 'G' * 64},
        {'script': 7},
        {'script': first.scriptDigest, 'key': 'unexpected'}
      ]) {
        final key = [...prefix, variant];
        expect(isTranslationCacheKey(key), isFalse);
        db.execute('DELETE FROM results');
        db.execute('INSERT INTO results VALUES (?, ?, ?)',
            [jsonEncode(key), 'a' * 64, '[]']);
        expect(() => validateTranslationBackup(path), throwsFormatException);
      }
      final ocrVariant = [
        'fixture',
        'book',
        'chapter',
        0,
        '@ocr:v1',
        {'script': first.scriptDigest}
      ];
      expect(isTranslationCacheKey(ocrVariant), isFalse);
      db.execute('DELETE FROM results');
      db.execute('INSERT INTO results VALUES (?, ?, ?)',
          [jsonEncode(ocrVariant), 'a' * 64, '[]']);
      expect(() => validateTranslationBackup(path), throwsFormatException);
      final library = PageTranslation(path, (_) => fail('No execution'));
      try {
        expect(library.libraryEntries(), isEmpty);
        expect(
            () => library.translate(page, 'English', () => fail('No image'),
                (_) => fail('No script'),
                scriptDigest: 'invalid'),
            throwsA(isA<TranslationError>()));
      } finally {
        library.close();
      }
    } finally {
      db.dispose();
      await root.delete(recursive: true);
    }
  });
}

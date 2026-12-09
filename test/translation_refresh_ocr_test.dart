import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_backup.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';
import 'package:pica_comic/pages/reader/page_translation_text_dialog.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PageTranslation library;
  late Uint8List bytes;
  var reads = 0;
  var empty = false;
  const page = (source: 'fixture', book: 'book', chapter: '1', index: 0);
  TextBlock block(String text) => TextBlock(
      rect: const PixelRect(80, 60, 250, 140),
      lines: [TextLine(const PixelRect(80, 60, 250, 140), text, .9)],
      text: text,
      vertical: false,
      background: 0xffffff,
      foreground: 0,
      layoutRect: const PixelRect(70, 50, 260, 150));
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('refresh-ocr-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
    bytes = await File('test/fixtures/page_translation/sample_page.png')
        .readAsBytes();
  });
  setUp(() async {
    reads = 0;
    empty = false;
    final database = File('${root.path}/page.db');
    if (await database.exists()) await database.delete();
    library = PageTranslation('${root.path}/page.db', (_) async {
      reads++;
      return empty ? [] : [block('Original $reads')];
    });
  });
  tearDown(() => library.close());
  tearDownAll(() => root.delete(recursive: true));
  Future<List<String>> translate(List<String> text) async =>
      [for (final t in text) 'Translated $t'];

  test(
      'ordinary replacement reuses OCR; refresh changes only its selected page',
      () async {
    const other = (source: 'fixture', book: 'book', chapter: '1', index: 1);
    await library.translate(page, 'en', () async => bytes, translate);
    await library.translate(other, 'en', () async => bytes, translate);
    await library.translate(page, 'en', () async => bytes, translate,
        replace: true);
    expect(reads, 2);
    await library.translate(page, 'en', () async => bytes, translate,
        refreshOcr: true);
    expect(reads, 3);
    expect(library.entryFor(page, 'en')!.blocks.single.original, 'Original 3');
    expect(library.entryFor(other, 'en')!.blocks.single.original, 'Original 2');
    final b = library.entryFor(page, 'en')!.blocks.single;
    expect(b.confidences, [.9]);
    expect(b.layoutRect!.toList(), [70, 50, 260, 150]);
    validateTranslationBackup('${root.path}/page.db');
  });

  test('failed or empty refreshed recognition preserves corrected translations',
      () async {
    await library.translate(page, 'en', () async => bytes, translate);
    await library
        .editEntry(library.entryFor(page, 'en')!, ['Manually corrected']);
    await expectLater(
        library.translate(page, 'en', () async => bytes,
            (_) async => throw const TranslationError('offline'),
            refreshOcr: true),
        throwsA(isA<TranslationError>()));
    expect(library.entryFor(page, 'en')!.blocks.single.translation,
        'Manually corrected');
    empty = true;
    await expectLater(
        library.translate(page, 'en', () async => bytes, translate,
            refreshOcr: true),
        throwsA(isA<TranslationError>()));
    expect(library.entryFor(page, 'en')!.blocks.single.translation,
        'Manually corrected');
  });

  test(
      'a refresh waits for a normal in-flight request, never joins its old OCR',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    final normal =
        library.translate(page, 'en', () async => bytes, (text) async {
      started.complete();
      await release.future;
      return translate(text);
    });
    await started.future;
    final refreshed = library
        .translate(page, 'en', () async => bytes, translate, refreshOcr: true);
    release.complete();
    await normal;
    await refreshed;
    expect(reads, 2);
    expect(library.entryFor(page, 'en')!.blocks.single.original, 'Original 2');
  });

  test(
      'two refresh consumers share one refreshed request and obey cancellation',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    var requests = 0;
    final first =
        library.translate(page, 'en', () async => bytes, (text) async {
      requests++;
      started.complete();
      await release.future;
      return translate(text);
    }, refreshOcr: true);
    await started.future;
    final second = library.translate(page, 'en', () async => bytes, translate,
        refreshOcr: true);
    release.complete();
    await first;
    await second;
    expect((reads, requests), (1, 1));
    final scope = TranslationScope()..cancel();
    await expectLater(
        library.translate(page, 'en', () async => bytes, translate,
            refreshOcr: true, scope: scope),
        throwsA(isA<TranslationCancelledException>()));
    expect(reads, 1);
  });

  test('old OCR keys and changed model-algorithm identities cannot hit new OCR',
      () async {
    final db = sqlite3.open('${root.path}/page.db');
    db.execute('INSERT INTO results VALUES (?,?,?)', [
      jsonEncode([page.source, page.book, page.chapter, page.index, '@ocr:v1']),
      sha256.convert(bytes).toString(),
      '[]'
    ]);
    db.dispose();
    await library.translate(page, 'en', () async => bytes, translate);
    expect(reads, 1);
    expect(PageTranslation.ocrCacheIdentity, startsWith('@ocr:v2:'));
    library.close();
    library = PageTranslation('${root.path}/page.db', (_) async {
      reads++;
      return [block('New model')];
    }, ocrIdentity: '@ocr:test-other-model');
    await library.translate(page, 'fr', () async => bytes, translate);
    expect(reads, 2);
    expect(library.entryFor(page, 'en')!.blocks.single.original, 'Original 1');
  });

  test('backup rejects invalid confidence or out-of-bounds layout metadata',
      () async {
    await library.translate(page, 'en', () async => bytes, translate);
    final db = sqlite3.open('${root.path}/page.db');
    final entry = library.entryFor(page, 'en')!;
    final data = entry.blocks.single.toJson();
    for (final invalid in [
      {
        'confidence': [2.0]
      },
      {
        'layout': [-1, 0, 100, 30]
      },
      {
        'regions': [
          {
            'rect': [0, 0, 100, 30],
            'corners': [],
            'score': .9
          }
        ]
      }
    ]) {
      db.execute('UPDATE results SET blocks=? WHERE id=?', [
        jsonEncode([
          {...data, ...invalid}
        ]),
        entry.id
      ]);
      expect(() => validateTranslationBackup('${root.path}/page.db'),
          throwsFormatException);
    }
    db.dispose();
  });

  testWidgets(
      'current-page text shows complete source and translation on a narrow screen',
      (tester) async {
    const script =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await tester.runAsync(() async {
      await library.translate(page, 'en', () async => bytes,
          (_) async => ['Full translated text ' * 60],
          scriptDigest: script);
    });
    expect(library.entryFor(page, 'en'), isNull);
    final entry = library.entryFor(page, 'en', scriptDigest: script)!;
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: PageTranslationTextDialog(entry)));
    expect(find.text('Original 1'), findsOneWidget);
    expect(find.text('Full translated text ' * 60), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(reads, 1);
  });
}

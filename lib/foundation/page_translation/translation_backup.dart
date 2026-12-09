import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'page_translation.dart';
import 'page_renderer.dart';
import 'ocr_types.dart';
import 'translation_glossary.dart';

void validateTranslationBackup(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    if (db.select('PRAGMA quick_check').single.values.single != 'ok') {
      throw const FormatException('译文库已损坏');
    }
    final tables = db
        .select("SELECT name FROM sqlite_master WHERE type='table'")
        .map((row) => row['name'])
        .toSet();
    if (!tables.contains('results')) throw const FormatException('缺少译文数据表');
    for (final row in db.select('SELECT id, digest, blocks FROM results')) {
      final key = jsonDecode(row['id']);
      if (!isTranslationCacheKey(key) ||
          row['digest'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(row['digest'])) {
        throw const FormatException('译文页标识无效');
      }
      final blocks = jsonDecode(row['blocks']);
      if (blocks is! List || blocks.length > 1000)
        throw const FormatException('译文内容无效');
      for (final value in blocks) {
        final block = TranslatedBlock.fromJson(value);
        bool validRect(PixelRect rect) =>
            rect.left >= 0 &&
            rect.top >= 0 &&
            rect.right > rect.left &&
            rect.bottom > rect.top &&
            rect.right <= 6000 &&
            rect.bottom <= 6000;
        if (!validRect(block.rect) ||
            block.layoutRect != null && !validRect(block.layoutRect!) ||
            block.lineRects.length > 1000 ||
            block.lineRects.any((rect) => !validRect(rect)) ||
            block.original.length > 100000 ||
            block.translation.length > 100000 ||
            block.confidences.isNotEmpty &&
                block.confidences.length != block.lineRects.length ||
            block.confidences.any((v) => !v.isFinite || v < 0 || v > 1) ||
            block.regions.length > block.lineRects.length ||
            block.regions.any((r) =>
                !validRect(r.rect) ||
                r.corners.length != 4 ||
                !r.confidence.isFinite ||
                r.confidence < 0 ||
                r.confidence > 1 ||
                r.corners.any((p) =>
                    !p.x.isFinite ||
                    !p.y.isFinite ||
                    p.x.abs() > 12000 ||
                    p.y.abs() > 12000))) {
          throw const FormatException('译文文本或位置无效');
        }
      }
    }
    if (tables.contains('books')) {
      for (final row in db.select('SELECT source, book, title FROM books')) {
        if (row.values.any((v) => v is! String || v.length > 4096)) {
          throw const FormatException('译文作品信息无效');
        }
      }
    }
    if (tables.contains('glossaries')) {
      for (final row in db
          .select('SELECT source, book, language, terms FROM glossaries')) {
        if ([row['source'], row['book'], row['language']]
            .any((v) => v is! String || v.length > 4096)) {
          throw const FormatException('术语归属无效');
        }
        TranslationGlossary.fromJson(jsonDecode(row['terms']));
      }
    }
  } finally {
    db.dispose();
  }
}

/// Both databases stay separate from the live library until restore commits.
/// Existing local translations, including manual corrections, win conflicts.
void mergeTranslationBackup(String destination, String incoming) {
  validateTranslationBackup(incoming);
  final initializer = PageTranslation(
      destination, (_) => throw StateError('No OCR during restore'));
  initializer.close();
  final db = sqlite3.open(destination);
  try {
    db.execute('ATTACH DATABASE ? AS incoming', [incoming]);
    final tables = db
        .select("SELECT name FROM incoming.sqlite_master WHERE type='table'")
        .map((row) => row['name'])
        .toSet();
    db.execute('BEGIN');
    try {
      db.execute(
          'INSERT OR IGNORE INTO results SELECT id, digest, blocks FROM incoming.results');
      if (tables.contains('books')) {
        db.execute(
            'INSERT OR IGNORE INTO books SELECT source, book, title FROM incoming.books');
      }
      if (tables.contains('glossaries')) {
        db.execute(
            'INSERT OR IGNORE INTO glossaries SELECT source, book, language, terms FROM incoming.glossaries');
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.dispose();
  }
}

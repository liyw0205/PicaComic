part of 'page_translation.dart';

class TranslationEntry {
  TranslationEntry._(Row row)
      : id = row['id'],
        digest = row['digest'],
        rawBlocks = row['blocks'],
        title = row['title'] ?? '' {
    final key = jsonDecode(id) as List;
    page = (source: key[0], book: key[1], chapter: key[2], index: key[3]);
    language = key[4];
    scriptDigest = key.length == 6 ? key[5]['script'] as String : null;
    blocks = [
      for (final item in jsonDecode(rawBlocks) as List)
        TranslatedBlock.fromJson(item as Map)
    ];
  }

  final String id, digest, rawBlocks, title;
  late final PageIdentity page;
  late final String language;
  late final String? scriptDigest;
  late final List<TranslatedBlock> blocks;
}

extension TranslationLibrary on PageTranslation {
  TranslationEntry? entryFor(PageIdentity page, String language,
      {String? scriptDigest}) {
    if (_connection == null) return null;
    final row = _db.select(
        'SELECT r.*, b.title FROM results r LEFT JOIN books b '
        'ON b.source=? AND b.book=? WHERE r.id=?',
        [
          page.source,
          page.book,
          _id(page, language, scriptDigest)
        ]).firstOrNull;
    return row == null ? null : TranslationEntry._(row);
  }

  // OCR rows share the cache table but are not completed translations.
  static const _visible = """CASE WHEN json_valid(r.id) THEN
      (json_array_length(r.id)=5 OR (json_array_length(r.id)=6
        AND json_type(r.id, '\$[5]')='object'
        AND (SELECT count(*) FROM json_each(r.id, '\$[5]'))=1
        AND json_type(r.id, '\$[5].script')='text'
        AND length(json_extract(r.id, '\$[5].script'))=64
        AND json_extract(r.id, '\$[5].script') NOT GLOB '*[^0-9a-f]*'))
      AND json_extract(r.id, '\$[4]') NOT LIKE '@ocr:%'
      ELSE 0 END""";

  List<String> get librarySources => _connection == null
      ? []
      : _db
          .select(
              "SELECT DISTINCT json_extract(r.id, '\$[0]') AS value FROM results r "
              "WHERE $_visible ORDER BY value")
          .map((r) => r['value'] as String)
          .toList();

  List<String> get libraryLanguages => _connection == null
      ? []
      : _db
          .select(
              "SELECT DISTINCT json_extract(r.id, '\$[4]') AS value FROM results r "
              "WHERE $_visible ORDER BY value")
          .map((r) => r['value'] as String)
          .toList();

  List<TranslationEntry> libraryEntries(
      {String search = '',
      String? source,
      String? language,
      int limit = 40,
      int offset = 0}) {
    if (_connection == null) return [];
    return _db
        .select("""
      SELECT r.*, b.title FROM results r LEFT JOIN books b
      ON b.source=json_extract(r.id, '\$[0]') AND b.book=json_extract(r.id, '\$[1]')
      WHERE $_visible
      AND (? IS NULL OR json_extract(r.id, '\$[0]')=?)
      AND (? IS NULL OR json_extract(r.id, '\$[4]')=?)
      AND instr(lower(coalesce(b.title, '') || ' ' ||
          json_extract(r.id, '\$[1]') || ' ' || r.blocks), lower(?))>0
      ORDER BY r.rowid DESC LIMIT ? OFFSET ?
      """, [source, source, language, language, search.trim(), limit, offset])
        .map(TranslationEntry._)
        .toList();
  }

  Future<void> _waitFor(String id) async {
    final pending = _running[id];
    if (pending == null) return;
    try {
      await pending.settled.future;
    } catch (_) {
      // Failed requests leave any previous saved translation available.
    }
  }

  Future<void> editEntry(
      TranslationEntry entry, List<String> translations) async {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    if (translations.length != entry.blocks.length ||
        translations
            .any((text) => text.trim().isEmpty || text.length > 10000)) {
      throw const TranslationError('请为每段原文填写译文，每段不超过 10000 字');
    }
    await _waitFor(entry.id);
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    bool unchanged() {
      final current = _db.select(
          'SELECT digest, blocks FROM results WHERE id=?',
          [entry.id]).firstOrNull;
      return current != null &&
          current['digest'] == entry.digest &&
          current['blocks'] == entry.rawBlocks;
    }

    if (!unchanged()) throw const TranslationError('译文已经更新，请重新打开后编辑');
    await _deleteRenders(entry.id, entry.digest);
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    if (!unchanged()) throw const TranslationError('译文已经更新，请重新打开后编辑');
    final updated = [
      for (var i = 0; i < translations.length; i++)
        {...entry.blocks[i].toJson(), 'translation': translations[i].trim()}
    ];
    _db.execute('UPDATE results SET blocks=? WHERE id=?',
        [jsonEncode(updated), entry.id]);
    _changed();
  }

  Future<void> deleteEntries(Set<String> ids) async {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    final cached = <(String, String)>[];
    for (final id in ids) {
      final key = jsonDecode(id) as List;
      if (!isTranslationCacheKey(key) || key[4].toString().startsWith('@ocr:'))
        continue;
      await _waitFor(id);
      if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
      final row =
          _db.select('SELECT digest FROM results WHERE id=?', [id]).firstOrNull;
      if (row == null) continue;
      cached.add((id, row['digest'] as String));
      _db.execute('DELETE FROM results WHERE id=?', [id]);
    }
    for (final (id, digest) in cached) {
      await _deleteRenders(id, digest);
    }
    _changed();
  }
}

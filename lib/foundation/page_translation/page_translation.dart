import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../app.dart';
import '../cache_manager.dart';
import 'ocr_engine.dart';
import 'ocr_types.dart';
import 'page_renderer.dart';
import 'translation_models.dart';
import 'translation_provider.dart';
import 'translation_glossary.dart';

part 'translation_library.dart';

typedef PageIdentity = ({
  String source,
  String book,
  String chapter,
  int index
});
typedef ReadPageText = Future<List<TextBlock>> Function(RgbaImage image);
typedef TranslateLines = Future<List<String>> Function(List<String> lines);

class PageTranslation extends ChangeNotifier {
  PageTranslation(this._path, this.readText)
      : _connection = sqlite3.open(_path) {
    _db.execute('CREATE TABLE IF NOT EXISTS results (id TEXT PRIMARY KEY, '
        'digest TEXT NOT NULL, blocks TEXT NOT NULL)');
    _db.execute('CREATE TABLE IF NOT EXISTS books (source TEXT NOT NULL, '
        'book TEXT NOT NULL, title TEXT NOT NULL, PRIMARY KEY(source, book))');
    _db.execute('CREATE TABLE IF NOT EXISTS glossaries (source TEXT NOT NULL, '
        'book TEXT NOT NULL, language TEXT NOT NULL, terms TEXT NOT NULL, '
        'PRIMARY KEY(source, book, language))');
  }
  static final instance =
      PageTranslation('${App.dataPath}/page_translation.db', (image) async {
    final models = TranslationModels.instance;
    await models.ensureInstalled();
    return recognizePage(image, models.paths);
  });
  final String _path;
  Database? _connection;
  Database get _db => _connection ?? (throw const TranslationError('翻译库正在恢复'));
  bool _restoring = false;
  final ReadPageText readText;
  void _changed() => notifyListeners();
  TranslationGlossary glossary(String source, String book, String language) {
    if (_connection == null) return TranslationGlossary({});
    final row = _db.select(
        'SELECT terms FROM glossaries WHERE source=? AND book=? AND language=?',
        [source, book, language]).firstOrNull;
    return TranslationGlossary.fromJson(
        row == null ? null : jsonDecode(row['terms']));
  }

  void saveGlossary(
      String source, String book, String language, TranslationGlossary value) {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    if (value.terms.isEmpty) {
      _db.execute(
          'DELETE FROM glossaries WHERE source=? AND book=? AND language=?',
          [source, book, language]);
    } else {
      _db.execute('INSERT OR REPLACE INTO glossaries VALUES (?, ?, ?, ?)',
          [source, book, language, jsonEncode(value.terms)]);
    }
    notifyListeners();
  }

  final _running = <String, Future<Uint8List?>>{};
  final _cacheReads = <Future<Uint8List?>>{};
  String _id(PageIdentity p, String lang) =>
      jsonEncode([p.source, p.book, p.chapter, p.index, lang]);
  String _renderKey(String id, String digest) =>
      'translation-v1-${sha256.convert(utf8.encode(id))}-$digest';

  Future<Uint8List?> translate(PageIdentity page, String language,
      Future<Uint8List> Function() original, TranslateLines request,
      {bool replace = false, void Function()? onJoin, String? bookTitle}) {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    if (bookTitle != null) {
      _db.execute('INSERT OR REPLACE INTO books VALUES (?, ?, ?)',
          [page.source, page.book, bookTitle]);
    }
    final id = _id(page, language);
    if (_running.containsKey(id)) onJoin?.call();
    return _running[id] ??=
        _translate(id, page, original, request, replace).whenComplete(() {
      _running.remove(id);
    });
  }

  Future<Uint8List?> cachedImage(PageIdentity page, String language,
      Future<Uint8List> Function() original) {
    if (_restoring) return Future.value(null);
    final pending = _cachedImage(page, language, original);
    _cacheReads.add(pending);
    return pending.whenComplete(() => _cacheReads.remove(pending));
  }

  Future<Uint8List?> _cachedImage(PageIdentity page, String language,
      Future<Uint8List> Function() original) async {
    final id = _id(page, language);
    final row = _db.select(
        "SELECT digest, blocks FROM results WHERE id=? AND blocks!='[]'",
        [id]).firstOrNull;
    if (row == null) return null;
    final String digest = row['digest'];
    Uint8List bytes;
    try {
      bytes = await original();
    } catch (_) {
      return _rendered(id, digest);
    }
    if (await Isolate.run(() => sha256.convert(bytes).toString()) != digest)
      return null;
    final hit = await _rendered(id, digest);
    if (hit != null) return hit;
    final decoded = await decodePage(bytes);
    try {
      final image =
          await renderTranslatedPage(decoded.image, _unpack(row['blocks']));
      await CacheManager().writeCache(_renderKey(id, digest), image);
      return image;
    } finally {
      decoded.dispose();
    }
  }

  Future<Uint8List?> _rendered(String id, String digest) async {
    final path = await CacheManager().findCache(_renderKey(id, digest));
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  Future<Uint8List?> _translate(
      String id,
      PageIdentity page,
      Future<Uint8List> Function() original,
      TranslateLines request,
      bool replace) async {
    final row =
        _db.select('SELECT * FROM results WHERE id=?', [id]).firstOrNull;
    Uint8List bytes;
    try {
      bytes = await original();
    } catch (_) {
      if (!replace && row != null) {
        if (row['blocks'] == '[]') return null;
        final saved = await _rendered(id, row['digest'] as String);
        if (saved != null) return saved;
      }
      rethrow;
    }
    final digest = await Isolate.run(() => sha256.convert(bytes).toString());
    final hit = !replace && row != null && row['digest'] == digest;
    if (hit) {
      if (row['blocks'] == '[]') return null;
      final saved = await _rendered(id, digest);
      if (saved != null) return saved;
    }
    final decoded = await decodePage(bytes);
    try {
      final blocks = hit
          ? _unpack(row['blocks'] as String)
          : await _translateBlocks(page, digest, decoded.rgba, request);
      if (!hit) {
        _put(id, digest, blocks);
        // A manual retranslation can render differently for the same original.
        await CacheManager().delete(_renderKey(id, digest));
      }
      if (blocks.isEmpty) return null;
      final image = await renderTranslatedPage(decoded.image, blocks);
      await CacheManager().writeCache(_renderKey(id, digest), image);
      return image;
    } finally {
      decoded.dispose();
    }
  }

  Future<List<TranslatedBlock>> _translateBlocks(PageIdentity page,
      String digest, RgbaImage rgba, TranslateLines request) async {
    final key = _id(page, '@ocr:v1');
    final cached = _db.select(
        'SELECT blocks FROM results WHERE id=? AND digest=?',
        [key, digest]).firstOrNull;
    final List<TranslatedBlock> original;
    if (cached != null) {
      original = _unpack(cached['blocks'] as String);
    } else {
      original = [
        for (final b in await readText(rgba))
          TranslatedBlock(
              rect: b.rect,
              lineRects: b.lines.map((l) => l.rect).toList(),
              original: b.text,
              translation: '',
              vertical: b.vertical,
              background: b.background,
              foreground: b.foreground)
      ];
      _put(key, digest, original);
    }
    if (original.isEmpty) return [];
    final texts = await request(original.map((b) => b.original).toList());
    if (texts.length != original.length) {
      throw const TranslationError('译文条数不匹配');
    }
    return [
      for (var i = 0; i < texts.length; i++)
        if (texts[i] != original[i].original)
          TranslatedBlock.fromJson(
              {...original[i].toJson(), 'translation': texts[i]})
    ];
  }

  List<TranslatedBlock> _unpack(String json) => [
        for (final b in jsonDecode(json) as List)
          TranslatedBlock.fromJson(b as Map)
      ];
  void _put(String id, String digest, List<TranslatedBlock> blocks) {
    _db.execute('INSERT OR REPLACE INTO results VALUES (?, ?, ?)',
        [id, digest, jsonEncode(blocks.map((b) => b.toJson()).toList())]);
    notifyListeners();
  }

  void close() {
    _connection?.dispose();
    _connection = null;
    dispose();
  }

  Future<void> beginRestore() async {
    _restoring = true;
    // Drain reads too: they can rebuild a rendered cache after loading an image.
    for (final pending in [..._running.values, ..._cacheReads]) {
      try {
        await pending;
      } catch (_) {}
    }
  }

  void closeForRestore() {
    _connection?.dispose();
    _connection = null;
  }

  void finishRestore() {
    reopenForRestore();
    _restoring = false;
    notifyListeners();
  }

  void reopenForRestore() {
    _connection ??= sqlite3.open(_path);
  }

  void snapshotTo(String destination) =>
      _db.execute('VACUUM INTO ?', [destination]);

  Future<void> clearResults({bool clearGlossaries = false}) async {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    for (final pending in _running.values.toList()) {
      try {
        await pending;
      } catch (_) {
        // Failed translations have no result to preserve.
      }
    }
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    _db.execute('DELETE FROM results');
    _db.execute('DELETE FROM books');
    if (clearGlossaries) _db.execute('DELETE FROM glossaries');
    await CacheManager().deleteKeyword('translation-v1-');
    notifyListeners();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../app.dart';
import '../cache_manager.dart';
import 'ocr_worker.dart';
import 'ocr_model_catalog.dart';
import 'ocr_types.dart';
import 'page_renderer.dart';
import 'translation_models.dart';
import 'translation_provider.dart';
import 'translation_glossary.dart';
import 'translation_display_settings.dart';
import 'translation_style.dart';
import 'translation_preparation.dart';

part 'translation_library.dart';
part 'translation_page_run.dart';

typedef PageIdentity = ({
  String source,
  String book,
  String chapter,
  int index
});
typedef ReadPageText = Future<List<TextBlock>> Function(RgbaImage image);
typedef TranslateLines = Future<List<String>> Function(List<String> lines);

bool isTranslationCacheKey(Object? key) {
  if (key is! List ||
      (key.length != 5 && key.length != 6) ||
      [key[0], key[1], key[2], key[4]]
          .any((value) => value is! String || value.length > 4096) ||
      key[3] is! int ||
      key[3] < 0) {
    return false;
  }
  if (key.length == 5) return true;
  final variant = key[5];
  return !(key[4] as String).startsWith('@ocr:') &&
      variant is Map &&
      variant.length == 1 &&
      variant['script'] is String &&
      RegExp(r'^[a-f0-9]{64}$').hasMatch(variant['script']);
}

class PageTranslation extends ChangeNotifier {
  PageTranslation(this._path, this.readText,
      {this.renderStyle,
      String? ocrIdentity,
      TranslationPreparation? preparation})
      : ocrIdentity = ocrIdentity ?? ocrCacheIdentity,
        preparation = preparation ?? TranslationPreparation.instance,
        _connection = sqlite3.open(_path) {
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
    return OcrWorker.instance.recognize(image, models.paths);
  }, renderStyle: () => TranslationDisplaySettings.instance.style);
  final String _path;
  Database? _connection;
  Database get _db => _connection ?? (throw const TranslationError('翻译库正在恢复'));
  bool _restoring = false;
  final ReadPageText readText;
  static final ocrCacheIdentity =
      '@ocr:v2:${sha256.convert(utf8.encode('rotated-tiles-bubbles-v2:${ocrModelFiles.map((m) => m.$3).join(':')}'))}';
  final String ocrIdentity;
  final TranslationPreparation preparation;
  final TranslationStyle Function()? renderStyle;
  TranslationStyle get _style =>
      renderStyle?.call() ?? const TranslationStyle();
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

  final _running = <String, _TranslationPageRun>{};
  final _cacheReads = <String, _TranslationPageRun>{};
  static final _sendZoneKey = Object();

  /// Deferred callers invoke this only after validating the provider snapshot.
  static void markSending() {
    TranslationScope.current?.check();
    final void Function()? send = Zone.current[_sendZoneKey];
    send?.call();
  }

  String _id(PageIdentity p, String lang, [String? scriptDigest]) {
    if (scriptDigest != null &&
        (lang.startsWith('@ocr:') ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(scriptDigest))) {
      throw const TranslationError('翻译脚本摘要无效');
    }
    return jsonEncode([
      p.source,
      p.book,
      p.chapter,
      p.index,
      lang,
      if (scriptDigest != null) {'script': scriptDigest}
    ]);
  }

  String _renderPrefix(String id, String digest) =>
      'translation-v1-${sha256.convert(utf8.encode(id))}-$digest';
  String _renderKey(
          String id, String digest, String raw, TranslationStyle style) =>
      '${_renderPrefix(id, digest)}-render3-'
      '${sha256.convert(utf8.encode(raw))}-'
      '${sha256.convert(utf8.encode(style.encode()))}';

  Future<void> _deleteRenders(String id, String digest) =>
      CacheManager().deleteKeyword(_renderPrefix(id, digest));

  Future<Uint8List?> translate(PageIdentity page, String language,
      Future<Uint8List> Function() original, TranslateLines request,
      {bool replace = false,
      bool refreshOcr = false,
      void Function()? onJoin,
      void Function()? beforeSend,
      bool manualSendBoundary = false,
      TranslationScope? scope,
      String? scriptDigest,
      String? bookTitle}) {
    if (_restoring) throw const TranslationError('翻译库正在恢复，请稍后重试');
    scope ??= TranslationScope.current;
    if (scope?.isCancelled == true) {
      return Future.error(const TranslationCancelledException());
    }
    final id = _id(page, language, scriptDigest);
    if (bookTitle != null) {
      _db.execute('INSERT OR REPLACE INTO books VALUES (?, ?, ?)',
          [page.source, page.book, bookTitle]);
    }
    final existing = _running[id];
    if (existing != null) {
      if (existing.scope.isCancelled || refreshOcr && !existing.refreshOcr) {
        return existing.settled.future.then((_) => translate(
            page, language, original, request,
            replace: replace,
            refreshOcr: refreshOcr,
            onJoin: onJoin,
            beforeSend: beforeSend,
            manualSendBoundary: manualSendBoundary,
            scope: scope,
            scriptDigest: scriptDigest,
            bookTitle: bookTitle));
      }
      onJoin?.call();
      return existing.join(scope, beforeSend);
    }
    return _start(
        _running,
        id,
        page,
        scope,
        beforeSend,
        (run) => _translate(id, page, original, (lines) async {
              if (!manualSendBoundary) run.markSending();
              return runZoned(() => request(lines),
                  zoneValues: {_sendZoneKey: run.markSending});
            }, replace || refreshOcr, refreshOcr),
        refreshOcr: refreshOcr);
  }

  Future<Uint8List?> cachedImage(
      PageIdentity page, String language, Future<Uint8List> Function() original,
      {TranslationScope? scope, String? scriptDigest}) {
    if (_restoring) return Future.value(null);
    scope ??= TranslationScope.current;
    final id = _id(page, language, scriptDigest);
    final existing = _cacheReads[id];
    if (existing != null) {
      if (existing.scope.isCancelled) {
        return existing.settled.future.then((_) => cachedImage(
            page, language, original,
            scope: scope, scriptDigest: scriptDigest));
      }
      return existing.join(scope, null);
    }
    if (_db.select(
        "SELECT 1 FROM results WHERE id=? AND blocks!='[]'", [id]).isEmpty)
      return Future.value(null);
    return _start(
        _cacheReads, id, page, scope, null, (_) => _cachedImage(id, original));
  }

  Future<Uint8List?> _start(
      Map<String, _TranslationPageRun> map,
      String id,
      PageIdentity page,
      TranslationScope? scope,
      void Function()? beforeSend,
      Future<Uint8List?> Function(_TranslationPageRun run) body,
      {bool refreshOcr = false}) {
    if (scope?.isCancelled == true) {
      return Future.error(const TranslationCancelledException());
    }
    final run = _TranslationPageRun(refreshOcr: refreshOcr);
    map[id] = run;
    final result = run.join(scope, beforeSend);
    unawaited(() async {
      try {
        run.finish(await preparation.run(page, run.scope, () => body(run)));
      } catch (error, stack) {
        run.fail(
            error is OcrWorkerBusyException
                ? TranslationBusyError(error.message)
                : error is OcrWorkerException
                    ? TranslationError(error.message)
                    : error,
            stack);
      } finally {
        if (identical(map[id], run)) map.remove(id);
        run.settled.complete();
      }
    }());
    return result;
  }

  Future<Uint8List?> _cachedImage(
      String id, Future<Uint8List> Function() original) async {
    final row = _db.select(
        "SELECT digest, blocks FROM results WHERE id=? AND blocks!='[]'",
        [id]).firstOrNull;
    if (row == null) return null;
    final String digest = row['digest'];
    Uint8List bytes;
    try {
      bytes = await original();
    } catch (_) {
      TranslationScope.current?.check();
      return _imageFor(id, digest, null);
    }
    TranslationScope.current?.check();
    if (await Isolate.run(() => sha256.convert(bytes).toString()) != digest)
      return null;
    return _imageFor(id, digest, bytes);
  }

  Future<Uint8List?> _rendered(String key) async {
    final path = await CacheManager().findCache(key);
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  Future<Uint8List?> _imageFor(String id, String digest, Uint8List? bytes,
      {DecodedPage? decoded}) async {
    final ownsDecoded = decoded == null;
    try {
      while (true) {
        TranslationScope.current?.check();
        final row = _db.select(
            'SELECT digest, blocks FROM results WHERE id=?', [id]).firstOrNull;
        if (row == null || row['digest'] != digest || row['blocks'] == '[]')
          return null;
        final raw = row['blocks'] as String;
        final style = _style;
        bool current() {
          final latest = _db.select(
              'SELECT digest, blocks FROM results WHERE id=?',
              [id]).firstOrNull;
          return latest != null &&
              latest['digest'] == digest &&
              latest['blocks'] == raw &&
              _style == style;
        }

        final key = _renderKey(id, digest, raw, style);
        var image = await _rendered(key);
        // Legacy plates are opt-in; protected mode must not reuse an unsafe PNG.
        if (image == null &&
            style ==
                const TranslationStyle(removal: TranslationRemoval.plate)) {
          image = await _rendered(_renderPrefix(id, digest));
        }
        if (!current()) continue;
        if (image != null) return image;
        if (bytes == null) return null;
        decoded ??= await decodePage(bytes);
        TranslationScope.current?.check();
        image = await renderTranslatedPage(decoded.image, _unpack(raw),
            style: style, pixels: decoded.rgba);
        if (!current()) continue;
        await CacheManager().writeCache(key, image);
        if (current()) return image;
      }
    } finally {
      if (ownsDecoded) decoded?.dispose();
    }
  }

  Future<Uint8List?> _translate(
      String id,
      PageIdentity page,
      Future<Uint8List> Function() original,
      TranslateLines request,
      bool replace,
      bool refreshOcr) async {
    final row =
        _db.select('SELECT * FROM results WHERE id=?', [id]).firstOrNull;
    Uint8List bytes;
    try {
      bytes = await original();
    } catch (_) {
      TranslationScope.current?.check();
      if (!replace && row != null) {
        if (row['blocks'] == '[]') return null;
        final saved = await _imageFor(id, row['digest'] as String, null);
        if (saved != null) return saved;
      }
      rethrow;
    }
    TranslationScope.current?.check();
    final digest = await Isolate.run(() => sha256.convert(bytes).toString());
    TranslationScope.current?.check();
    final hit = !replace && row != null && row['digest'] == digest;
    if (hit) {
      if (row['blocks'] == '[]') return null;
      return _imageFor(id, digest, bytes);
    }
    final decoded = await decodePage(bytes);
    try {
      TranslationScope.current?.check();
      final blocks = await _translateBlocks(page, digest, decoded.rgba, request,
          refreshOcr: refreshOcr, preserveExisting: row != null);
      // A manual retranslation can render differently for the same original.
      await _deleteRenders(id, digest);
      _put(id, digest, blocks);
      if (blocks.isEmpty) return null;
      return await _imageFor(id, digest, bytes, decoded: decoded);
    } finally {
      decoded.dispose();
    }
  }

  Future<List<TranslatedBlock>> _translateBlocks(
      PageIdentity page, String digest, RgbaImage rgba, TranslateLines request,
      {bool refreshOcr = false, bool preserveExisting = false}) async {
    final key = _id(page, ocrIdentity);
    final cached = _db.select(
        'SELECT blocks FROM results WHERE id=? AND digest=?',
        [key, digest]).firstOrNull;
    final List<TranslatedBlock> original;
    if (cached != null && !refreshOcr) {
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
              foreground: b.foreground,
              layoutRect: b.layoutRect,
              confidences: [
                for (final l in b.lines) l.confidence
              ],
              regions: [
                for (final l in b.lines)
                  if (l.region != null) l.region!
              ])
      ];
      if (refreshOcr && preserveExisting && original.isEmpty) {
        throw const TranslationError('未重新识别到文字，已保留原译文');
      }
      // Completed local OCR survives pause; the check below still gates sending.
      _put(key, digest, original);
    }
    TranslationScope.current?.check();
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
    for (final pending in [..._running.values, ..._cacheReads.values]) {
      try {
        await pending.settled.future;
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
        await pending.settled.future;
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

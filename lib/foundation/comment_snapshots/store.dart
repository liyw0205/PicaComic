import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../app.dart';
import '../data_maintenance.dart';
import 'database.dart';
import 'models.dart';

export 'models.dart';
export 'database.dart' show commentSnapshotDatabaseName;

enum CommentSnapshotSaveResult {
  saved,
  stale,
  locked,
  missingFirstPage,
  afterTerminalPage,
}

class CommentSnapshotWriter {
  CommentSnapshotWriter._(this._owner, this.scope, this.title, this.sourceName,
      this.chapterTitle, this.isCurrent);
  final Object _owner;
  final CommentSnapshotScope scope;
  final String title, sourceName;
  final String? chapterTitle;
  final bool Function()? isCurrent;
  String? _version;
}

class CommentSnapshotStore extends ChangeNotifier {
  CommentSnapshotStore(this.path) {
    _open();
  }

  static final instance =
      CommentSnapshotStore('${App.dataPath}/$commentSnapshotDatabaseName');

  final String path;
  Database? _connection;
  Object _owner = Object();
  final _writers = <String, CommentSnapshotWriter>{};
  bool _disposed = false;
  int _deferred = 0;
  bool _changed = false;
  bool get isOpen => _connection != null && !_disposed;
  Database get _db =>
      _connection ??
      (throw StateError('Comment snapshots are closed or restoring'));

  void _open() {
    final db = sqlite3.open(path);
    try {
      createCommentSnapshotSchema(db);
      _connection = db;
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  CommentSnapshotWriter begin(CommentSnapshotScope scope,
      {String title = '',
      String sourceName = '',
      String? chapterTitle,
      bool Function()? isCurrent}) {
    _db;
    if ([title, sourceName, chapterTitle ?? ''].any((s) => s.length > 4096)) {
      throw const FormatException('Comment snapshot title exceeds size limit');
    }
    final writer = CommentSnapshotWriter._(
        _owner, scope, title, sourceName, chapterTitle, isCurrent);
    _writers[scope.key] = writer;
    return writer;
  }

  void cancel(CommentSnapshotWriter writer) {
    if (identical(_writers[writer.scope.key], writer)) {
      _writers.remove(writer.scope.key);
    }
  }

  bool _accepts(CommentSnapshotWriter writer) =>
      !_disposed &&
      _connection != null &&
      identical(writer._owner, _owner) &&
      identical(_writers[writer.scope.key], writer) &&
      (writer.isCurrent?.call() ?? true);

  Future<CommentSnapshotSaveResult> savePage(
          CommentSnapshotWriter writer, CommentSnapshotPage page,
          {DateTime? savedAt}) =>
      DataMaintenance.run(() {
        if (!_accepts(writer)) return CommentSnapshotSaveResult.stale;
        final key = writer.scope.key;
        final row = _db
            .select('SELECT * FROM snapshots WHERE scope=?', [key]).firstOrNull;
        if (row?['locked'] == 1) return CommentSnapshotSaveResult.locked;
        final starting = writer._version == null;
        if (starting && page.page != 1) {
          return CommentSnapshotSaveResult.missingFirstPage;
        }
        if (!starting && row?['version'] != writer._version) {
          return CommentSnapshotSaveResult.stale;
        }
        if (!starting &&
            row?['terminal_page'] != null &&
            page.page > row!['terminal_page']) {
          return CommentSnapshotSaveResult.afterTerminalPage;
        }
        final payload = page.encode();
        final at = (savedAt ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
        if (at < 0) throw const FormatException('Invalid snapshot save time');
        final version = writer._version ?? const Uuid().v4();
        // The version becomes usable only after the first page commits atomically.
        _transaction(() {
          if (starting) {
            _db.execute('''INSERT INTO snapshots VALUES(?,?,?,?,?,?,?,?,0,?,?,?)
          ON CONFLICT(scope) DO UPDATE SET version=excluded.version,
          title=excluded.title,source_name=excluded.source_name,
          chapter_title=excluded.chapter_title,saved_at=excluded.saved_at,
          max_page=excluded.max_page,terminal_page=excluded.terminal_page,
          metadata_page=excluded.metadata_page''', [
              key,
              writer.scope.source,
              writer.scope.comicId,
              version,
              writer.title,
              writer.sourceName,
              writer.chapterTitle,
              at,
              page.maxPage,
              page.isTerminal ? page.page : null,
              page.page
            ]);
            _db.execute('DELETE FROM pages WHERE scope=?', [key]);
          } else {
            final updatesMetadata = page.page >= row!['metadata_page'];
            _db.execute('''UPDATE snapshots SET saved_at=?,max_page=?,
          terminal_page=?,metadata_page=? WHERE scope=?''', [
              at,
              updatesMetadata
                  ? page.maxPage ?? row['max_page']
                  : row['max_page'],
              updatesMetadata
                  ? (page.isTerminal ? page.page : null)
                  : row['terminal_page'],
              updatesMetadata ? page.page : row['metadata_page'],
              key
            ]);
          }
          _db.execute('''INSERT INTO pages VALUES(?,?,?,?)
        ON CONFLICT(scope,page) DO UPDATE SET version=excluded.version,
        payload=excluded.payload''', [key, version, page.page, payload]);
        });
        writer._version = version;
        notifyListeners();
        return CommentSnapshotSaveResult.saved;
      }, operationName: 'comment-snapshot-save');

  static const _headers = '''SELECT s.*,
    (SELECT count(*) FROM pages p WHERE p.scope=s.scope AND p.version=s.version) AS saved_pages,
    (SELECT min(page) FROM pages p WHERE p.scope=s.scope AND p.version=s.version) AS first_page,
    (SELECT max(page) FROM pages p WHERE p.scope=s.scope AND p.version=s.version) AS last_page
    FROM snapshots s''';

  CommentSnapshot _header(Row row) => CommentSnapshot(
        scope: CommentSnapshotScope.fromKey(row['scope']),
        version: row['version'],
        title: row['title'],
        sourceName: row['source_name'],
        chapterTitle: row['chapter_title'],
        savedAt:
            DateTime.fromMillisecondsSinceEpoch(row['saved_at'], isUtc: true),
        locked: row['locked'] == 1,
        savedPageCount: row['saved_pages'],
        firstSavedPage: row['first_page'],
        lastSavedPage: row['last_page'],
        maxPage: row['max_page'],
        terminalPage: row['terminal_page'],
      );

  CommentSnapshot? snapshot(CommentSnapshotScope scope) {
    final row =
        _db.select('$_headers WHERE s.scope=?', [scope.key]).firstOrNull;
    return row == null ? null : _header(row);
  }

  List<CommentSnapshot> forBook(String source, String comicId,
      {int limit = 60, String? afterKey}) {
    RangeError.checkValueInInterval(limit, 1, 200, 'limit');
    return List.unmodifiable(_db.select('''$_headers
      WHERE s.source=? AND s.comic_id=? AND s.scope>?
      ORDER BY s.scope LIMIT ?''',
        [source, comicId, afterKey ?? '', limit]).map(_header));
  }

  CommentSnapshotPage? readPage(CommentSnapshotScope scope, int page) {
    if (page < 1) throw RangeError.value(page, 'page');
    final row = _db.select('''SELECT p.payload FROM pages p
      JOIN snapshots s ON s.scope=p.scope AND s.version=p.version
      WHERE p.scope=? AND p.page=?''', [scope.key, page]).firstOrNull;
    if (row == null) return null;
    final result = CommentSnapshotPage.decode(row['payload']);
    if (result.page != page) {
      throw const FormatException('Comment snapshot page identity mismatch');
    }
    return result;
  }

  int? adjacentPage(CommentSnapshotScope scope, int page,
      {bool previous = false}) {
    final comparison = previous ? '<' : '>';
    final order = previous ? 'DESC' : 'ASC';
    return _db.select('''SELECT p.page FROM pages p
      JOIN snapshots s ON s.scope=p.scope AND s.version=p.version
      WHERE p.scope=? AND p.page $comparison ? ORDER BY p.page $order LIMIT 1''',
        [scope.key, page]).firstOrNull?['page'];
  }

  Future<bool> setLocked(CommentSnapshotScope scope, bool value,
      {String? expectedVersion}) {
    if (expectedVersion == null) _writers.remove(scope.key);
    return DataMaintenance.run(() {
      final row = _db.select(
          'SELECT locked,version FROM snapshots WHERE scope=?',
          [scope.key]).firstOrNull;
      if (row == null ||
          (row['locked'] == 1) == value ||
          expectedVersion != null && row['version'] != expectedVersion)
        return false;
      _writers.remove(scope.key);
      _transaction(() => _db.execute(
          'UPDATE snapshots SET locked=? WHERE scope=?',
          [value ? 1 : 0, scope.key]));
      notifyListeners();
      return true;
    }, operationName: 'comment-snapshot-lock');
  }

  Future<bool> delete(CommentSnapshotScope scope, {String? expectedVersion}) {
    if (expectedVersion == null) _writers.remove(scope.key);
    return DataMaintenance.run(() {
      final saved = snapshot(scope);
      if (saved == null ||
          expectedVersion != null && saved.version != expectedVersion)
        return false;
      _writers.remove(scope.key);
      _transaction(() =>
          _db.execute('DELETE FROM snapshots WHERE scope=?', [scope.key]));
      notifyListeners();
      return true;
    }, operationName: 'comment-snapshot-delete');
  }

  Future<void> clearAll() {
    _invalidate();
    return DataMaintenance.run(() {
      _transaction(() => _db.execute('DELETE FROM snapshots'));
      notifyListeners();
    }, operationName: 'comment-snapshot-clear');
  }

  Future<void> snapshotTo(String destination) =>
      DataMaintenance.run(() => _db.execute('VACUUM INTO ?', [destination]),
          operationName: 'comment-snapshot-export');

  Future<int> mergeFrom(String sourcePath) => DataMaintenance.run(() {
        final source = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
        try {
          validateCommentSnapshotDatabase(source);
          var merged = 0;
          _transaction(() {
            for (final incoming in source.select('SELECT * FROM snapshots')) {
              final scope = incoming['scope'] as String;
              final existing = _db.select(
                  'SELECT locked,saved_at FROM snapshots WHERE scope=?',
                  [scope]).firstOrNull;
              if (existing != null &&
                  (existing['locked'] == 1 ||
                      existing['saved_at'] >= incoming['saved_at'])) {
                continue;
              }
              _db.execute('DELETE FROM snapshots WHERE scope=?', [scope]);
              _db.execute('''INSERT INTO snapshots (
                scope,source,comic_id,version,title,source_name,chapter_title,
                saved_at,locked,max_page,terminal_page,metadata_page
              ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)''', [
                incoming['scope'],
                incoming['source'],
                incoming['comic_id'],
                incoming['version'],
                incoming['title'],
                incoming['source_name'],
                incoming['chapter_title'],
                incoming['saved_at'],
                incoming['locked'],
                incoming['max_page'],
                incoming['terminal_page'],
                incoming['metadata_page'],
              ]);
              for (final page in source.select(
                  'SELECT scope,version,page,payload FROM pages '
                  'WHERE scope=? AND version=? ORDER BY page',
                  [scope, incoming['version']])) {
                _db.execute('INSERT INTO pages VALUES(?,?,?,?)', [
                  page['scope'],
                  page['version'],
                  page['page'],
                  page['payload'],
                ]);
              }
              _writers.remove(scope);
              merged++;
            }
          });
          if (merged > 0) notifyListeners();
          return merged;
        } finally {
          source.dispose();
        }
      }, operationName: 'comment-snapshot-merge');

  void _transaction(void Function() action) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      action();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  VoidCallback deferNotifications() {
    _deferred++;
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      if (--_deferred == 0 && _changed && !_disposed) {
        _changed = false;
        notifyListeners();
      }
    };
  }

  @override
  void notifyListeners() {
    if (_deferred > 0) {
      _changed = true;
    } else {
      super.notifyListeners();
    }
  }

  void _invalidate() {
    _owner = Object();
    _writers.clear();
  }

  void closeForRestore() {
    _invalidate();
    _connection?.dispose();
    _connection = null;
  }

  void reopenForRestore() {
    if (_disposed) throw StateError('Comment snapshots are disposed');
    if (_connection != null) return;
    _open();
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    closeForRestore();
    super.dispose();
  }
}

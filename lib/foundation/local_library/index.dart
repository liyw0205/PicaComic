import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../data_maintenance.dart';
import 'location.dart';
import 'scan.dart';

part 'backup.dart';

class LocalLibraryRoot {
  const LocalLibraryRoot(this.id, this.location, this.mode, this.scannedAt,
      [this.needsReattach = false]);
  final String id;
  final LocalLibraryLocation location;
  final LocalScanMode mode;
  final DateTime scannedAt;
  final bool needsReattach;
}

class LocalLibraryPage {
  const LocalLibraryPage(this.id, this.reference, this.name);
  final String id, reference, name;
  Map<String, String> toJson() =>
      {'id': id, 'reference': reference, 'name': name};
}

class LocalLibraryChapter {
  LocalLibraryChapter(
      this.id, this.reference, this.title, Iterable<LocalLibraryPage> pages)
      : pages = List.unmodifiable(pages);
  final String id, reference, title;
  final List<LocalLibraryPage> pages;
  Map<String, Object> toJson() => {
        'id': id,
        'reference': reference,
        'title': title,
        'pages': pages.map((page) => page.toJson()).toList()
      };
}

class LocalLibraryBook {
  LocalLibraryBook(this.id, this.rootId, this.reference, this.title,
      this.coverPageId, Iterable<LocalLibraryChapter> chapters)
      : chapters = List.unmodifiable(chapters);
  final String id, rootId, reference, title, coverPageId;
  final List<LocalLibraryChapter> chapters;
  int get pageCount =>
      chapters.fold(0, (count, chapter) => count + chapter.pages.length);

  Map<String, Object> toJson() => {
        'id': id,
        'rootId': rootId,
        'reference': reference,
        'title': title,
        'coverPageId': coverPageId,
        'chapters': chapters.map((chapter) => chapter.toJson()).toList()
      };

  factory LocalLibraryBook.fromJson(Map<String, dynamic> data) =>
      LocalLibraryBook(data['id'], data['rootId'], data['reference'],
          data['title'], data['coverPageId'], [
        for (final chapter in data['chapters'])
          LocalLibraryChapter(
              chapter['id'], chapter['reference'], chapter['title'], [
            for (final page in chapter['pages'])
              LocalLibraryPage(page['id'], page['reference'], page['name'])
          ])
      ]);
}

class LocalLibraryScanScope {
  const LocalLibraryScanScope._(
      this._owner, this._generation, this.location, this.mode,
      [this.reattachRootId, this._previousKey, this._previousGeneration]);
  final Object _owner;
  final int _generation;
  final LocalLibraryLocation location;
  final LocalScanMode mode;
  final String? reattachRootId, _previousKey;
  final int? _previousGeneration;
}

typedef LocalLibraryPosition = ({String chapter, String page});

/// Keeps stable identities even when a scan temporarily removes their entries.
class LocalLibraryIndex extends ChangeNotifier {
  LocalLibraryIndex(this.path) : _db = sqlite3.open(path) {
    _initialize();
  }

  void _initialize() {
    _db.execute('''CREATE TABLE IF NOT EXISTS roots (
      id TEXT PRIMARY KEY, location_key TEXT NOT NULL UNIQUE, location TEXT NOT NULL,
      mode TEXT NOT NULL, scanned_at INTEGER NOT NULL, active INTEGER NOT NULL)''');
    if (!_db
        .select('PRAGMA table_info(roots)')
        .any((row) => row['name'] == 'needs_reattach')) {
      _db.execute(
          'ALTER TABLE roots ADD COLUMN needs_reattach INTEGER NOT NULL DEFAULT 0');
    }
    _db.execute('''CREATE TABLE IF NOT EXISTS identities (
      root TEXT NOT NULL, kind TEXT NOT NULL, reference TEXT NOT NULL, id TEXT NOT NULL UNIQUE,
      PRIMARY KEY(root, kind, reference))''');
    _db.execute('''CREATE TABLE IF NOT EXISTS books (
      id TEXT PRIMARY KEY, root TEXT NOT NULL, snapshot TEXT NOT NULL, active INTEGER NOT NULL,
      position INTEGER NOT NULL)''');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS books_by_root ON books(root, active)');
    _db.execute('''CREATE TABLE IF NOT EXISTS reading_positions (
      book TEXT PRIMARY KEY, chapter TEXT NOT NULL, page TEXT NOT NULL)''');
    _db.execute('''CREATE TABLE IF NOT EXISTS identity_paths (
      root TEXT NOT NULL, kind TEXT NOT NULL, path TEXT NOT NULL, id TEXT NOT NULL UNIQUE,
      PRIMARY KEY(root, kind, path))''');
  }

  final String path;
  Database _db;
  Object _owner = Object();
  final _generations = <String, int>{};
  bool _open = true;
  int _deferred = 0;
  bool _changed = false;

  VoidCallback deferNotifications() {
    _deferred++;
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      if (--_deferred == 0 && _changed) {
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

  void invalidateScans() {
    _owner = Object();
    _generations.clear();
  }

  void closeForRestore() {
    if (!_open) return;
    invalidateScans();
    _open = false;
    _db.dispose();
  }

  void reopenForRestore() {
    if (_open) return;
    _db = sqlite3.open(path);
    _initialize();
    _open = true;
    notifyListeners();
  }

  void _checkOpen() {
    if (!_open) throw StateError('Local library is closed');
  }

  List<LocalLibraryRoot> get roots {
    _checkOpen();
    return List.unmodifiable(_db
        .select('SELECT * FROM roots WHERE active=1 ORDER BY rowid')
        .map(_root));
  }

  LocalLibraryRoot _root(Row row) => LocalLibraryRoot(
      row['id'],
      LocalLibraryLocation.fromJson(jsonDecode(row['location'])),
      LocalScanMode.values.byName(row['mode']),
      DateTime.fromMillisecondsSinceEpoch(row['scanned_at'], isUtc: true),
      row['needs_reattach'] == 1);

  LocalLibraryRoot? root(String id) {
    _checkOpen();
    final rows =
        _db.select('SELECT * FROM roots WHERE id=? AND active=1', [id]);
    return rows.isEmpty ? null : _root(rows.single);
  }

  LocalLibraryPosition? position(String bookId) {
    _checkOpen();
    final rows = _db.select(
        'SELECT chapter, page FROM reading_positions WHERE book=?', [bookId]);
    return rows.isEmpty
        ? null
        : (chapter: rows.single['chapter'], page: rows.single['page']);
  }

  Future<void> savePosition(LocalLibraryBook snapshot, int chapter, int page) =>
      DataMaintenance.run(() {
        _checkOpen();
        if (chapter < 1 || chapter > snapshot.chapters.length) return;
        final selected = snapshot.chapters[chapter - 1];
        if (page < 1 || page > selected.pages.length) return;
        if (_db.select('SELECT 1 FROM books WHERE id=? AND root=?',
            [snapshot.id, snapshot.rootId]).isEmpty) {
          return;
        }
        _db.execute('''INSERT INTO reading_positions VALUES(?,?,?)
          ON CONFLICT(book) DO UPDATE SET chapter=excluded.chapter,
          page=excluded.page''',
            [snapshot.id, selected.id, selected.pages[page - 1].id]);
      }, operationName: 'local-library-reading-position');

  Future<void> clearPositions({String? bookId}) => DataMaintenance.run(() {
        _checkOpen();
        if (bookId == null) {
          _db.execute('DELETE FROM reading_positions');
        } else {
          _db.execute('DELETE FROM reading_positions WHERE book=?', [bookId]);
        }
      }, operationName: 'local-library-clear-reading');

  Future<void> clearAll() => DataMaintenance.run(() {
        _checkOpen();
        _transaction(() {
          for (final table in [
            'reading_positions',
            'identity_paths',
            'books',
            'identities',
            'roots'
          ]) {
            _db.execute('DELETE FROM $table');
          }
        });
        invalidateScans();
        notifyListeners();
      }, operationName: 'local-library-clear-all');

  List<LocalLibraryBook> books(String rootId) {
    _checkOpen();
    return List.unmodifiable(_db.select('''SELECT books.snapshot FROM books
      JOIN roots ON roots.id=books.root WHERE roots.id=? AND roots.active=1
      AND books.active=1 ORDER BY books.position''', [
      rootId
    ]).map((row) => LocalLibraryBook.fromJson(jsonDecode(row['snapshot']))));
  }

  LocalLibraryBook? book(String id) {
    _checkOpen();
    final rows = _db.select(
        '''SELECT books.snapshot FROM books JOIN roots ON roots.id=books.root
      WHERE books.id=? AND books.active=1 AND roots.active=1''', [id]);
    return rows.isEmpty
        ? null
        : LocalLibraryBook.fromJson(jsonDecode(rows.single['snapshot']));
  }

  Future<LocalLibraryScanScope> beginScan(
          LocalLibraryLocation location, LocalScanMode mode,
          {String? reattachRootId}) =>
      DataMaintenance.run(() {
        _checkOpen();
        String? previousKey;
        int? previousGeneration;
        if (reattachRootId == null &&
            _db.select(
                'SELECT 1 FROM roots WHERE location_key=? AND needs_reattach=1',
                [location.key]).isNotEmpty) {
          throw StateError('Restored directory requires explicit reattachment');
        }
        if (reattachRootId != null) {
          final original = root(reattachRootId);
          if (original == null || original.mode != mode) {
            throw StateError('Local directory registration changed');
          }
          final occupied = _db.select(
              'SELECT id FROM roots WHERE location_key=?', [location.key]);
          if (occupied.isNotEmpty && occupied.single['id'] != reattachRootId) {
            throw StateError(
                'Directory already belongs to another registration');
          }
          if (original.location.key != location.key) {
            previousKey = original.location.key;
            previousGeneration = _invalidate(previousKey);
          }
        }
        return LocalLibraryScanScope._(_owner, _invalidate(location.key),
            location, mode, reattachRootId, previousKey, previousGeneration);
      }, operationName: 'local-library-scan-start');

  bool isCurrent(LocalLibraryScanScope scope) =>
      _open &&
      identical(scope._owner, _owner) &&
      _generations[scope.location.key] == scope._generation &&
      (scope._previousKey == null ||
          _generations[scope._previousKey] == scope._previousGeneration);

  int _invalidate(String key) =>
      _generations[key] = (_generations[key] ?? 0) + 1;

  Future<bool> applyScan(
          LocalLibraryScanScope scope, List<LocalScanBook> scanned,
          {bool Function()? isCurrent}) =>
      DataMaintenance.run(() {
        if (!this.isCurrent(scope) || isCurrent?.call() == false) return false;
        final location = scope.location;
        final existing = scope.reattachRootId == null
            ? _db.select(
                'SELECT * FROM roots WHERE location_key=?', [location.key])
            : _db.select('SELECT * FROM roots WHERE id=? AND active=1',
                [scope.reattachRootId]);
        if (scope.reattachRootId != null && existing.isEmpty) return false;
        final relocating = scope.reattachRootId != null &&
            existing.single['location_key'] != location.key;
        final occupied = _db.select(
            'SELECT id FROM roots WHERE location_key=?', [location.key]);
        if (relocating &&
            occupied.isNotEmpty &&
            occupied.single['id'] != scope.reattachRootId) {
          throw StateError('Directory already belongs to another registration');
        }
        final rootId = existing.isEmpty
            ? const Uuid().v4()
            : existing.single['id'] as String;
        final identities = <(String, String), String>{
          for (final row
              in _db.select('SELECT * FROM identities WHERE root=?', [rootId]))
            (row['kind'] as String, row['reference'] as String):
                row['id'] as String
        };
        final additions = <(String, String), String>{};
        final paths = <(String, String), String>{
          for (final row in _db
              .select('SELECT * FROM identity_paths WHERE root=?', [rootId]))
            (row['kind'] as String, row['path'] as String): row['id'] as String
        };
        final changedPaths = <(String, String), String>{};
        List<String> bookPath(LocalScanBook book) =>
            book.reference == location.root.reference ? [] : [book.title];
        List<String> chapterPath(
                LocalScanBook book, LocalScanChapter chapter) =>
            [
              ...bookPath(book),
              if (chapter.reference != book.reference) chapter.title
            ];
        final pathCounts = <(String, String), int>{};
        void countPath(String kind, List<String> path) {
          final key = (kind, jsonEncode(path));
          pathCounts[key] = (pathCounts[key] ?? 0) + 1;
        }

        for (final book in scanned) {
          countPath('book', bookPath(book));
          for (final chapter in book.chapters) {
            final path = chapterPath(book, chapter);
            countPath('chapter', path);
            for (final page in chapter.pages) {
              countPath('page', [...path, page.name]);
            }
          }
        }
        final detached = <String>{
          for (final entry in identities.entries)
            if (entry.key.$2 == 'pica-detached-identity:${entry.value}')
              entry.value
        };
        final used = <(String, String)>{};
        var pageCount = 0;
        String identify(String kind, String reference, List<String> path) {
          final key = (kind, location.identityReference(reference));
          final named = (kind, jsonEncode(path));
          if (!used.add(key)) {
            throw const FormatException('Duplicate local library identity');
          }
          final unambiguous = pathCounts[named] == 1;
          if (relocating && !unambiguous) {
            throw const FormatException('Ambiguous local directory positions');
          }
          final previous = unambiguous ? paths[named] : null;
          final retained =
              relocating || detached.contains(previous) ? previous : null;
          final id = (!relocating ? identities[key] : null) ??
              retained ??
              '${kind == 'book' ? 'local-folder:' : ''}${const Uuid().v4()}';
          if (unambiguous) changedPaths[named] = id;
          if (relocating || identities[key] != id) additions[key] = id;
          return id;
        }

        final snapshots = <LocalLibraryBook>[];
        for (final scannedBook in scanned) {
          if (scannedBook.chapters.isEmpty ||
              scannedBook.chapters.any((chapter) => chapter.pages.isEmpty)) {
            throw const FormatException('Empty local book or chapter');
          }
          final bookId =
              identify('book', scannedBook.reference, bookPath(scannedBook));
          final scannedCover = scannedBook.cover.reference;
          final chapters = <LocalLibraryChapter>[];
          String? cover;
          for (final scannedChapter in scannedBook.chapters) {
            final path = chapterPath(scannedBook, scannedChapter);
            final chapterId =
                identify('chapter', scannedChapter.reference, path);
            final pages = <LocalLibraryPage>[];
            for (final page in scannedChapter.pages) {
              if (++pageCount > 50000) throw const LocalScanLimit(50000);
              if (page.isDirectory || page.name.isEmpty) {
                throw const FormatException('Invalid local page');
              }
              final id = identify('page', page.reference, [...path, page.name]);
              pages.add(LocalLibraryPage(id, page.reference, page.name));
              if (page.reference == scannedCover) cover = id;
            }
            chapters.add(LocalLibraryChapter(chapterId,
                scannedChapter.reference, scannedChapter.title, pages));
          }
          snapshots.add(LocalLibraryBook(bookId, rootId, scannedBook.reference,
              scannedBook.title, cover!, chapters));
        }
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        final scannedAt =
            existing.isEmpty || now > existing.single['scanned_at']
                ? now
                : (existing.single['scanned_at'] as int) + 1;
        _transaction(() {
          _db.execute(
              '''INSERT INTO roots(id,location_key,location,mode,scanned_at,active,needs_reattach)
        VALUES(?,?,?,?,?,1,0)
        ON CONFLICT(id) DO UPDATE SET location_key=excluded.location_key, location=excluded.location,
        mode=excluded.mode, scanned_at=excluded.scanned_at, active=1, needs_reattach=0''',
              [
                rootId,
                location.key,
                jsonEncode(location.toJson()),
                scope.mode.name,
                scannedAt
              ]);
          final insert = _db.prepare('INSERT INTO identities VALUES(?,?,?,?)');
          try {
            if (relocating) {
              _db.execute('DELETE FROM identities WHERE root=?', [rootId]);
              final assigned = additions.values.toSet();
              for (final entry in identities.entries) {
                if (!assigned.contains(entry.value)) {
                  insert.execute([
                    rootId,
                    entry.key.$1,
                    'pica-detached-identity:${entry.value}',
                    entry.value
                  ]);
                }
              }
            }
            for (final entry in additions.entries) {
              if (!relocating) {
                _db.execute('DELETE FROM identities WHERE id=?', [entry.value]);
              }
              insert.execute([rootId, entry.key.$1, entry.key.$2, entry.value]);
            }
          } finally {
            insert.dispose();
          }
          for (final entry
              in pathCounts.entries.where((entry) => entry.value > 1)) {
            _db.execute(
                'DELETE FROM identity_paths WHERE root=? AND kind=? AND path=?',
                [rootId, entry.key.$1, entry.key.$2]);
          }
          for (final entry in changedPaths.entries) {
            _db.execute(
                'DELETE FROM identity_paths WHERE id=? OR (root=? AND kind=? AND path=?)',
                [entry.value, rootId, entry.key.$1, entry.key.$2]);
            _db.execute('INSERT INTO identity_paths VALUES(?,?,?,?)',
                [rootId, entry.key.$1, entry.key.$2, entry.value]);
          }
          _db.execute('UPDATE books SET active=0 WHERE root=?', [rootId]);
          for (final (position, value) in snapshots.indexed) {
            _db.execute('''INSERT INTO books VALUES(?,?,?,1,?) ON CONFLICT(id)
          DO UPDATE SET snapshot=excluded.snapshot, active=1, position=excluded.position''',
                [value.id, rootId, jsonEncode(value.toJson()), position]);
          }
        });
        _invalidate(location.key);
        notifyListeners();
        return true;
      }, operationName: 'local-library-scan-commit');

  Future<bool> remove(String rootId) => DataMaintenance.run(() {
        _checkOpen();
        final rows = _db.select(
            'SELECT location_key FROM roots WHERE id=? AND active=1', [rootId]);
        if (rows.isEmpty) return false;
        _transaction(() =>
            _db.execute('UPDATE roots SET active=0 WHERE id=?', [rootId]));
        _invalidate(rows.single['location_key']);
        notifyListeners();
        return true;
      }, operationName: 'local-library-remove');

  void _transaction(void Function() operation) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      operation();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => dispose();

  @override
  void dispose() {
    if (!_open) return;
    _open = false;
    _generations.clear();
    _db.dispose();
    super.dispose();
  }
}

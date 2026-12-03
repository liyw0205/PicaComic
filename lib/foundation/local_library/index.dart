import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../data_maintenance.dart';
import 'location.dart';
import 'scan.dart';

class LocalLibraryRoot {
  const LocalLibraryRoot(this.id, this.location, this.mode, this.scannedAt);
  final String id;
  final LocalLibraryLocation location;
  final LocalScanMode mode;
  final DateTime scannedAt;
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
      this._owner, this._generation, this.location, this.mode);
  final Object _owner;
  final int _generation;
  final LocalLibraryLocation location;
  final LocalScanMode mode;
}

/// Keeps stable identities even when a scan temporarily removes their entries.
class LocalLibraryIndex extends ChangeNotifier {
  LocalLibraryIndex(String path) : _db = sqlite3.open(path) {
    _db.execute('''CREATE TABLE IF NOT EXISTS roots (
      id TEXT PRIMARY KEY, location_key TEXT NOT NULL UNIQUE, location TEXT NOT NULL,
      mode TEXT NOT NULL, scanned_at INTEGER NOT NULL, active INTEGER NOT NULL)''');
    _db.execute('''CREATE TABLE IF NOT EXISTS identities (
      root TEXT NOT NULL, kind TEXT NOT NULL, reference TEXT NOT NULL, id TEXT NOT NULL UNIQUE,
      PRIMARY KEY(root, kind, reference))''');
    _db.execute('''CREATE TABLE IF NOT EXISTS books (
      id TEXT PRIMARY KEY, root TEXT NOT NULL, snapshot TEXT NOT NULL, active INTEGER NOT NULL,
      position INTEGER NOT NULL)''');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS books_by_root ON books(root, active)');
  }

  final Database _db;
  final _owner = Object();
  final _generations = <String, int>{};
  bool _open = true;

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
      DateTime.fromMillisecondsSinceEpoch(row['scanned_at'], isUtc: true));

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
          LocalLibraryLocation location, LocalScanMode mode) =>
      DataMaintenance.run(() {
        _checkOpen();
        return LocalLibraryScanScope._(
            _owner, _invalidate(location.key), location, mode);
      }, operationName: 'local-library-scan-start');

  bool isCurrent(LocalLibraryScanScope scope) =>
      _open &&
      identical(scope._owner, _owner) &&
      _generations[scope.location.key] == scope._generation;

  int _invalidate(String key) =>
      _generations[key] = (_generations[key] ?? 0) + 1;

  Future<bool> applyScan(
          LocalLibraryScanScope scope, List<LocalScanBook> scanned,
          {bool Function()? isCurrent}) =>
      DataMaintenance.run(() {
        if (!this.isCurrent(scope) || isCurrent?.call() == false) return false;
        final location = scope.location;
        final existing = _db.select(
            'SELECT id FROM roots WHERE location_key=?', [location.key]);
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
        final used = <(String, String)>{};
        var pageCount = 0;
        String identify(String kind, String reference) {
          final key = (kind, location.identityReference(reference));
          if (!used.add(key)) {
            throw const FormatException('Duplicate local library identity');
          }
          return identities[key] ??
              additions.putIfAbsent(
                  key,
                  () =>
                      '${kind == 'book' ? 'local-folder:' : ''}${const Uuid().v4()}');
        }

        final snapshots = <LocalLibraryBook>[];
        for (final scannedBook in scanned) {
          if (scannedBook.chapters.isEmpty ||
              scannedBook.chapters.any((chapter) => chapter.pages.isEmpty)) {
            throw const FormatException('Empty local book or chapter');
          }
          final bookId = identify('book', scannedBook.reference);
          final scannedCover = scannedBook.cover.reference;
          final chapters = <LocalLibraryChapter>[];
          String? cover;
          for (final scannedChapter in scannedBook.chapters) {
            final chapterId = identify('chapter', scannedChapter.reference);
            final pages = <LocalLibraryPage>[];
            for (final page in scannedChapter.pages) {
              if (++pageCount > 50000) throw const LocalScanLimit(50000);
              if (page.isDirectory || page.name.isEmpty) {
                throw const FormatException('Invalid local page');
              }
              final id = identify('page', page.reference);
              pages.add(LocalLibraryPage(id, page.reference, page.name));
              if (page.reference == scannedCover) cover = id;
            }
            chapters.add(LocalLibraryChapter(chapterId,
                scannedChapter.reference, scannedChapter.title, pages));
          }
          snapshots.add(LocalLibraryBook(bookId, rootId, scannedBook.reference,
              scannedBook.title, cover!, chapters));
        }
        _transaction(() {
          _db.execute('''INSERT INTO roots VALUES(?,?,?,?,?,1)
        ON CONFLICT(location_key) DO UPDATE SET location=excluded.location,
        mode=excluded.mode, scanned_at=excluded.scanned_at, active=1''', [
            rootId,
            location.key,
            jsonEncode(location.toJson()),
            scope.mode.name,
            DateTime.now().toUtc().millisecondsSinceEpoch
          ]);
          final insert = _db.prepare('INSERT INTO identities VALUES(?,?,?,?)');
          try {
            for (final entry in additions.entries) {
              insert.execute([rootId, entry.key.$1, entry.key.$2, entry.value]);
            }
          } finally {
            insert.dispose();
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

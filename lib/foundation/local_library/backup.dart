part of 'index.dart';

const localLibraryBackupName = 'local-library.json';
const localReadingBackupName = 'local-reading.json';
const localLibraryBackupBytes = 64 * 1024 * 1024;

String _archiveText(Object? value) {
  if (value is! String || value.isEmpty || value.length > 4096) {
    throw const FormatException('本地库备份文本无效');
  }
  return value;
}

String _archiveId(Object? value, [bool book = false]) {
  final id = _archiveText(value);
  final uuid = book && id.startsWith('local-folder:')
      ? id.substring('local-folder:'.length)
      : book
          ? ''
          : id;
  if (!RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$')
      .hasMatch(uuid)) {
    throw const FormatException('本地库备份身份无效');
  }
  return id;
}

List<dynamic> _archiveList(Object? value, int limit) {
  if (value is! List || value.length > limit) {
    throw const FormatException('本地库备份条目无效或过多');
  }
  return value;
}

Map<String, dynamic> _archiveMap(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('本地库备份结构无效');
  }
  return value;
}

String _detachedReference(String id) => 'pica-detached-identity:$id';

/// Portable identities and relative display positions, without access grants.
class LocalLibraryBackup {
  LocalLibraryBackup._(this.roots);
  final List<LocalLibraryBackupRoot> roots;

  factory LocalLibraryBackup.decode(Object? input) {
    final data = _archiveMap(input);
    if (data['version'] != 1) {
      throw const FormatException('不支持的本地库备份版本');
    }
    final roots = <LocalLibraryBackupRoot>[];
    final allIds = <String>{};
    for (final value in _archiveList(data['roots'], 1000)) {
      final row = _archiveMap(value);
      final id = _archiveId(row['id']);
      if (!allIds.add(id)) throw const FormatException('本地库目录身份重复');
      final name = _archiveText(row['name']);
      final mode = LocalScanMode.values
          .where((mode) => mode.name == row['mode'])
          .firstOrNull;
      if (mode == null) throw const FormatException('本地库目录模式无效');
      final identities = <String, String>{};
      for (final item in _archiveList(row['identities'], 100000)) {
        final record = _archiveMap(item);
        final kind = record['kind'];
        if (!['book', 'chapter', 'page'].contains(kind)) {
          throw const FormatException('本地库身份类型无效');
        }
        final itemId = _archiveId(record['id'], kind == 'book');
        if (!allIds.add(itemId) || allIds.length > 100000) {
          throw const FormatException('本地库身份重复或过多');
        }
        identities[itemId] = kind as String;
      }
      final paths = <(String, String), String>{};
      final pathIds = <String>{};
      for (final item in _archiveList(row['paths'], 100000)) {
        final record = _archiveMap(item);
        final itemId = _archiveText(record['id']);
        final kind = identities[itemId];
        if (kind == null || kind != record['kind'] || !pathIds.add(itemId)) {
          throw const FormatException('本地库相对位置身份无效');
        }
        final path =
            _archiveList(record['path'], 16).map(_archiveText).toList();
        if (paths.containsKey((kind, jsonEncode(path)))) {
          throw const FormatException('本地库相对位置重复');
        }
        paths[(kind, jsonEncode(path))] = itemId;
      }
      final books = <({LocalLibraryBook book, bool active, int position})>[];
      final bookIds = <String>{};
      final seen = <String>{};
      for (final item in _archiveList(row['books'], 10000)) {
        final record = _archiveMap(item);
        final bookId = _archiveText(record['id']);
        if (identities[bookId] != 'book' ||
            !bookIds.add(bookId) ||
            record['active'] is! bool ||
            record['position'] is! int ||
            (record['position'] as int) < 0) {
          throw const FormatException('本地库作品身份无效');
        }
        final chapters = <LocalLibraryChapter>[];
        for (final item in _archiveList(record['chapters'], 50000)) {
          final chapter = _archiveMap(item);
          final chapterId = _archiveText(chapter['id']);
          if (identities[chapterId] != 'chapter' || !seen.add(chapterId)) {
            throw const FormatException('本地库章节身份无效');
          }
          final pages = <LocalLibraryPage>[];
          for (final item in _archiveList(chapter['pages'], 50000)) {
            final page = _archiveMap(item);
            final pageId = _archiveText(page['id']);
            if (identities[pageId] != 'page' || !seen.add(pageId)) {
              throw const FormatException('本地库图片身份无效');
            }
            pages.add(LocalLibraryPage(pageId, _detachedReference(pageId),
                _archiveText(page['name'])));
          }
          if (pages.isEmpty) throw const FormatException('本地库章节为空');
          chapters.add(LocalLibraryChapter(
              chapterId,
              _detachedReference(chapterId),
              _archiveText(chapter['title']),
              pages));
        }
        final cover = _archiveText(record['coverPageId']);
        if (chapters.isEmpty ||
            !chapters
                .expand((chapter) => chapter.pages)
                .any((page) => page.id == cover)) {
          throw const FormatException('本地库封面无效');
        }
        books.add((
          book: LocalLibraryBook(bookId, id, _detachedReference(bookId),
              _archiveText(record['title']), cover, chapters),
          active: record['active'],
          position: record['position']
        ));
      }
      roots.add(LocalLibraryBackupRoot(
          id,
          name,
          mode,
          Map.unmodifiable(identities),
          Map.unmodifiable(paths),
          List.unmodifiable(books)));
    }
    return LocalLibraryBackup._(List.unmodifiable(roots));
  }
}

class LocalLibraryBackupRoot {
  const LocalLibraryBackupRoot(
      this.id, this.name, this.mode, this.identities, this.paths, this.books);
  final String id, name;
  final LocalScanMode mode;
  final Map<String, String> identities;
  final Map<(String, String), String> paths;
  final List<({LocalLibraryBook book, bool active, int position})> books;
}

class LocalReadingBackup {
  LocalReadingBackup._(this.positions);
  final Map<String, LocalLibraryPosition> positions;

  factory LocalReadingBackup.decode(Object? input) {
    final data = _archiveMap(input);
    if (data['version'] != 1) throw const FormatException('不支持的本地阅读备份版本');
    final positions = <String, LocalLibraryPosition>{};
    for (final item in _archiveList(data['positions'], 100000)) {
      final row = _archiveMap(item);
      final book = _archiveId(row['book'], true);
      if (positions.containsKey(book)) throw const FormatException('本地阅读位置重复');
      positions[book] =
          (chapter: _archiveId(row['chapter']), page: _archiveId(row['page']));
    }
    return LocalReadingBackup._(Map.unmodifiable(positions));
  }
}

extension LocalLibraryBackupAccess on LocalLibraryIndex {
  Map<String, Object> exportLibrary() {
    _checkOpen();
    return {
      'version': 1,
      'roots': [
        for (final root in roots)
          {
            'id': root.id,
            'name': root.location.root.name,
            'mode': root.mode.name,
            'identities': [
              for (final row in _db.select(
                  'SELECT id, kind FROM identities WHERE root=?', [root.id]))
                {'id': row['id'], 'kind': row['kind']}
            ],
            'paths': [
              for (final row in _db.select(
                  'SELECT id, kind, path FROM identity_paths WHERE root=?',
                  [root.id]))
                {
                  'id': row['id'],
                  'kind': row['kind'],
                  'path': jsonDecode(row['path'])
                }
            ],
            'books': [
              for (final row in _db.select(
                  'SELECT snapshot, active, position FROM books WHERE root=? AND active=1 ORDER BY position',
                  [
                    root.id
                  ]))
                _exportBook(
                    LocalLibraryBook.fromJson(jsonDecode(row['snapshot'])), row)
            ]
          }
      ]
    };
  }

  Map<String, Object> _exportBook(LocalLibraryBook book, Row row) => {
        'id': book.id,
        'title': book.title,
        'coverPageId': book.coverPageId,
        'active': row['active'] == 1,
        'position': row['position'],
        'chapters': [
          for (final chapter in book.chapters)
            {
              'id': chapter.id,
              'title': chapter.title,
              'pages': [
                for (final page in chapter.pages)
                  {'id': page.id, 'name': page.name}
              ]
            }
        ]
      };

  Map<String, Object> exportReading() {
    _checkOpen();
    return {
      'version': 1,
      'positions': [
        for (final row
            in _db.select('SELECT book, chapter, page FROM reading_positions'))
          {'book': row['book'], 'chapter': row['chapter'], 'page': row['page']}
      ]
    };
  }

  /// Apply to a staged index; existing local registrations and positions win.
  void mergeBackup(
      {LocalLibraryBackup? library,
      LocalReadingBackup? reading,
      required String pendingDirectory}) {
    _checkOpen();
    _transaction(() {
      for (final root in library?.roots ?? const <LocalLibraryBackupRoot>[]) {
        if (_db
            .select('SELECT 1 FROM roots WHERE id=?', [root.id]).isNotEmpty) {
          continue;
        }
        final location = LocalLibraryLocation.file(
            '$pendingDirectory/${root.id}', root.name);
        _db.execute(
            'INSERT INTO roots(id,location_key,location,mode,scanned_at,active,needs_reattach) VALUES(?,?,?,?,0,1,1)',
            [
              root.id,
              location.key,
              jsonEncode(location.toJson()),
              root.mode.name
            ]);
        for (final entry in root.identities.entries) {
          _db.execute('INSERT INTO identities VALUES(?,?,?,?)',
              [root.id, entry.value, _detachedReference(entry.key), entry.key]);
        }
        for (final entry in root.paths.entries) {
          _db.execute('INSERT INTO identity_paths VALUES(?,?,?,?)',
              [root.id, entry.key.$1, entry.key.$2, entry.value]);
        }
        for (final entry in root.books) {
          _db.execute('INSERT INTO books VALUES(?,?,?,?,?)', [
            entry.book.id,
            root.id,
            jsonEncode(entry.book.toJson()),
            entry.active ? 1 : 0,
            entry.position
          ]);
        }
      }
      final chapterOwners = <String, String>{};
      final pageOwners = <String, (String, String)>{};
      if (reading != null) {
        for (final row in _db.select('SELECT snapshot FROM books')) {
          final book = LocalLibraryBook.fromJson(jsonDecode(row['snapshot']));
          for (final chapter in book.chapters) {
            chapterOwners[chapter.id] = book.id;
            for (final page in chapter.pages) {
              pageOwners[page.id] = (book.id, chapter.id);
            }
          }
        }
      }
      for (final entry in reading?.positions.entries ??
          const <MapEntry<String, LocalLibraryPosition>>[]) {
        final chapter = chapterOwners[entry.value.chapter];
        final page = pageOwners[entry.value.page];
        if ((chapter != null && chapter != entry.key) ||
            (page != null && page != (entry.key, entry.value.chapter))) {
          throw const FormatException('本地阅读位置与作品或章节不匹配');
        }
        _db.execute('INSERT OR IGNORE INTO reading_positions VALUES(?,?,?)',
            [entry.key, entry.value.chapter, entry.value.page]);
      }
    });
  }

  void snapshotTo(String destination) {
    _checkOpen();
    _db.execute('VACUUM INTO ?', [destination]);
  }
}

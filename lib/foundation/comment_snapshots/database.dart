import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

const commentSnapshotDatabaseName = 'comment_snapshots.db';
const commentSnapshotDatabaseVersion = 1;

void createCommentSnapshotSchema(Database db) {
  final version = db.select('PRAGMA user_version').single.values.single;
  if (version != 0 && version != commentSnapshotDatabaseVersion) {
    throw const FormatException('Unsupported comment snapshot database');
  }
  db.execute('PRAGMA foreign_keys=ON');
  db.execute('BEGIN IMMEDIATE');
  try {
    db.execute('''CREATE TABLE IF NOT EXISTS snapshots (
      scope TEXT PRIMARY KEY, source TEXT NOT NULL, comic_id TEXT NOT NULL,
      version TEXT NOT NULL, title TEXT NOT NULL, source_name TEXT NOT NULL,
      chapter_title TEXT, saved_at INTEGER NOT NULL,
      locked INTEGER NOT NULL CHECK(locked IN (0,1)),
      max_page INTEGER CHECK(max_page>=0), terminal_page INTEGER CHECK(terminal_page>=1),
      metadata_page INTEGER NOT NULL CHECK(metadata_page>=1))''');
    db.execute('''CREATE TABLE IF NOT EXISTS pages (
      scope TEXT NOT NULL REFERENCES snapshots(scope) ON DELETE CASCADE,
      version TEXT NOT NULL, page INTEGER NOT NULL CHECK(page>=1),
      payload TEXT NOT NULL, PRIMARY KEY(scope,page))''');
    db.execute('CREATE INDEX IF NOT EXISTS snapshots_by_book '
        'ON snapshots(source,comic_id,scope)');
    db.execute('PRAGMA user_version=$commentSnapshotDatabaseVersion');
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

void validateCommentSnapshotDatabase(Database db) {
  if (db.select('PRAGMA quick_check').single.values.single != 'ok' ||
      db.select('PRAGMA user_version').single.values.single !=
          commentSnapshotDatabaseVersion) {
    throw const FormatException('Invalid comment snapshot database');
  }
  final tables = db
      .select("SELECT name FROM sqlite_master WHERE type='table'")
      .map((row) => row['name'])
      .toSet();
  if (!tables.containsAll({'snapshots', 'pages'}) ||
      db.select('PRAGMA foreign_key_check').isNotEmpty) {
    throw const FormatException('Invalid comment snapshot schema');
  }

  final snapshots = <String, Row>{};
  for (final row in db.select('SELECT * FROM snapshots')) {
    final scope = CommentSnapshotScope.fromKey(row['scope']);
    if (scope.source != row['source'] ||
        scope.comicId != row['comic_id'] ||
        row['version'] is! String ||
        (row['version'] as String).isEmpty ||
        (row['version'] as String).length > 128 ||
        row['title'] is! String ||
        (row['title'] as String).length > 4096 ||
        row['source_name'] is! String ||
        (row['source_name'] as String).length > 4096 ||
        row['chapter_title'] != null &&
            (row['chapter_title'] is! String ||
                (row['chapter_title'] as String).length > 4096) ||
        row['saved_at'] is! int ||
        row['saved_at'] < 0 ||
        row['locked'] is! int ||
        row['locked'] < 0 ||
        row['locked'] > 1 ||
        row['max_page'] != null &&
            (row['max_page'] is! int || row['max_page'] < 0) ||
        row['terminal_page'] != null &&
            (row['terminal_page'] is! int || row['terminal_page'] < 1) ||
        row['metadata_page'] is! int ||
        row['metadata_page'] < 1) {
      throw const FormatException('Invalid comment snapshot metadata');
    }
    snapshots[row['scope']] = row;
  }

  final seenFirstPages = <String>{};
  final seenMetadataPages = <String>{};
  final seenTerminalPages = <String>{};
  for (final row in db.select('SELECT * FROM pages ORDER BY scope,page')) {
    final header = snapshots[row['scope']];
    if (header == null ||
        row['version'] != header['version'] ||
        row['page'] is! int ||
        row['page'] < 1 ||
        row['payload'] is! String) {
      throw const FormatException('Invalid comment snapshot page identity');
    }
    final page = CommentSnapshotPage.decode(row['payload']);
    if (page.page != row['page']) {
      throw const FormatException('Invalid comment snapshot page payload');
    }
    if (row['page'] == 1) seenFirstPages.add(row['scope']);
    if (row['page'] == header['metadata_page']) {
      seenMetadataPages.add(row['scope']);
    }
    if (row['page'] == header['terminal_page'] && page.isTerminal) {
      seenTerminalPages.add(row['scope']);
    }
    if (header['terminal_page'] != null &&
        row['page'] > header['terminal_page']) {
      throw const FormatException('Comment page exceeds terminal page');
    }
  }
  if (snapshots.keys.any((scope) =>
      !seenFirstPages.contains(scope) ||
      !seenMetadataPages.contains(scope) ||
      snapshots[scope]!['terminal_page'] != null &&
          !seenTerminalPages.contains(scope))) {
    throw const FormatException('Incomplete comment snapshot metadata');
  }
}

void validateCommentSnapshotDatabaseFile(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    validateCommentSnapshotDatabase(db);
  } finally {
    db.dispose();
  }
}

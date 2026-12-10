part of 'local_favorites.dart';

/// Zero-based positions belong to this exact directory, not to saved history.
class ChapterReadScope {
  ChapterReadScope._(WorkKey key, this.prefix, List<String> keys)
      : work = workKey(key.source, key.id),
        chapterKeys = List.unmodifiable(keys),
        _indexes = {for (final entry in keys.indexed) entry.$2: entry.$1} {
    if (key.source.trim().isEmpty || key.id.trim().isEmpty) {
      throw const FormatException('Missing chapter work identity');
    }
  }

  factory ChapterReadScope.stable(WorkKey work, Iterable<String> chapterIds) {
    final ids = chapterIds.toList();
    if (ids.any((id) => id.trim().isEmpty) ||
        ids.toSet().length != ids.length) {
      throw const FormatException('Missing or duplicate chapter identity');
    }
    return ChapterReadScope._(work, 's:', [for (final id in ids) 's:$id']);
  }

  factory ChapterReadScope.positional(WorkKey work, Iterable<String> titles) {
    final snapshot = titles.toList();
    final digest = sha256.convert(utf8.encode(jsonEncode(snapshot)));
    final prefix = 'p:$digest:';
    return ChapterReadScope._(work, prefix,
        [for (var i = 0; i < snapshot.length; i++) '$prefix${i + 1}']);
  }

  final WorkKey work;
  final String prefix;
  final List<String> chapterKeys;
  final Map<String, int> _indexes;
  int get length => chapterKeys.length;

  bool matches(ChapterReadScope? other) =>
      other != null &&
      work == other.work &&
      prefix == other.prefix &&
      const ListEquality<String>().equals(chapterKeys, other.chapterKeys);
}

void _validateChapterReadRow(Row row) {
  final source = row['source'];
  final target = row['target'];
  final key = row['chapter'];
  final read = row['is_read'];
  final at = row['updated_at'];
  final validKey = key is String &&
      ((key.startsWith('s:') && key.substring(2).trim().isNotEmpty) ||
          (RegExp(r'^p:[a-f0-9]{64}:[1-9]\d*$').hasMatch(key) &&
              int.tryParse(key.split(':').last) != null));
  if (source is! String ||
      source.trim().isEmpty ||
      target is! String ||
      target.trim().isEmpty ||
      !validKey ||
      read is! int ||
      (read != 0 && read != 1) ||
      at is! int ||
      at <= 0 ||
      at >= 0x7fffffffffffffff) {
    throw const FormatException('Invalid chapter read state');
  }
}

void _checkChapterReadClock(Object? previous) {
  if (previous != null &&
      (previous is! int || previous >= 0x7ffffffffffffffe)) {
    throw StateError('Chapter read state timestamp cannot advance');
  }
}

extension ChapterReadStates on LocalFavoritesManager {
  bool get chapterReadStatesAvailable => _isOpen;

  bool Function() captureChapterReadOwner() {
    final epoch = _chapterReadEpoch;
    return () => _isOpen && epoch == _chapterReadEpoch;
  }

  Map<int, bool> chapterReadOverrides(ChapterReadScope scope) {
    if (!_isOpen || scope.length == 0) return const {};
    final result = <int, bool>{};
    for (final row in _db.select('''
      SELECT * FROM marks.chapter_read_states
      WHERE source = ? AND target = ? AND chapter LIKE ?
    ''', [scope.work.source, scope.work.id, '${scope.prefix}%'])) {
      _validateChapterReadRow(row);
      final index = scope._indexes[row['chapter']];
      if (index != null) result[index] = row['is_read'] == 1;
    }
    return Map.unmodifiable(result);
  }

  Future<void> setChapterReadStates(
      ChapterReadScope scope, Iterable<int> indexes,
      {required bool read, bool Function()? isCurrent}) {
    final selected = indexes.toSet();
    for (final index in selected) {
      RangeError.checkValidIndex(index, scope.chapterKeys);
    }
    if (selected.isEmpty) return Future.value();
    final epoch = _chapterReadEpoch;
    return DataMaintenance.run(() async {
      if (!_isOpen ||
          epoch != _chapterReadEpoch ||
          isCurrent?.call() == false) {
        throw StateError('Chapter read state storage changed');
      }
      final now = DateTime.now().microsecondsSinceEpoch;
      _transaction(() {
        for (final index in selected) {
          final previous = _db.select('''
            SELECT updated_at FROM marks.chapter_read_states
            WHERE source = ? AND target = ? AND chapter = ?
          ''', [scope.work.source, scope.work.id, scope.chapterKeys[index]]);
          if (previous.isNotEmpty) {
            _checkChapterReadClock(previous.single['updated_at']);
          }
          _db.execute('''
            INSERT INTO marks.chapter_read_states VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(source, target, chapter) DO UPDATE
            SET is_read = excluded.is_read,
              updated_at = max(updated_at + 1, excluded.updated_at)
          ''', [
            scope.work.source,
            scope.work.id,
            scope.chapterKeys[index],
            read ? 1 : 0,
            now
          ]);
        }
      });
      chapterReadStatesVersion.value++;
      await saveData();
    }, operationName: 'edit-chapter-read-states');
  }

  void _mergeChapterReadStates(Database source) {
    if (source
        .select("SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name = 'chapter_read_states'")
        .isEmpty) {
      return;
    }
    for (final row in source.select('SELECT * FROM chapter_read_states')) {
      _validateChapterReadRow(row);
      _db.execute('''
        INSERT INTO marks.chapter_read_states VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(source, target, chapter) DO UPDATE
        SET is_read = excluded.is_read, updated_at = excluded.updated_at
        WHERE (excluded.updated_at, 1 - excluded.is_read) >
          (chapter_read_states.updated_at, 1 - chapter_read_states.is_read)
      ''', [
        row['source'],
        row['target'],
        row['chapter'],
        row['is_read'],
        row['updated_at']
      ]);
    }
  }
}

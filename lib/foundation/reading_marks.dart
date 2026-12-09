part of 'local_favorites.dart';

enum ReadingState {
  unread('未看'),
  reading('在看'),
  finished('看完');

  const ReadingState(this.label);
  final String label;
}

typedef WorkKey = ({String source, String id});

WorkKey? favoriteWorkKey(FavoriteItem item) {
  final source = item.type.markSource;
  if (source == null || item.target.isEmpty) return null;
  return workKey(source, item.target);
}

WorkKey workKey(String source, String id) => (
      source: source,
      id: source == 'hitomi' ? (hitomiGalleryIdFromTarget(id) ?? id) : id,
    );

class ReadingMark {
  const ReadingMark(this.state, this.labels);
  static const empty = ReadingMark(ReadingState.unread, <String>[]);
  final ReadingState state;
  final List<String> labels;
  bool get isEmpty => state == ReadingState.unread && labels.isEmpty;

  factory ReadingMark.fromRow(Row row) => ReadingMark(
      ReadingState.values[row['state'] as int],
      List<String>.unmodifiable(jsonDecode(row['labels'] as String) as List));
}

extension WorkReadingMarks on LocalFavoritesManager {
  void _invalidateMarks() {
    _marksCache = null;
    marksVersion.value++;
  }

  Map<WorkKey, ReadingMark> get _activeMarks => _marksCache ??= {
        for (final row in _db.select(
            "SELECT * FROM marks.works WHERE state != 0 OR labels != '[]'"))
          (source: row['source'] as String, id: row['target'] as String):
              ReadingMark.fromRow(row),
      };

  ReadingMark readingMark(WorkKey? key) => key == null || !_isOpen
      ? ReadingMark.empty
      : _activeMarks[key] ?? ReadingMark.empty;

  List<String> get readingLabels => !_isOpen
      ? []
      : (_activeMarks.values.expand((m) => m.labels).toSet().toList()..sort());

  Future<void> editReadingMarks(Iterable<WorkKey> works,
      {ReadingState? state,
      Iterable<String> addLabels = const [],
      Iterable<String> removeLabels = const []}) {
    final keys = works.toSet();
    final add = addLabels.toSet();
    final remove = removeLabels.toSet();
    if (keys.isEmpty || (state == null && add.isEmpty && remove.isEmpty)) {
      return Future.value();
    }
    return DataMaintenance.run(() async {
      final now = DateTime.now().microsecondsSinceEpoch;
      _transaction(() {
        for (final key in keys) {
          final previous = readingMark(key);
          final labels = {...previous.labels, ...add}
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && !remove.contains(s))
              .toSet()
              .toList()
            ..sort();
          _db.execute('''
            INSERT INTO marks.works VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(source,target) DO UPDATE SET state=excluded.state,
              labels=excluded.labels, updated_at=max(updated_at+1,excluded.updated_at)
          ''', [
            key.source,
            key.id,
            (state ?? previous.state).index,
            jsonEncode(labels),
            now
          ]);
        }
      });
      _invalidateMarks();
      await saveData();
    }, operationName: 'edit-reading-marks');
  }

  void _mergeReadingMarks(String path) {
    if (!File(path).existsSync()) return;
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      for (final row in db.select('SELECT * FROM works')) {
        // Validate the record before importing it into the live cache.
        ReadingMark.fromRow(row);
        _db.execute('''
          INSERT INTO marks.works VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(source,target) DO UPDATE SET state=excluded.state,
            labels=excluded.labels, updated_at=excluded.updated_at
          WHERE (excluded.updated_at, excluded.state, excluded.labels) >
                (works.updated_at, works.state, works.labels)
        ''', [
          row['source'],
          row['target'],
          row['state'],
          row['labels'],
          row['updated_at']
        ]);
      }
      _mergeChapterReadStates(db);
      _mergeFollowUpdateRecords(db);
      _mergeFollowPreferences(db);
    } finally {
      db.dispose();
    }
  }
}

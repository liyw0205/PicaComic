part of "history.dart";

// 直接用history.db了, 没必要再加一个favorites.db

class ImageFavorite {
  /// unique id for the comic
  final String id;

  final String imagePath;

  final String title;

  final int ep;

  final int page;

  final Map<String, dynamic> otherInfo;

  const ImageFavorite(
      this.id, this.imagePath, this.title, this.ep, this.page, this.otherInfo);

  String get key => '$id\u0000$ep\u0000$page';

  DateTime? get collectedAt => imageFavoriteTime(otherInfo);

  ImageFavoriteIdentity? get identity =>
      ImageFavoriteIdentity.resolve(id, otherInfo, _sourceKeys);

  static Set<String> get _sourceKeys => {
        'picacg',
        'ehentai',
        'jm',
        'hitomi',
        'htmanga',
        'htManga',
        'nhentai',
        ...ComicSource.sources.map((source) => source.key),
      };

  String get groupKey =>
      identity?.key ?? ImageFavoriteIdentity.unknownKey(id, ep, page);
}

/// A bounded image-favorite query and its keyset continuation cursor.
///
/// The cursor is the rowid of the last returned row. Unlike OFFSET, it does
/// not shift when a favorite is deleted while the user is scrolling.
class ImageFavoritePage {
  final List<ImageFavorite> items;
  final int? nextCursor;

  /// The rowid of the newest item in this page, if the page is non-empty.
  ///
  /// Consumers that keep a loaded window can use this as a watermark for an
  /// incremental refresh. It is intentionally separate from [nextCursor],
  /// which points toward older rows.
  final int? firstRowId;

  const ImageFavoritePage(this.items, this.nextCursor, [this.firstRowId]);

  bool get hasMore => nextCursor != null;
}

class ImageFavoriteManager {
  static Database get _db => HistoryManager()._db;
  static final _changes = ValueNotifier<int>(0);
  static Listenable get changes => _changes;
  static bool _uiRefreshQueued = false;
  static bool _refreshMePagePending = false;
  static bool _refreshImagePagePending = false;
  static const _titleSearchTable = 'image_favorites_title_fts';
  static bool _titleSearchFtsAvailable = false;

  static void _scheduleUiRefresh(
      {bool mePage = false, bool imagePage = false}) {
    _refreshMePagePending = _refreshMePagePending || mePage;
    _refreshImagePagePending = _refreshImagePagePending || imagePage;
    if (_uiRefreshQueued) return;
    _uiRefreshQueued = true;
    // Let all writes in the current maintenance turn finish before notifying
    // pages. A timer event coalesces awaits inside one batch, while still
    // updating the UI promptly after the batch completes.
    Future<void>.delayed(Duration.zero).then((_) {
      _uiRefreshQueued = false;
      final refreshMePage = _refreshMePagePending;
      final refreshImagePage = _refreshImagePagePending;
      _refreshMePagePending = false;
      _refreshImagePagePending = false;
      if (refreshMePage) {
        StateController.findOrNull(tag: "me_page")?.update();
      }
      if (refreshImagePage) {
        _changes.value++;
        StateController.findOrNull(tag: "image_favorites_page")?.refresh();
      }
    });
  }

  /// 检查表image_favorites是否存在, 不存在则创建
  static void init() {
    _init(_db);
  }

  static void _init(Database db) {
    db.execute("CREATE TABLE IF NOT EXISTS image_favorites ("
        "id TEXT,"
        "title TEXT NOT NULL,"
        "cover TEXT NOT NULL,"
        "ep INTEGER NOT NULL,"
        "page INTEGER NOT NULL,"
        "other TEXT NOT NULL,"
        "PRIMARY KEY (id, ep, page)"
        ");");
    _titleSearchFtsAvailable = _initTitleSearchFts(db);
    _ImageFavoriteGroups.init(db);
  }

  static Future<ImageFavoriteGroupPage> getGroups({
    ImageFavoriteGroupQuery query = const ImageFavoriteGroupQuery(),
    int limit = 60,
    ImageFavoriteGroupCursor? after,
  }) =>
      _ImageFavoriteGroups.getPage(query: query, limit: limit, after: after);

  static Future<ImageFavoritePage> getGroupImages(String groupKey,
          {int limit = 60, int? afterRowId}) =>
      _ImageFavoriteGroups.getImages(groupKey,
          limit: limit, afterRowId: afterRowId);

  static Future<ImageFavoriteRemoval> prepareGroupRemoval(
          Iterable<String> groupKeys) =>
      _ImageFavoriteGroups.prepareRemoval(groups: groupKeys);

  static Future<ImageFavoriteRemoval> prepareImageRemoval(
          Iterable<ImageFavorite> images) =>
      _ImageFavoriteGroups.prepareRemoval(images: images);

  /// Add a trigram search index without making it part of the sync format.
  ///
  /// Older databases only contain [image_favorites]. The external-content
  /// table is rebuilt once when first introduced and kept current by local
  /// triggers. A savepoint makes unsupported FTS builds or damaged metadata
  /// harmless: the regular parameterized `instr(lower(title), ?)` query stays
  /// available and startup can continue.
  static bool _initTitleSearchFts(Database db) {
    const savepoint = 'pica_image_favorites_fts_init';
    try {
      db.execute('savepoint $savepoint;');
      final existed = db.select('''
        select 1 from sqlite_master
        where type = 'table' and name = ?;
      ''', [_titleSearchTable]).isNotEmpty;
      db.execute('''
        create virtual table if not exists $_titleSearchTable using fts5(
          title,
          content='image_favorites',
          content_rowid='rowid',
          tokenize='trigram'
        );
      ''');
      db.execute('''
        create trigger if not exists image_favorites_title_fts_ai
        after insert on image_favorites
        begin
          insert into $_titleSearchTable(rowid, title)
          values (new.rowid, new.title);
        end;
      ''');
      db.execute('''
        create trigger if not exists image_favorites_title_fts_ad
        after delete on image_favorites
        begin
          insert into $_titleSearchTable($_titleSearchTable, rowid, title)
          values ('delete', old.rowid, old.title);
        end;
      ''');
      db.execute('''
        create trigger if not exists image_favorites_title_fts_au
        after update of title on image_favorites
        begin
          insert into $_titleSearchTable($_titleSearchTable, rowid, title)
          values ('delete', old.rowid, old.title);
          insert into $_titleSearchTable(rowid, title)
          values (new.rowid, new.title);
        end;
      ''');
      if (!existed) {
        db.execute('''
          insert into $_titleSearchTable($_titleSearchTable)
          values ('rebuild');
        ''');
      }
      db.execute('release $savepoint;');
      return true;
    } catch (_) {
      try {
        db.execute('rollback to $savepoint;');
        db.execute('release $savepoint;');
      } catch (_) {
        // The outer database transaction remains responsible for its own
        // rollback if the connection rejected the savepoint itself.
      }
      return false;
    }
  }

  static bool _canUseTitleSearchFts(String keyword) =>
      _titleSearchFtsAvailable && keyword.runes.length >= 3;

  static String _titleSearchQuery(String keyword) =>
      '"${keyword.replaceAll('"', '""')}"';

  static Future<void> add(ImageFavorite favorite) {
    if (DataMaintenance.busy) {
      return DataMaintenance.run<void>(() => add(favorite));
    }
    return _add(favorite);
  }

  static Future<void> _add(ImageFavorite favorite) async {
    final other = Map<String, dynamic>.from(favorite.otherInfo);
    other.putIfAbsent(
        'favoriteTime', () => DateTime.now().toUtc().toIso8601String());
    _db.execute("""
      insert into image_favorites(id, title, cover, ep, page, other)
      values(?, ?, ?, ?, ?, ?);
    """, [
      favorite.id,
      favorite.title,
      favorite.imagePath,
      favorite.ep,
      favorite.page,
      jsonEncode(other)
    ]);
    DataMaintenance.recordSyncRequest();
    if (!DataMaintenance.syncSuppressed) await Webdav.uploadData();
    _scheduleUiRefresh(mePage: true, imagePage: true);
  }

  static List<ImageFavorite> getAll() {
    var res = _db.select("""
      select * from image_favorites
      order by rowid desc;
    """);
    return res.map(_fromRow).toList();
  }

  /// Read one bounded page using a stable keyset cursor.
  static ImageFavoritePage getPage({
    int limit = 60,
    int? afterRowId,
    int? newerThanOrEqualRowId,
    String keyword = '',
  }) {
    if (limit <= 0) return const ImageFavoritePage([], null);
    final conditions = <String>[];
    final parameters = <Object?>[];
    final normalizedKeyword = keyword.trim().toLowerCase();
    final useTitleSearchFts = _canUseTitleSearchFts(normalizedKeyword);
    if (useTitleSearchFts) {
      conditions.add('f.$_titleSearchTable match ?');
      parameters.add(_titleSearchQuery(normalizedKeyword));
      // FTS narrows the candidate set; retain the old contains predicate so
      // tokenization differences cannot change visible search semantics.
      conditions.add('instr(lower(i.title), ?) > 0');
      parameters.add(normalizedKeyword);
    } else if (normalizedKeyword.isNotEmpty) {
      conditions.add('instr(lower(title), ?) > 0');
      parameters.add(normalizedKeyword);
    }
    if (afterRowId != null) {
      conditions.add('i.rowid < ?');
      parameters.add(afterRowId);
    }
    if (newerThanOrEqualRowId != null) {
      // The inclusive bound also catches SQLite reusing the highest rowid
      // after that row was deleted between two refreshes.
      conditions.add('i.rowid >= ?');
      parameters.add(newerThanOrEqualRowId);
    }
    parameters.add(limit + 1);
    late ResultSet rows;
    try {
      rows = _db.select('''
        select i.rowid as image_favorite_rowid, i.*
        from image_favorites i
        ${useTitleSearchFts ? 'join $_titleSearchTable f on f.rowid = i.rowid' : ''}
        ${conditions.isEmpty ? '' : 'where ${conditions.join(' and ')}'}
        order by i.rowid desc
        limit ?;
      ''', parameters);
    } catch (_) {
      if (!useTitleSearchFts) rethrow;
      // A stale or damaged auxiliary index must not make search unusable.
      _titleSearchFtsAvailable = false;
      return getPage(
        limit: limit,
        afterRowId: afterRowId,
        newerThanOrEqualRowId: newerThanOrEqualRowId,
        keyword: normalizedKeyword,
      );
    }
    final hasMore = rows.length > limit;
    final visible = rows.take(limit).toList();
    return ImageFavoritePage(
      visible.map(_fromRow).toList(growable: false),
      hasMore && visible.isNotEmpty
          ? visible.last['image_favorite_rowid'] as int
          : null,
      visible.isEmpty ? null : visible.first['image_favorite_rowid'] as int,
    );
  }

  /// Count all favorites, or only favorites matching a title search.
  static int count({String keyword = ''}) {
    final normalizedKeyword = keyword.trim().toLowerCase();
    final useTitleSearchFts = _canUseTitleSearchFts(normalizedKeyword);
    late ResultSet rows;
    try {
      rows = normalizedKeyword.isEmpty
          ? _db.select('select count(*) as count from image_favorites;')
          : useTitleSearchFts
              ? _db.select('''
                  select count(*) as count
                  from image_favorites i
                  join $_titleSearchTable f on f.rowid = i.rowid
                  where f.$_titleSearchTable match ?
                    and instr(lower(i.title), ?) > 0;
                ''', [
                  _titleSearchQuery(normalizedKeyword),
                  normalizedKeyword,
                ])
              : _db.select('''
                  select count(*) as count from image_favorites
                  where instr(lower(title), ?) > 0;
                ''', [normalizedKeyword]);
    } catch (_) {
      if (!useTitleSearchFts) rethrow;
      _titleSearchFtsAvailable = false;
      return count(keyword: normalizedKeyword);
    }
    return rows.single['count'] as int;
  }

  /// Return the current highest rowid so keyset refreshes can detect rowid
  /// reuse after the table's newest rows have been removed.
  static int? latestRowId() {
    final rows = _db.select('''
      select max(rowid) as latest_rowid from image_favorites;
    ''');
    return rows.single['latest_rowid'] as int?;
  }

  static ImageFavorite _fromRow(Row row) => ImageFavorite(
        row["id"],
        row["cover"],
        row["title"],
        row["ep"],
        row["page"],
        jsonDecode(row["other"]),
      );

  static bool _exists(ImageFavorite favorite) {
    final res = _db.select('''
      select 1 from image_favorites
      where id = ? and ep = ? and page = ?;
    ''', [favorite.id, favorite.ep, favorite.page]);
    return res.isNotEmpty;
  }

  /// Returns keys that still exist using bounded, parameterized batches.
  ///
  /// The image-favorites page keeps already loaded rows so a refresh can
  /// reconcile external deletes. Querying [_exists] once per row makes that
  /// refresh increasingly expensive; batching keeps it to a small number of
  /// round trips without constructing an unbounded SQL parameter list.
  static Set<String> existingKeys(Iterable<ImageFavorite> favorites) {
    final items = favorites.toList(growable: false);
    if (items.isEmpty) return <String>{};

    final result = <String>{};
    const batchSize = 250;
    for (var offset = 0; offset < items.length; offset += batchSize) {
      final end = (offset + batchSize).clamp(0, items.length);
      final batch = items.sublist(offset, end);
      final predicates =
          List.filled(batch.length, '(id = ? and ep = ? and page = ?)');
      final parameters = <Object?>[];
      for (final favorite in batch) {
        parameters
          ..add(favorite.id)
          ..add(favorite.ep)
          ..add(favorite.page);
      }
      final rows = _db.select('''
        select id, ep, page
        from image_favorites
        where ${predicates.join(' or ')};
      ''', parameters);
      result.addAll(rows
          .map((row) => '${row['id']}\u0000${row['ep']}\u0000${row['page']}'));
    }
    return result;
  }

  static Future<void> delete(ImageFavorite favorite) {
    if (DataMaintenance.busy) {
      return DataMaintenance.run<void>(() => delete(favorite));
    }
    return _delete(favorite);
  }

  static Future<void> _delete(ImageFavorite favorite) async {
    _db.execute("""
      delete from image_favorites
      where id = ? and ep = ? and page = ?;
    """, [favorite.id, favorite.ep, favorite.page]);
    final deleted =
        (_db.select('select changes() as count').single['count'] as int) > 0;
    if (!deleted) {
      // Keep the page reconciliation behavior, but do not publish a remote
      // mutation for an already-absent row.
      _scheduleUiRefresh(imagePage: true);
      return;
    }
    DataMaintenance.recordSyncRequest();
    if (!DataMaintenance.syncSuppressed) await Webdav.uploadData();
    _scheduleUiRefresh(imagePage: true);
  }

  static bool exist(String id, int ep, int page) {
    return _exists(ImageFavorite(id, '', '', ep, page, const {}));
  }

  static int get length {
    return count();
  }
}

part of 'history.dart';

enum ImageFavoriteGroupSort { newest, oldest, title, mostImages, leastImages }

class ImageFavoriteGroupQuery {
  const ImageFavoriteGroupQuery({
    this.keyword = '',
    this.sort = ImageFavoriteGroupSort.newest,
    this.minImages,
    this.maxImages,
    this.since,
    this.until,
  });

  final String keyword;
  final ImageFavoriteGroupSort sort;
  final int? minImages;
  final int? maxImages;

  /// Inclusive UTC bounds on each group's latest known collection time.
  final DateTime? since;
  final DateTime? until;

  String get _key => jsonEncode([
        keyword.trim().toLowerCase(),
        sort.name,
        minImages,
        maxImages,
        since?.microsecondsSinceEpoch,
        until?.microsecondsSinceEpoch,
      ]);
}

class ImageFavoriteGroup {
  const ImageFavoriteGroup({
    required this.key,
    required this.representative,
    required this.count,
    required this.latestCollection,
    required this.earliestCollection,
  });

  final String key;
  final ImageFavorite representative;
  final int count;
  final DateTime? latestCollection;
  final DateTime? earliestCollection;

  String get title => representative.title;
  ImageFavoriteIdentity? get identity => representative.identity;
}

class ImageFavoriteGroupCursor {
  const ImageFavoriteGroupCursor._(this._queryKey, this._value, this._key);

  final String _queryKey;
  final Object? _value;
  final String _key;
}

class ImageFavoriteGroupPage {
  const ImageFavoriteGroupPage(this.items, this.nextCursor, this.totalCount);

  final List<ImageFavoriteGroup> items;
  final ImageFavoriteGroupCursor? nextCursor;
  final int totalCount;

  bool get hasMore => nextCursor != null;
}

/// A database snapshot of explicitly selected images, including whole groups.
/// New favorites added while a confirmation is open are outside this snapshot.
class ImageFavoriteRemoval {
  ImageFavoriteRemoval._(this._db, this._token, this.imageCount);

  final Database _db;
  final int _token;
  final int imageCount;
  Future<int>? _deleting;
  int? _result;
  bool _closed = false;

  bool get _current =>
      HistoryManager().isOpen && identical(_db, ImageFavoriteManager._db);

  Future<int> delete() {
    if (_closed) {
      return _result != null
          ? Future.value(_result!)
          : Future.error(StateError('Image selection was released'));
    }
    return _deleting ??= DataMaintenance.run(() async {
      if (!_current || _closed) {
        throw StateError('Image selection is no longer available');
      }
      _result ??= _ImageFavoriteGroups.deleteSelection(_db, _token);
      if (_result! > 0) {
        DataMaintenance.recordSyncRequest();
        if (!DataMaintenance.syncSuppressed) await Webdav.uploadData();
      }
      _closed = true;
      ImageFavoriteManager._scheduleUiRefresh(mePage: true, imagePage: true);
      return _result!;
    }, operationName: 'image-favorite-removal')
        .whenComplete(() => _deleting = null);
  }

  Future<void> release() => DataMaintenance.run(() {
        if (_current) {
          _db.execute(
              'delete from temp.${_ImageFavoriteGroups._selection} '
              'where selection_id = ?;',
              [_token]);
        }
        _closed = true;
      });
}

/// Rebuildable metadata only. The six-column source table stays authoritative.
class _ImageFavoriteGroups {
  static const _index = 'image_favorites_group_index';
  static const _dirty = 'image_favorites_group_dirty';
  static const _state = 'image_favorites_group_state';
  static const _births = 'image_favorites_group_births';
  static const _batchSize = 256;
  static const _maxPageSize = 256;
  static const _selection = 'image_favorites_removal_selection';
  static int _nextSelection = 0;

  static void init(Database db) {
    db.execute('''
      create table if not exists $_index (
        image_rowid integer primary key,
        group_key text not null,
        collected_at integer
      );
      create index if not exists image_favorites_group_key
        on $_index(group_key, image_rowid);
      create table if not exists $_dirty (image_rowid integer primary key);
      create table if not exists $_state (
        id integer primary key check (id = 1), sources text not null
      );
      create table if not exists $_births (
        image_rowid integer primary key, token blob not null
      );
      insert or ignore into $_births
        select rowid, randomblob(16) from image_favorites;
      delete from $_births
        where image_rowid not in (select rowid from image_favorites);
      create trigger if not exists image_favorites_group_birth_ai
      after insert on image_favorites begin
        insert or replace into $_births values (new.rowid, randomblob(16));
      end;
      create trigger if not exists image_favorites_group_birth_ad
      after delete on image_favorites begin
        delete from $_births where image_rowid = old.rowid;
      end;
      create trigger if not exists image_favorites_group_birth_au
      after update on image_favorites
      when old.rowid != new.rowid or old.id != new.id
        or old.ep != new.ep or old.page != new.page
      begin
        delete from $_births where image_rowid in (old.rowid, new.rowid);
        insert into $_births values (new.rowid, randomblob(16));
      end;
      create trigger if not exists image_favorites_group_ai
      after insert on image_favorites begin
        delete from $_index where image_rowid = new.rowid;
        insert or ignore into $_dirty values (new.rowid);
      end;
      create trigger if not exists image_favorites_group_ad
      after delete on image_favorites begin
        delete from $_index where image_rowid = old.rowid;
        delete from $_dirty where image_rowid = old.rowid;
      end;
      create trigger if not exists image_favorites_group_au
      after update on image_favorites begin
        delete from $_index where image_rowid in (old.rowid, new.rowid);
        delete from $_dirty where image_rowid = old.rowid;
        insert or ignore into $_dirty values (new.rowid);
      end;
      insert or ignore into $_dirty
        select rowid from image_favorites
        where rowid not in (select image_rowid from $_index);
      delete from $_index
        where image_rowid not in (select rowid from image_favorites);
    ''');
  }

  static Future<T> _query<T>(T Function(Database db) read) =>
      DataMaintenance.run(() async {
        final db = ImageFavoriteManager._db;
        await _prepare(db);
        return read(db);
      }, operationName: 'image-favorite-groups');

  static Map<String, dynamic> _metadata(Object? raw) {
    try {
      final decoded = jsonDecode(raw as String);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // A damaged legacy metadata value must not hide the saved image.
    }
    return const {};
  }

  static Future<void> _prepare(Database db) async {
    final sources = ImageFavorite._sourceKeys.toList()..sort();
    final signature = jsonEncode([1, sources]);
    final state = db.select('select sources from $_state where id = 1;');
    if (state.isEmpty || state.single['sources'] != signature) {
      db.execute('insert or ignore into $_dirty '
          'select rowid from image_favorites;');
      db.execute('insert or replace into $_state values (1, ?);', [signature]);
    }
    while (true) {
      if (!HistoryManager().isOpen ||
          !identical(db, ImageFavoriteManager._db)) {
        throw StateError('Image favorite database changed during indexing');
      }
      db.execute('savepoint image_favorites_group_batch;');
      var processed = 0;
      try {
        final rows = db.select('''
          select d.image_rowid, i.id, i.ep, i.page, i.other
          from $_dirty d left join image_favorites i on i.rowid = d.image_rowid
          order by d.image_rowid limit ?;
        ''', [_batchSize]);
        processed = rows.length;
        final insert = db.prepare('insert or replace into $_index '
            '(image_rowid, group_key, collected_at) values (?, ?, ?);');
        final remove = db.prepare('delete from $_dirty where image_rowid = ?;');
        try {
          for (final row in rows) {
            final id = row['id'] as String?;
            if (id != null) {
              final other = _metadata(row['other']);
              final identity =
                  ImageFavoriteIdentity.resolve(id, other, sources);
              final key = identity?.key ??
                  ImageFavoriteIdentity.unknownKey(id, row['ep'], row['page']);
              insert.execute([
                row['image_rowid'],
                key,
                imageFavoriteTime(other)?.microsecondsSinceEpoch,
              ]);
            }
            remove.execute([row['image_rowid']]);
          }
        } finally {
          insert.dispose();
          remove.dispose();
        }
        db.execute('release image_favorites_group_batch;');
      } catch (_) {
        db.execute('rollback to image_favorites_group_batch;');
        db.execute('release image_favorites_group_batch;');
        rethrow;
      }
      if (processed < _batchSize) return;
      // Yield between bounded batches while maintenance keeps restore/writes
      // serialized. No SQLite statement or transaction crosses this await.
      await Future<void>.delayed(Duration.zero);
    }
  }

  static ({String sql, List<Object?> parameters}) _groups(
      ImageFavoriteGroupQuery query) {
    final conditions = <String>['matches = 1'];
    final parameters = <Object?>[query.keyword.trim().toLowerCase()];
    if (query.minImages != null) {
      conditions.add('image_count >= ?');
      parameters.add(query.minImages);
    }
    if (query.maxImages != null) {
      conditions.add('image_count <= ?');
      parameters.add(query.maxImages);
    }
    if (query.since != null) {
      conditions.add('latest >= ?');
      parameters.add(query.since!.microsecondsSinceEpoch);
    }
    if (query.until != null) {
      conditions.add('latest <= ?');
      parameters.add(query.until!.microsecondsSinceEpoch);
    }
    return (
      sql: '''
        with grouped as (
          select m.group_key, count(*) as image_count,
            max(i.rowid) as representative_rowid,
            max(m.collected_at) as latest, min(m.collected_at) as earliest,
            max(case when instr(lower(i.title), ?) > 0 then 1 else 0 end)
              as matches
          from $_index m join image_favorites i on i.rowid = m.image_rowid
          group by m.group_key
        ), filtered as (
          select * from grouped where ${conditions.join(' and ')}
        ), counted as (
          select g.*, i.*, pica_lower(i.title) as sort_title,
            count(*) over () as total_groups
          from filtered g
          join image_favorites i on i.rowid = g.representative_rowid
        )
      ''',
      parameters: parameters,
    );
  }

  static Future<ImageFavoriteGroupPage> getPage({
    required ImageFavoriteGroupQuery query,
    required int limit,
    ImageFavoriteGroupCursor? after,
  }) {
    if (after != null && after._queryKey != query._key) {
      throw ArgumentError('Group cursor belongs to another query');
    }
    return _query((db) {
      final groups = _groups(query);
      final size = limit.clamp(0, _maxPageSize);
      final column = switch (query.sort) {
        ImageFavoriteGroupSort.newest => 'latest',
        ImageFavoriteGroupSort.oldest => 'earliest',
        ImageFavoriteGroupSort.title => 'sort_title',
        _ => 'image_count',
      };
      final descending = query.sort == ImageFavoriteGroupSort.newest ||
          query.sort == ImageFavoriteGroupSort.mostImages;
      final parameters = [...groups.parameters];
      var cursor = '';
      if (after != null) {
        if (after._value == null) {
          cursor = 'where $column is null and group_key > ?';
          parameters.add(after._key);
        } else {
          cursor = 'where ($column ${descending ? '<' : '>'} ? or '
              '($column = ? and group_key > ?) or $column is null)';
          parameters.addAll([after._value, after._value, after._key]);
        }
      }
      parameters.add(size + 1);
      final rows = db.select('''
        ${groups.sql}
        select * from counted $cursor
        order by ($column is null), $column ${descending ? 'desc' : 'asc'},
          group_key collate binary asc limit ?;
      ''', parameters);
      final total = rows.isNotEmpty
          ? rows.first['total_groups'] as int
          : db
              .select('${groups.sql} select count(*) from counted;',
                  groups.parameters)
              .single[0] as int;
      final visible = rows.take(size).toList(growable: false);
      DateTime? time(Object? value) => value is int
          ? DateTime.fromMicrosecondsSinceEpoch(value, isUtc: true)
          : null;
      return ImageFavoriteGroupPage(
        visible
            .map((row) => ImageFavoriteGroup(
                  key: row['group_key'],
                  representative: ImageFavorite(
                      row['id'],
                      row['cover'],
                      row['title'],
                      row['ep'],
                      row['page'],
                      _metadata(row['other'])),
                  count: row['image_count'],
                  latestCollection: time(row['latest']),
                  earliestCollection: time(row['earliest']),
                ))
            .toList(growable: false),
        rows.length > size && visible.isNotEmpty
            ? ImageFavoriteGroupCursor._(
                query._key, visible.last[column], visible.last['group_key'])
            : null,
        total,
      );
    });
  }

  static Future<ImageFavoritePage> getImages(String key,
          {required int limit, int? afterRowId}) =>
      _query((db) {
        final size = limit.clamp(0, _maxPageSize);
        if (size == 0) return const ImageFavoritePage([], null);
        final rows = db.select('''
          select i.rowid as image_favorite_rowid, i.*
          from $_index m join image_favorites i on i.rowid = m.image_rowid
          where m.group_key = ? ${afterRowId == null ? '' : 'and i.rowid < ?'}
          order by i.rowid desc limit ?;
        ''', [key, if (afterRowId != null) afterRowId, size + 1]);
        final visible = rows.take(size).toList(growable: false);
        return ImageFavoritePage(
          visible
              .map((row) => ImageFavorite(row['id'], row['cover'], row['title'],
                  row['ep'], row['page'], _metadata(row['other'])))
              .toList(growable: false),
          rows.length > size ? visible.last['image_favorite_rowid'] : null,
          visible.isEmpty ? null : visible.first['image_favorite_rowid'],
        );
      });

  static Future<ImageFavoriteRemoval> prepareRemoval({
    Iterable<String>? groups,
    Iterable<ImageFavorite>? images,
  }) =>
      DataMaintenance.run(() async {
        final db = ImageFavoriteManager._db;
        if (groups != null) await _prepare(db);
        final token = ++_nextSelection;
        db.execute('''
          create temp table if not exists $_selection (
            selection_id integer not null,
            image_rowid integer not null,
            id text not null, ep integer not null, page integer not null,
            birth_token blob not null,
            primary key (selection_id, image_rowid)
          );
          savepoint image_favorites_select;
        ''');
        try {
          if (groups != null) {
            final insert = db.prepare('''
              insert or ignore into temp.$_selection
              select ?, i.rowid, i.id, i.ep, i.page, b.token
              from $_index m join image_favorites i on i.rowid = m.image_rowid
              join $_births b on b.image_rowid = i.rowid
              where m.group_key = ?;
            ''');
            try {
              for (final key in groups.toSet()) {
                insert.execute([token, key]);
              }
            } finally {
              insert.dispose();
            }
          } else if (images != null) {
            final insert = db.prepare('''
              insert or ignore into temp.$_selection
              select ?, i.rowid, i.id, i.ep, i.page, b.token
              from image_favorites i join $_births b on b.image_rowid = i.rowid
              where i.id = ? and i.ep = ? and i.page = ?;
            ''');
            try {
              for (final image in images) {
                insert.execute([token, image.id, image.ep, image.page]);
              }
            } finally {
              insert.dispose();
            }
          }
          final count = db.select(
              'select count(*) from temp.$_selection '
              'where selection_id = ?;',
              [token]).single[0] as int;
          db.execute('release image_favorites_select;');
          return ImageFavoriteRemoval._(db, token, count);
        } catch (_) {
          db.execute('rollback to image_favorites_select;');
          db.execute('release image_favorites_select;');
          rethrow;
        }
      }, operationName: 'image-favorite-selection');

  static int deleteSelection(Database db, int token) {
    db.execute('savepoint image_favorites_remove;');
    try {
      db.execute('''
        delete from image_favorites where rowid in (
          select i.rowid from image_favorites i join temp.$_selection s
            on i.rowid = s.image_rowid and i.id = s.id
              and i.ep = s.ep and i.page = s.page
          join $_births b on b.image_rowid = i.rowid and b.token = s.birth_token
          where s.selection_id = ?
        );
      ''', [token]);
      final removed = db.select('select changes();').single[0] as int;
      db.execute(
          'delete from temp.$_selection where selection_id = ?;', [token]);
      db.execute('release image_favorites_remove;');
      return removed;
    } catch (_) {
      db.execute('rollback to image_favorites_remove;');
      db.execute('release image_favorites_remove;');
      rethrow;
    }
  }
}

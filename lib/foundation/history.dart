import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'source_ids.dart';
import 'package:sqlite3/sqlite3.dart';
import 'image_favorite_metadata.dart';
import 'local_library/library.dart';

export 'image_favorite_metadata.dart';

part "image_favorites.dart";
part "image_favorite_groups.dart";

typedef ReadProgress = ({int page, int total});

abstract mixin class HistoryMixin {
  String get title;

  String? get subTitle;

  String get cover;

  String get target;

  Object? get maxPage => null;

  HistoryType get historyType;
}

final class HistoryType {
  static HistoryType get localFolder => const HistoryType(-1);

  static HistoryType get picacg => const HistoryType(0);

  static HistoryType get ehentai => const HistoryType(1);

  static HistoryType get jmComic => const HistoryType(2);

  static HistoryType get hitomi => const HistoryType(3);

  static HistoryType get htmanga => const HistoryType(4);

  static HistoryType get nhentai => const HistoryType(5);

  final int value;

  String get name {
    final videoKey = sourceKeyForId(value);
    if (videoKey == rule34videoKey) return 'Rule34Video';
    if (videoKey == missavKey) return 'MissAV';
    if (videoKey == hanimeKey) return 'Hanime';
    if (videoKey == jableKey) return 'Jable';
    if (videoKey == iwaraKey) return 'Iwara';
    if (this == localFolder) return '本地漫画';
    if (value >= 0 && value <= 5) {
      return ["picacg", "ehentai", "jm", "hitomi", "htmanga", "nhentai"][value];
    } else {
      return ComicSource.fromIntKey(value)?.name ?? "Unknown";
    }
  }

  const HistoryType(this.value);

  @override
  bool operator ==(Object other) =>
      other is HistoryType && other.value == value;

  @override
  int get hashCode => value.hashCode;

  ComicSource? get comicSource {
    if (this == localFolder) return null;
    if (value >= 0 && value <= 5) {
      return ComicSource.find(name);
    }
    return ComicSource.fromIntKey(value);
  }
}

base class History extends LinkedListEntry<History> {
  HistoryType type;

  DateTime time;

  String title;

  String subtitle;

  String cover;

  /// 标记为0表示没有阅读位置记录
  int ep;

  int page;

  String target;

  Set<int> readEpisode;

  int? maxPage;

  History(this.type, this.time, this.title, this.subtitle, this.cover, this.ep,
      this.page, this.target,
      [this.readEpisode = const <int>{}, this.maxPage]);

  History.fromModel(
      {required HistoryMixin model,
      required this.ep,
      required this.page,
      this.readEpisode = const <int>{},
      DateTime? time})
      : type = model.historyType,
        title = model.title,
        subtitle = model.subTitle ?? '',
        cover = model.cover,
        target = model.target,
        time = time ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        "type": type.value,
        "time": time.millisecondsSinceEpoch,
        "title": title,
        "subtitle": subtitle,
        "cover": cover,
        "ep": ep,
        "page": page,
        "target": target,
        "readEpisode": readEpisode.toList(),
        "max_page": maxPage
      };

  History.fromMap(Map<String, dynamic> map)
      : type = HistoryType(map["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(map["time"]),
        title = map["title"],
        subtitle = map["subtitle"],
        cover = map["cover"],
        ep = map["ep"],
        page = map["page"],
        target = map["target"],
        readEpisode = Set<int>.from(
            (map["readEpisode"] as List<dynamic>?)?.toSet() ?? const <int>{}),
        maxPage = map["max_page"];

  @override
  String toString() {
    return 'NewHistory{type: $type, time: $time, title: $title, subtitle: $subtitle, cover: $cover, ep: $ep, page: $page, target: $target}';
  }

  History.fromRow(Row row)
      : type = HistoryType(row["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(row["time"]),
        title = row["title"],
        subtitle = row["subtitle"],
        cover = row["cover"],
        ep = row["ep"],
        page = row["page"],
        target = row["target"],
        readEpisode = Set<int>.from((row["readEpisode"] as String)
            .split(',')
            .where((element) => element != "")
            .map((e) => int.parse(e))),
        maxPage = row.keys.contains("max_page") ? row["max_page"] : null;

  static Future<History> findOrCreate(
    HistoryMixin model, {
    int ep = 0,
    int page = 0,
  }) async {
    var history = await HistoryManager().find(model.target);
    if (history != null) {
      return history;
    }
    history = History.fromModel(model: model, ep: ep, page: page);
    await HistoryManager().addHistory(history);
    return history;
  }

  static Future<History> createIfNull(
      History? history, HistoryMixin model) async {
    if (history != null) {
      return history;
    }
    history = History.fromModel(model: model, ep: 0, page: 0);
    await HistoryManager().addHistory(history);
    return history;
  }
}

class HistoryManager {
  static HistoryManager? cache;
  static final readingChanges = ValueNotifier<int>(0);
  static int _deferredReadingNotifications = 0;
  static bool _readingNotificationPending = false;

  static void _readingChanged() {
    if (_deferredReadingNotifications > 0) {
      _readingNotificationPending = true;
    } else {
      readingChanges.value++;
    }
  }

  static VoidCallback deferReadingNotifications() {
    _deferredReadingNotifications++;
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      _deferredReadingNotifications--;
      if (_deferredReadingNotifications == 0 && _readingNotificationPending) {
        _readingNotificationPending = false;
        _readingChanged();
      }
    };
  }

  HistoryManager.create();

  factory HistoryManager() =>
      cache == null ? (cache = HistoryManager.create()) : cache!;

  late Database _db;

  bool _isOpen = false;

  /// Whether the backing database is currently available to synchronous
  /// readers and writers.
  bool get isOpen => _isOpen;

  void close() {
    if (_isOpen) {
      _db.dispose();
      _isOpen = false;
      _readingChanged();
    }
    _cachedHistory.clear();
  }

  Future<void> snapshotTo(String path) => DataMaintenance.run(() {
        _db.execute('VACUUM INTO ?;', [path]);
      });

  Future<void> snapshotCategoriesTo(String path,
          {required bool reading,
          required bool browsing,
          required bool images}) =>
      DataMaintenance.run(() {
        _db.execute('ATTACH DATABASE ? AS export_history', [path]);
        try {
          _transaction(() {
            // The empty history table identifies this database on import.
            _db.execute(
                'CREATE TABLE export_history.history AS '
                'SELECT * FROM main.history WHERE ?',
                [reading ? 1 : 0]);
            if (browsing)
              _db.execute('CREATE TABLE export_history.browsing_history AS '
                  'SELECT * FROM main.browsing_history');
            if (images)
              _db.execute('CREATE TABLE export_history.image_favorites AS '
                  'SELECT * FROM main.image_favorites');
          });
        } finally {
          _db.execute('DETACH DATABASE export_history');
        }
      });

  bool _deferWrite(void Function() operation) {
    if (!DataMaintenance.busy) return false;
    DataMaintenance.run(operation).catchError((Object error, StackTrace stack) {
      LogManager.addLog(LogLevel.error, 'HistoryManager', '$error\n$stack');
    });
    return true;
  }

  int get length => _db.select("select count(*) from history;").first[0] as int;

  static const _historyExistenceCacheLimit = 1024;
  final Map<String, bool> _cachedHistory = {};

  Future<void> tryUpdateDb() async {
    var file = File("${App.dataPath}/history_temp.db");
    if (!file.existsSync()) {
      LogManager.addLog(
          LogLevel.info, "HistoryManager.tryUpdateDb", "db file not exist");
      return;
    }
    await _mergeWithReadonlyFallback(() => mergeFrom(file.path));
    _deleteImportedSource(file);
  }

  Future<void> _mergeWithReadonlyFallback(
      Future<void> Function() operation) async {
    try {
      await operation();
    } on SqliteException catch (error) {
      // The source directory may be writable only for the already-open
      // database file. Avoid creating a rollback journal beside it on retry.
      if (error.resultCode != 8) rethrow;
      _db.execute('PRAGMA journal_mode = MEMORY;');
      await operation();
    }
  }

  void _deleteImportedSource(File file) {
    try {
      file.deleteSync();
    } catch (error, stack) {
      // The merge is already committed; cleanup must not turn a successful
      // import into a startup failure. Keep the source for a later retry.
      LogManager.addLog(
          LogLevel.warning,
          'HistoryManager',
          'Failed to remove imported source ${file.path}; retaining it for '
              'retry.\n$error\n$stack');
    }
  }

  /// Merge a validated archive into this connection without modifying its input.
  Future<void> mergeFrom(String sourcePath,
          {bool reading = true,
          bool visits = true,
          bool imageFavorites = true}) =>
      DataMaintenance.run(() {
        final source = sqlite3.open(sourcePath, mode: OpenMode.readOnly);
        try {
          final hasBrowsing = source.select(
            "select 1 from sqlite_master where type = 'table' and name = ?;",
            ['browsing_history'],
          ).isNotEmpty;
          final histories = reading || (visits && !hasBrowsing)
              ? source
                  .select('select * from history;')
                  .map(History.fromRow)
                  .toList()
              : <History>[];
          final browsing = !visits
              ? const <History>[]
              : hasBrowsing
                  ? source
                      .select('select * from browsing_history;')
                      .map(History.fromRow)
                      .toList()
                  : histories;
          final hasImages = source.select(
            "select 1 from sqlite_master where type = 'table' and name = ?;",
            ['image_favorites'],
          ).isNotEmpty;
          final images = imageFavorites && hasImages
              ? source.select('select * from image_favorites;').map((row) {
                  final favorite = ImageFavorite(
                      row['id'],
                      row['cover'],
                      row['title'],
                      row['ep'],
                      row['page'],
                      Map<String, dynamic>.from(jsonDecode(row['other'])));
                  return favorite;
                }).toList()
              : <ImageFavorite>[];
          var imageFavoritesChanged = false;
          _transaction(() {
            if (reading) {
              for (final history in histories) {
                _insertHistory(history, updateTime: false);
              }
            }
            for (final history in browsing) {
              _insertBrowsingHistory(history);
            }
            for (final image in images) {
              _db.execute('''
            insert or ignore into image_favorites
              (id, title, cover, ep, page, other) values (?, ?, ?, ?, ?, ?);
          ''', [
                image.id,
                image.title,
                image.imagePath,
                image.ep,
                image.page,
                jsonEncode(image.otherInfo)
              ]);
              imageFavoritesChanged = imageFavoritesChanged ||
                  ((_db.select('select changes() as count').single['count']
                          as int) >
                      0);
            }
          });
          if (imageFavoritesChanged) {
            ImageFavoriteManager._scheduleUiRefresh(
                mePage: true, imagePage: true);
          }
        } finally {
          source.dispose();
          _cachedHistory.clear();
          if (reading) _readingChanged();
        }
      }, suppressSync: true, operationName: 'history-import');

  void _transaction(void Function() operation) {
    _db.execute('BEGIN IMMEDIATE;');
    try {
      operation();
      _db.execute('COMMIT;');
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  Future<void> init({String? databasePath, bool importLegacy = true}) async {
    close();
    _db = sqlite3.open(databasePath ?? "${App.dataPath}/history.db");
    _isOpen = true;
    _db.createFunction(
      functionName: 'pica_lower',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (arguments) => (arguments.single as String?)?.toLowerCase(),
    );

    _transaction(() {
      _db.execute("""
        create table if not exists history  (
          target text primary key,
          title text,
          subtitle text,
          cover text,
          time int,
          type int,
          ep int,
          page int,
          readEpisode text,
          max_page int
        );
      """);

      // 检查是否有max_page字段, 如果没有则添加
      var res = _db.select("""
      PRAGMA table_info(history);
    """);
      if (res.every((row) => row["name"] != "max_page")) {
        _db.execute("""
        alter table history
        add column max_page int;
      """);
      }

      _db.execute('''
      create index if not exists history_time_target on history(time DESC, target);
    ''');
      _db.execute('''
        create table if not exists browsing_history (
          target text not null,
          title text,
          subtitle text,
          cover text,
          time int,
          type int not null,
          ep int,
          page int,
          readEpisode text,
          max_page int,
          primary key (type, target)
        );
        create index if not exists browsing_time_target_type
          on browsing_history(time DESC, target, type);
      ''');
      for (final sourceKey in videoSourceKeys) {
        final legacy = legacySourceId(sourceKey);
        final stable = sourceIdForKey(sourceKey);
        if (legacy == stable) continue;
        _db.execute(
            'update history set type = ? where type = ?', [stable, legacy]);
        final legacyRows = _db
            .select('select * from browsing_history where type = ?', [legacy]);
        for (final row in legacyRows) {
          final target = row['target'];
          final stableRows = _db.select(
              'select time from browsing_history where type = ? and target = ?',
              [stable, target]);
          if (stableRows.isEmpty) {
            _db.execute(
                'update browsing_history set type = ? where type = ? and target = ?',
                [stable, legacy, target]);
            continue;
          }
          final oldTime = (row['time'] as int?) ?? 0;
          final currentTime = (stableRows.single['time'] as int?) ?? 0;
          if (oldTime > currentTime) {
            _db.execute('''
              update browsing_history set title = ?, subtitle = ?, cover = ?,
                time = ?, ep = ?, page = ?, readEpisode = ?, max_page = ?
              where type = ? and target = ?
            ''', [
              row['title'],
              row['subtitle'],
              row['cover'],
              row['time'],
              row['ep'],
              row['page'],
              row['readEpisode'],
              row['max_page'],
              stable,
              target
            ]);
          }
          _db.execute(
              'delete from browsing_history where type = ? and target = ?',
              [legacy, target]);
        }
      }
      ImageFavoriteManager._init(_db);
      if ((_db.select('PRAGMA user_version;').single[0] as int) < 2) {
        // Existing reading entries are the only known visits before this feature.
        _db.execute('''
          insert or ignore into browsing_history
            (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
          select target, title, subtitle, cover, time, type, 0, 0, '', null from history;
        ''');
        _db.execute('PRAGMA user_version = 2;');
      }
    });

    // 迁移早期版本的数据
    if (importLegacy) {
      var file = File("${App.dataPath}/history.json");
      if (file.existsSync()) {
        await readDataFromJson(jsonDecode(file.readAsStringSync()));
        _deleteImportedSource(file);
      }
    }
    _readingChanged();
  }

  Future<void> readDataFromJson(List<dynamic> json, {bool visits = true}) =>
      DataMaintenance.run(() {
        final histories = json
            .map((h) => History.fromMap(Map<String, dynamic>.from(h as Map)))
            .toList();
        try {
          _transaction(() {
            for (final history in histories) {
              _insertHistory(history, updateTime: false);
              if (visits) _insertBrowsingHistory(history);
            }
          });
        } finally {
          _cachedHistory.clear();
          _readingChanged();
        }
      }, suppressSync: true, operationName: 'history-import');

  Future<void> saveData() async {
    DataMaintenance.recordSyncRequest();
    if (!DataMaintenance.syncSuppressed) await Webdav.uploadData();
  }

  /// add history. if exists, update time.
  ///
  /// This function would be called when user start reading.
  Future<void> addHistory(History newItem) => DataMaintenance.run(() {
        _transaction(() {
          _insertHistory(newItem);
          _insertBrowsingHistory(newItem);
        });
        _rememberHistoryPresence(newItem.target, true);
        _readingChanged();
        return saveData();
      });

  Future<void> addHistoryBatch(Iterable<History> values) =>
      DataMaintenance.run(() {
        final items = values.toList(growable: false);
        if (items.isEmpty) return Future<void>.value();
        _transaction(() {
          for (final item in items) {
            _insertHistory(item, updateTime: false);
            _insertBrowsingHistory(item);
          }
        });
        for (final item in items) {
          _rememberHistoryPresence(item.target, true);
        }
        _readingChanged();
        return saveData();
      }, operationName: 'history-batch-add');

  Future<void> addBrowsingHistory(History history) => DataMaintenance.run(() {
        _insertBrowsingHistory(history);
        _refreshMePage();
        return saveData();
      });

  void _insertBrowsingHistory(History history) {
    _db.execute('''
      insert into browsing_history
        (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
      values (?, ?, ?, ?, ?, ?, 0, 0, '', null)
      on conflict(type, target) do update set
        title = excluded.title, subtitle = excluded.subtitle,
        cover = excluded.cover, time = excluded.time
      where excluded.time >= browsing_history.time;
    ''', [
      history.target,
      history.title,
      history.subtitle,
      history.cover,
      history.time.millisecondsSinceEpoch,
      history.type.value
    ]);
  }

  void _refreshMePage() {
    scheduleMicrotask(() {
      StateController.findOrNull(tag: "me_page")?.update();
    });
  }

  Future<void> clearBrowsingHistory() => DataMaintenance.run(() {
        _db.execute('delete from browsing_history;');
        _refreshMePage();
        return saveData();
      });

  Future<void> removeBrowsingHistory(History history) =>
      DataMaintenance.run(() {
        _db.execute(
            'delete from browsing_history where type = ? and target = ?;',
            [history.type.value, history.target]);
        _refreshMePage();
        return saveData();
      });

  void _insertHistory(History newItem, {bool updateTime = true}) {
    var res = _db.select("""
      select 1 from history
      where target == ?;
    """, [newItem.target]);
    if (res.isEmpty) {
      _db.execute("""
        insert into history (target, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)
        values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """, [
        newItem.target,
        newItem.title,
        newItem.subtitle,
        newItem.cover,
        newItem.time.millisecondsSinceEpoch,
        newItem.type.value,
        newItem.ep,
        newItem.page,
        newItem.readEpisode.join(','),
        newItem.maxPage
      ]);
    } else if (updateTime) {
      _db.execute("""
        update history
        set time = ?
        where target == ?;
      """, [DateTime.now().millisecondsSinceEpoch, newItem.target]);
    }
  }

  ///退出阅读器时调用此函数, 修改阅读位置
  Future<void> saveReadHistory(History history, [bool updateMePage = true]) =>
      DataMaintenance.run(() async {
        final now = DateTime.now();
        _transaction(() {
          _db.execute("""
            update history
            set time = ?, ep = ?, page = ?, readEpisode = ?, max_page = ?
            where target == ?;
          """, [
            now.millisecondsSinceEpoch,
            history.ep,
            history.page,
            history.readEpisode.join(','),
            history.maxPage,
            history.target
          ]);
          _insertBrowsingHistory(History(
            history.type,
            now,
            history.title,
            history.subtitle,
            history.cover,
            0,
            0,
            history.target,
          ));
        });
        _readingChanged();
        if (updateMePage) {
          scheduleMicrotask(() {
            StateController.findOrNull(tag: "me_page")?.update();
          });
        }
        await saveData();
      });

  Future<void> clearHistory() => DataMaintenance.run(() async {
        _deleteReadingHistory();
        _cachedHistory.clear();
        _readingChanged();
        await saveData();
      });

  Future<void> remove(String id) => DataMaintenance.run(() async {
        _deleteReadingHistory(id);
        _rememberHistoryPresence(id, false);
        _readingChanged();
        await saveData();
      });

  void _deleteReadingHistory([String? id]) {
    final local = identical(cache, this) &&
        (id == null || id.startsWith('local-folder:')) &&
        File('${App.dataPath}/local_library.db').existsSync();
    if (local) {
      // Keep numeric history and stable page identities in one transaction.
      _db.execute('ATTACH DATABASE ? AS local_reading',
          [LocalLibrary.instance.index.path]);
    }
    try {
      _transaction(() {
        final parameters = id == null ? <String>[] : [id];
        _db.execute(
            'DELETE FROM main.history${id == null ? '' : ' WHERE target=?'}',
            parameters);
        if (local) {
          _db.execute(
              'DELETE FROM local_reading.reading_positions${id == null ? '' : ' WHERE book=?'}',
              parameters);
        }
      });
    } finally {
      if (local) _db.execute('DETACH DATABASE local_reading');
    }
  }

  Future<History?> find(String target) async {
    return findSync(target);
  }

  void updateCache() {
    // Presence is populated lazily by findSync. Keeping this method as a
    // cache reset preserves its historical API without scanning the table.
    _cachedHistory.clear();
    _readingChanged();
  }

  Map<String, ReadProgress> readProgressFor(
      String sourceKey, Iterable<String> targets) {
    final type = switch (sourceKey) {
      'ehentai' => HistoryType.ehentai,
      'hitomi' => HistoryType.hitomi,
      'nhentai' => HistoryType.nhentai,
      _ => null,
    };
    if (!_isOpen || type == null) return {};
    final ids = targets.where((id) => id.isNotEmpty).toSet().toList();
    final result = <String, ReadProgress>{};
    for (var offset = 0; offset < ids.length; offset += 128) {
      final batch = ids.sublist(offset, (offset + 128).clamp(0, ids.length));
      final rows = _db.select('''
        select target, page, max_page from history
        where type = ? and ep in (0, 1)
          and target in (${List.filled(batch.length, '?').join(',')});
      ''', [type.value, ...batch]);
      for (final row in rows) {
        final page = row['page'];
        final total = row['max_page'];
        if (page is int && total is int && page > 0 && total >= page) {
          result[row['target'] as String] = (page: page, total: total);
        }
      }
    }
    return result;
  }

  void _rememberHistoryPresence(String target, bool exists) {
    _cachedHistory.remove(target);
    _cachedHistory[target] = exists;
    if (_cachedHistory.length > _historyExistenceCacheLimit) {
      _cachedHistory.remove(_cachedHistory.keys.first);
    }
  }

  History? findSync(String target) {
    if (_cachedHistory[target] == false) {
      return null;
    }

    var res = _db.select("""
      select * from history
      where target == ?;
    """, [target]);
    if (res.isEmpty) {
      _rememberHistoryPresence(target, false);
      return null;
    }
    _rememberHistoryPresence(target, true);
    return History.fromRow(res.first);
  }

  List<History> getAll() {
    var res = _db.select("""
      select * from history
      order by time DESC, target ASC;
    """);
    return res.map((element) => History.fromRow(element)).toList();
  }

  static final _videoHistoryTypeIds = {
    for (final key in videoSourceKeys) ...[
      sourceIdForKey(key),
      legacySourceId(key)
    ]
  };

  static (List<String>, List<Object?>) _historyFilters(
      String keyword, bool? video) {
    final conditions = <String>[];
    final parameters = <Object?>[];
    // Treat whitespace-only input as an empty search, matching the other
    // local search paths and avoiding a query that can never match.
    final normalizedKeyword = keyword.trim().toLowerCase();
    if (normalizedKeyword.isNotEmpty) {
      conditions.add(
          '(instr(pica_lower(title), ?) > 0 or instr(pica_lower(subtitle), ?) > 0)');
      parameters.addAll([normalizedKeyword, normalizedKeyword]);
    }
    if (video != null) {
      final ids = _videoHistoryTypeIds;
      conditions.add(
          'type ${video ? 'in' : 'not in'} (${List.filled(ids.length, '?').join(',')})');
      parameters.addAll(ids);
    }
    return (conditions, parameters);
  }

  /// Keyset pagination stays stable when preceding rows are deleted or added.
  List<History> getPage({
    int limit = 60,
    History? after,
    String keyword = '',
    bool browsing = false,
    bool? video,
  }) {
    if (limit <= 0) return [];
    final (conditions, parameters) = _historyFilters(keyword, video);
    if (after != null) {
      conditions.add(browsing
          ? '(time <= ? and (time < ? or target > ? or (target = ? and type > ?)))'
          : '(time <= ? and (time < ? or target > ?))');
      parameters.addAll([
        after.time.millisecondsSinceEpoch,
        after.time.millisecondsSinceEpoch,
        after.target
      ]);
      if (browsing) parameters.addAll([after.target, after.type.value]);
    }
    parameters.add(limit);
    final rows = _db.select('''
      select * from ${browsing ? 'browsing_history' : 'history'}
      ${conditions.isEmpty ? '' : 'where ${conditions.join(' and ')}'}
      order by time DESC, target ASC${browsing ? ', type ASC' : ''} limit ?;
    ''', parameters);
    return rows.map(History.fromRow).toList();
  }

  void vacuum() {
    if (_deferWrite(vacuum)) return;
    _db.execute("""
      vacuum;
    """);
  }

  /// 获取最近一周的阅读数据, 用于生成图表, List中的元素是当天阅读的漫画数量
  List<int> getWeekData(int days) {
    if (days <= 0) return [];
    final now = DateTime.now();
    var res = _db.select("""
      select time from history
      where time > ? and time <= ?
      order by time ASC;
    """, [
      now.subtract(Duration(days: days)).millisecondsSinceEpoch,
      now.millisecondsSinceEpoch
    ]);
    var data = List<int>.filled(days, 0);
    for (var element in res) {
      var time = DateTime.fromMillisecondsSinceEpoch(element["time"] as int);
      final index = now.difference(time).inDays;
      if (index >= 0 && index < days) data[index]++;
    }
    return data.reversed.toList();
  }

  /// 获取最近阅读的漫画
  List<History> getRecent({bool browsing = false}) =>
      getPage(limit: 20, browsing: browsing);

  /// 获取历史记录的数量，可按与 [getPage] 相同的关键词过滤。
  int count({String keyword = '', bool browsing = false, bool? video}) {
    final (conditions, parameters) = _historyFilters(keyword, video);
    final rows = _db.select('''
      select count(*) as total from ${browsing ? 'browsing_history' : 'history'}
      ${conditions.isEmpty ? '' : 'where ${conditions.join(' and ')}'};
    ''', parameters);
    return rows.single['total'] as int;
  }
}

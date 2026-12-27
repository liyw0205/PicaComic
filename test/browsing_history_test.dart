import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:sqlite3/sqlite3.dart';

class _Comic with HistoryMixin {
  _Comic(this.target, {this.type = 0});

  @override
  final String target;
  @override
  String get title => 'Comic';
  final int type;
  @override
  String get cover => 'cover-$title';
  @override
  String get subTitle => 'Author';
  @override
  HistoryType get historyType => HistoryType(type);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HistoryManager store;
  late HistoryManager? previousStore;
  late String previousSync;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-browsing-');
    App.dataPath = root.path;
  });

  setUp(() async {
    previousStore = HistoryManager.cache;
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    store = HistoryManager.create();
    HistoryManager.cache = store;
    await store.init(
        databasePath: '${root.path}/current.db', importLegacy: false);
    await store.clearHistory();
    await store.clearBrowsingHistory();
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    HistoryManager.cache = previousStore;
    appdata.settings[45] = previousSync;
  });

  tearDownAll(() async => root.delete(recursive: true));

  History visit(String target, int millis,
          {int type = 0, String title = 'Comic'}) =>
      History(HistoryType(type), DateTime.fromMillisecondsSinceEpoch(millis),
          title, 'Author', 'cover-$title', 0, 0, target);

  test('browsing does not create reading history or alter existing progress',
      () async {
    final reading = visit('read', 1000)
      ..ep = 3
      ..page = 17
      ..readEpisode = {1, 3}
      ..maxPage = 50;
    await store.addHistory(reading);
    final before = store.findSync('read')!.toMap();
    await store.addBrowsingHistory(visit('read', 2000));
    await store.addBrowsingHistory(visit('unread', 3000));
    expect(store.count(), 1);
    expect(store.findSync('unread'), isNull);
    expect(store.findSync('read')!.toMap(), before);
    expect(store.count(browsing: true), 2);
    expect(store.getRecent(browsing: true).map((h) => h.target),
        ['unread', 'read']);
  });

  test('revisits update metadata and move to front without duplicates',
      () async {
    await store.addBrowsingHistory(visit('first', 1000, title: 'Old'));
    await store.addBrowsingHistory(visit('second', 2000));
    await store.addBrowsingHistory(visit('first', 3000, title: 'New'));
    await store.addBrowsingHistory(visit('first', 500, title: 'Stale'));
    final rows = store.getRecent(browsing: true);
    expect(rows.map((h) => h.target), ['first', 'second']);
    expect(rows.first.title, 'New');
    expect(rows.first.cover, 'cover-New');
    expect(store.count(browsing: true), 2);
  });

  test('pagination and deletion distinguish identical targets across sources',
      () async {
    for (var i = 0; i < 70; i++) {
      for (final type in [0, 1]) {
        await store.addBrowsingHistory(visit('id-$i', 1000, type: type));
      }
    }
    final all = <History>[];
    while (true) {
      final page = store.getPage(
          limit: 11, browsing: true, after: all.isEmpty ? null : all.last);
      if (page.isEmpty) break;
      all.addAll(page);
    }
    expect(all, hasLength(140));
    expect(all.map((h) => (h.type.value, h.target)).toSet(), hasLength(140));
    await store.removeBrowsingHistory(all.first);
    expect(store.count(browsing: true), 139);
    expect(store.getPage(browsing: true, limit: 1).single.target,
        all.first.target);
    expect(store.getRecent(browsing: true), hasLength(20));
    expect(store.getPage(browsing: true, limit: 0), isEmpty);
  });

  test('browse search binds quoted input and normalizes case and whitespace',
      () async {
    await store.addBrowsingHistory(visit("id'", 1000, title: "Quoted' Title"));
    await store.addBrowsingHistory(visit('other', 2000));
    expect(store.getPage(browsing: true, keyword: " QUOTED' ").single.target,
        "id'");
    expect(store.count(browsing: true, keyword: ' AUTHOR '), 2);
    expect(store.count(browsing: true, keyword: "' OR 1=1 --"), 0);
    expect(store.count(browsing: true, keyword: '   '), 2);
  });

  test('video filter separates video sources from comics across pages',
      () async {
    await store.addBrowsingHistory(visit('comic', 1000, title: 'Comic One'));
    await store.addBrowsingHistory(
        visit('video', 2000, type: missavSourceId, title: 'Video One'));
    await store.addBrowsingHistory(visit('legacy-video', 3000,
        type: 'missav'.hashCode, title: 'Video Two'));
    expect(store.count(browsing: true, video: true), 2);
    expect(store.count(browsing: true, video: false), 1);
    expect(store.getPage(browsing: true, video: true).map((h) => h.target),
        ['legacy-video', 'video']);
    expect(store.getPage(browsing: true, video: false).single.target, 'comic');
    final first = store.getPage(browsing: true, video: true, limit: 1).single;
    expect(first.target, 'legacy-video');
    expect(
        store
            .getPage(browsing: true, video: true, limit: 1, after: first)
            .single
            .target,
        'video');
    expect(
        store
            .getPage(browsing: true, video: true, keyword: 'VIDEO')
            .map((h) => h.target),
        ['legacy-video', 'video']);
    expect(
        store
            .getPage(browsing: true, video: false, keyword: 'VIDEO')
            .map((h) => h.target),
        isEmpty);
  });

  test(
      'clearing either list preserves the other and stays cleared after reopen',
      () async {
    await store.addHistory(visit('read', 1000));
    await store.addBrowsingHistory(visit('browse', 2000));
    await store.clearHistory();
    expect(store.count(browsing: true), 2);
    await store.addHistory(visit('read', 1000));
    await store.clearBrowsingHistory();
    await store.init(
        databasePath: '${root.path}/current.db', importLegacy: false);
    expect(store.count(), 1);
    expect(store.count(browsing: true), 0);
  });

  test('direct reading also records visits without opening a detail page',
      () async {
    await store.addHistory(visit('read-direct', 1000));
    expect(store.getRecent(browsing: true).single.target, 'read-direct');
    await store.clearBrowsingHistory();
    await store.saveReadHistory(store.findSync('read-direct')!);
    expect(store.getRecent(browsing: true).single.target, 'read-direct');
  });

  test('old database migrates known visits once without changing reading data',
      () async {
    final path = '${root.path}/legacy.db';
    final db = sqlite3.open(path);
    db.execute('''
      create table history(target text primary key, title text, subtitle text,
        cover text, time int, type int, ep int, page int, readEpisode text);
      insert into history values ('old', 'Old', '', '', 1000, 1, 2, 9, '1,2');
      pragma user_version = 1;
    ''');
    db.dispose();
    await store.init(databasePath: path, importLegacy: false);
    expect(store.findSync('old')!.page, 9);
    expect(store.findSync('old')!.readEpisode, {1, 2});
    expect(store.getRecent(browsing: true).single.target, 'old');
    expect(store.getRecent(browsing: true).single.page, 0);
    await store.clearBrowsingHistory();
    await store.init(databasePath: path, importLegacy: false);
    expect(store.count(browsing: true), 0);
    expect(store.findSync('old')!.page, 9);
  });

  test(
      'snapshot and merge keep visits and choose latest without modifying source',
      () async {
    final source = HistoryManager.create();
    await source.init(
        databasePath: '${root.path}/source.db', importLegacy: false);
    await source.clearBrowsingHistory();
    await source.addBrowsingHistory(visit('merged', 1000, title: 'Older'));
    await source.addBrowsingHistory(visit('new', 4000));
    final snapshot = '${root.path}/snapshot.db';
    await source.snapshotTo(snapshot);
    source.close();
    final before = sha256.convert(await File(snapshot).readAsBytes());
    await store.addBrowsingHistory(visit('merged', 3000, title: 'Latest'));
    await store.mergeFrom(snapshot);
    expect(
        store.getPage(browsing: true).map((h) => h.target), ['new', 'merged']);
    expect(store.getPage(browsing: true).last.title, 'Latest');
    expect(store.count(), 0);
    expect(sha256.convert(await File(snapshot).readAsBytes()), before);
  });

  test(
      'legacy database and JSON imports add known visits without requiring new table',
      () async {
    final path = '${root.path}/old-import.db';
    final db = sqlite3.open(path);
    db.execute('''
      create table history(target text primary key, title text, subtitle text,
        cover text, time int, type int, ep int, page int, readEpisode text, max_page int);
      insert into history values ('imported', 'Old', '', '', 1000, 1, 2, 9, '1,2', 20);
    ''');
    db.dispose();
    await store.mergeFrom(path);
    await store.readDataFromJson([visit('json', 2000).toMap()]);
    expect(store.count(), 2);
    expect(store.count(browsing: true), 2);
    expect(store.findSync('imported')!.page, 9);
  });

  test(
      'successful detail loading records every built-in source and custom source without reading',
      () async {
    for (final type in [0, 1, 2, 3, 4, 5, 999]) {
      final comic = _Comic('same', type: type);
      final logic = ComicPageLogic<_Comic>();
      await logic.get(
          () async => Res(comic), (_) async => false, () => comic.target);
      await DataMaintenance.waitForIdle();
      expect(logic.loading, isFalse);
      expect(logic.history, isNull);
      logic.controller.dispose();
      logic.dispose();
    }
    expect(store.count(browsing: true), 7);
    expect(store.count(), 0);
  });

  test('failed and disposed detail responses do not create visits', () async {
    final logic = ComicPageLogic<_Comic>();
    await logic.get(() async => const Res.error('offline'), (_) async => false,
        () => 'error');
    expect(store.count(browsing: true), 0);
    logic.refresh_();
    final delayed = Completer<Res<_Comic>>();
    final pending =
        logic.get(() => delayed.future, (_) async => false, () => 'late');
    logic.dispose();
    delayed.complete(Res(_Comic('late')));
    await pending;
    await DataMaintenance.waitForIdle();
    expect(store.count(browsing: true), 0);
    logic.controller.dispose();
  });

  test('refresh discards stale response before recording the new detail',
      () async {
    final logic = ComicPageLogic<_Comic>();
    final delayed = Completer<Res<_Comic>>();
    final pending =
        logic.get(() => delayed.future, (_) async => false, () => 'stale');
    logic.refresh_();
    await logic.get(
        () async => Res(_Comic('fresh')), (_) async => false, () => 'fresh');
    delayed.complete(Res(_Comic('stale')));
    await pending;
    await DataMaintenance.waitForIdle();
    expect(store.getRecent(browsing: true).single.target, 'fresh');
    logic.controller.dispose();
    logic.dispose();
  });

  test(
      'browse write failure does not turn a loaded detail into a network error',
      () async {
    final db = sqlite3.open('${root.path}/current.db');
    db.execute('''
      create trigger reject_browse before insert on browsing_history
      begin select raise(abort, 'injected write failure'); end;
    ''');
    final logic = ComicPageLogic<_Comic>();
    try {
      await logic.get(() async => Res(_Comic('failed-save')),
          (_) async => false, () => 'failed-save');
      await DataMaintenance.waitForIdle();
      expect(logic.loading, isFalse);
      expect(logic.message, isNull);
      expect(logic.data!.target, 'failed-save');
      expect(store.count(browsing: true), 0);
    } finally {
      db.execute('drop trigger reject_browse;');
      db.dispose();
      logic.controller.dispose();
      logic.dispose();
    }
  });

  test('reading and visit writes roll back together when either table fails',
      () async {
    await store.addHistory(visit('read-rollback', 1000));
    final before = store.findSync('read-rollback')!.toMap();
    final db = sqlite3.open('${root.path}/current.db');
    db.execute('''
      create trigger reject_browse before insert on browsing_history
      begin select raise(abort, 'injected write failure'); end;
    ''');
    try {
      await expectLater(store.addHistory(visit('new-rollback', 2000)),
          throwsA(isA<SqliteException>()));
      expect(store.findSync('new-rollback'), isNull);
      final reading = store.findSync('read-rollback')!..page = 99;
      await expectLater(
          store.saveReadHistory(reading), throwsA(isA<SqliteException>()));
      expect(store.findSync('read-rollback')!.toMap(), before);
      expect(store.getRecent(browsing: true).single.time.millisecondsSinceEpoch,
          1000);
    } finally {
      db.execute('drop trigger reject_browse;');
      db.dispose();
    }
  });
}

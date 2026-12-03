import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/follow_update_reader.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

class _History extends HistoryManager {
  _History() : super.create();
  @override
  Future<void> saveData() async {}
}

class _Data extends PicacgReadingData {
  _Data(ReadingData original, this.load)
      : super.fromChapters(original.title, original.id, original.eps!) {
    followUpdateIntent = original.followUpdateIntent;
    useDownloadedChapters = false;
  }
  final Future<Res<List<String>>> Function(int) load;
  @override
  Future<Res<List<String>>> loadEp(int ep) => load(ep);
}

const _key = (source: 'picacg', id: 'book');

FollowUpdateSnapshot _snapshot(WorkKey key, List<String> ids) =>
    FollowUpdateSnapshot(
        sourceKey: key.source,
        comicId: key.id,
        title: 'Book',
        cover: '',
        chapters: ids.indexed
            .map((e) => FollowUpdateChapter(
                id: e.$2, title: 'Same title', readerEpisode: e.$1 + 1))
            .toList());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late String path;
  late _Store store;
  late _History history;
  late FollowUpdateScope scope;
  late String token;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('follow-reader-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    store = _Store();
    LocalFavoritesManager.cache = store;
    path = '${temp.path}/favorites';
    await store.init(databasePath: path, importLegacy: false);
    history = _History();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${temp.path}/history', importLegacy: false);
    store.createFolder('works');
    await store.addComic(
        'works',
        FavoriteItem(
            target: _key.id,
            type: FavoriteType.picacg,
            name: 'Book',
            author: '',
            tags: [],
            coverPath: ''),
        null,
        false);
    scope = store.followUpdateScope('works');
    await store.applyFollowUpdateCheck(scope, _key,
        snapshot: _snapshot(_key, ['old']));
    await store.applyFollowUpdateCheck(scope, _key,
        snapshot: _snapshot(_key, ['old', 'new', 'next']));
    token = store.followUpdateRecord(_key)!.notificationToken!;
  });
  tearDown(() async {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic != null) {
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
    }
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = null;
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  Future<Res<FollowUpdateReadSession>> prepare({
    Future<Res<FollowUpdateSnapshot>> Function(WorkKey)? load,
    bool Function()? current,
    String chapter = 'new',
  }) =>
      FollowUpdateReader(
              load: load ??
                  ((key) async => Res(_snapshot(key, ['new', 'old', 'next']))))
          .prepare(
              store: store,
              scope: scope,
              key: _key,
              token: token,
              chapterId: chapter,
              isCurrent: current ?? () => true);

  test(
      'fresh stable chapter IDs remap repeated titles without confirming or changing history',
      () async {
    final result = await prepare();
    expect(result.error, isFalse, reason: result.errorMessage);
    final session = result.data;
    expect(session.episode, 1);
    expect(session.data.eps!.keys, ['new', 'old', 'next']);
    expect(
        session.data.eps!.values, ['Same title', 'Same title', 'Same title']);
    expect(session.data.useDownloadedChapters, isFalse);
    expect(session.data.downloaded, isFalse);
    expect((session.data as PicacgReadingData).stableChapterIds, isTrue);
    expect(session.data.translationContext()['stableChapterIds'], isTrue);
    expect(session.data.translationContext()['useDownloadedChapters'], isFalse);
    expect(history.getAll(), isEmpty);
    expect(store.followUpdateRecord(_key)!.pendingChapterIds, ['new', 'next']);
    await session.prepareHistory();
    expect(history.getAll().single.type, HistoryType.picacg);
    expect(history.getAll().single.ep, 0);
    expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
  });

  for (final failure in ['missing', 'foreign', 'partial', 'gap', 'network']) {
    test('preparing $failure chapters preserves reminders and history',
        () async {
      final before = store.followUpdateRecord(_key)!.toJson();
      final result = await prepare(load: (key) async {
        if (failure == 'network') return const Res.error('fixture network');
        if (failure == 'foreign') {
          return Res(_snapshot((source: 'jm', id: key.id), ['new']));
        }
        if (failure == 'partial') {
          return Res(FollowUpdateSnapshot(
              sourceKey: key.source,
              comicId: key.id,
              title: '',
              cover: '',
              updatedAt: DateTime.utc(2026)));
        }
        if (failure == 'gap') {
          return Res(FollowUpdateSnapshot(
              sourceKey: key.source,
              comicId: key.id,
              title: '',
              cover: '',
              chapters: [
                FollowUpdateChapter(id: 'new', title: '', readerEpisode: 5)
              ]));
        }
        return Res(_snapshot(key, ['old']));
      });
      expect(result.error, isTrue);
      expect(history.getAll(), isEmpty);
      expect(store.followUpdateRecord(_key)!.toJson(), before);
    });
  }

  for (final change in ['closed', 'new-token', 'removed', 'restored']) {
    test('$change during detail load prevents stale navigation', () async {
      final result = Completer<Res<FollowUpdateSnapshot>>();
      var current = true;
      final pending =
          prepare(load: (_) => result.future, current: () => current);
      switch (change) {
        case 'closed':
          current = false;
        case 'new-token':
          await store.applyFollowUpdateCheck(scope, _key,
              snapshot: _snapshot(_key, ['old', 'new', 'next', 'later']));
        case 'removed':
          await store.deleteComicWithTarget(
              'works', 'book', FavoriteType.picacg);
        case 'restored':
          await store.init(databasePath: path, importLegacy: false);
      }
      result.complete(Res(_snapshot(_key, ['old', 'new', 'next'])));
      expect((await pending).error, isTrue);
      expect(history.getAll(), isEmpty);
      expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
    });
  }

  test(
      'JM, HT and custom sources use true chapter keys in their existing readers',
      () async {
    final source = ComicSource.named(
        name: 'Fixture',
        key: 'fixture',
        filePath: 'fixture',
        loadComicPages: (_, chapter) async => Res([chapter!]));
    ComicSource.sources.add(source);
    addTearDown(() => ComicSource.sources.remove(source));
    for (final name in ['jm', 'htmanga', 'fixture']) {
      final key = (source: name, id: 'same');
      final type = switch (name) {
        'jm' => FavoriteType.jm,
        'htmanga' => FavoriteType.htManga,
        _ => FavoriteType(source.intKey),
      };
      await store.addComic(
          'works',
          FavoriteItem(
              target: key.id,
              type: type,
              name: name,
              author: '',
              tags: [],
              coverPath: ''),
          null,
          false);
      final selected = store.followUpdateScope('works');
      await store.applyFollowUpdateCheck(selected, key,
          snapshot: _snapshot(key, ['old']));
      await store.applyFollowUpdateCheck(selected, key,
          snapshot: _snapshot(key, ['old', 'new']));
      final result = await FollowUpdateReader(
              load: (key) async => Res(_snapshot(key, ['new', 'old'])))
          .prepare(
              store: store,
              scope: selected,
              key: key,
              token: store.followUpdateRecord(key)!.notificationToken!,
              chapterId: 'new',
              isCurrent: () => true);
      expect(result.error, isFalse, reason: result.errorMessage);
      final data = result.data.data;
      expect(data.favoriteType.markSource, name);
      expect(data.eps!.keys.first, 'new');
      expect(result.data.episode, 1);
      expect(data.useDownloadedChapters, isFalse);
      if (name == 'fixture') {
        expect((await data.loadEpNetwork(1)).data, ['new']);
        expect(data.translationContext()['customDownloadId'], isNotNull);
      }
      expect(
          await data.followUpdateIntent!.confirm('new', isCurrent: () => true),
          isTrue);
      expect(store.followUpdateRecord(key)!.hasReminder, isFalse);
    }
    expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
  });

  test(
      'history collision rejects another source without changing either record',
      () async {
    await history.addHistory(History(
        HistoryType.jmComic, DateTime(2026), 'JM', '', '', 2, 9, 'book'));
    final before = history.getAll().single.toMap();
    final result = await prepare();
    await expectLater(result.data.prepareHistory(), throwsStateError);
    expect(history.getAll().single.toMap(), before);
    expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
  });

  test('history waiting for maintenance rechecks navigation before writing',
      () async {
    final session = (await prepare()).data;
    final ready = Completer<void>(), release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    var current = true;
    final pending = session.prepareHistory(isCurrent: () => current);
    current = false;
    release.complete();
    await maintenance;
    expect(await pending, isFalse);
    expect(history.getAll(), isEmpty);
    expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump();
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
  }

  for (final outcome in [
    'success',
    'error',
    'empty',
    'stale-load',
    'closed',
    'new-token',
    'maintenance'
  ]) {
    testWidgets(
        'reader $outcome confirms only current successfully loaded chapter',
        (tester) async {
      late FollowUpdateReadSession session;
      await tester.runAsync(() async {
        session = (await prepare()).data;
        await session.prepareHistory();
      });
      final result = Completer<Res<List<String>>>();
      final data = _Data(
          session.data,
          (ep) =>
              ep == 1 ? result.future : Future.value(const Res(['next-page'])));
      final page = ComicReadingPage(data, 1, 1);
      final logic = StateController.find<ComicReadingPageLogic>();
      late Future<void> loading;
      await tester.runAsync(() async {
        loading = page.loadInfo(logic);
      });
      if (outcome == 'stale-load') logic.resetPreloadState();
      await tester.runAsync(() async {
        result.complete(outcome == 'error'
            ? const Res.error('fixture failure')
            : Res(outcome == 'empty' ? <String>[] : ['page']));
        await loading;
      });
      expect(
          store.followUpdateRecord(_key)!.pendingChapterIds, ['new', 'next']);
      if (outcome == 'closed') logic.releaseImageTasks();
      if (outcome == 'new-token') {
        await tester.runAsync(() => store.applyFollowUpdateCheck(scope, _key,
            snapshot: _snapshot(_key, ['old', 'new', 'next', 'later'])));
      }
      Completer<void>? release;
      if (outcome == 'maintenance') {
        release = Completer<void>();
        await tester.runAsync(() async {
          final ready = Completer<void>();
          unawaited(DataMaintenance.run(() async {
            ready.complete();
            await release!.future;
          }));
          await ready.future;
        });
      }
      await tester.runAsync(
          () => tester.pumpWidget(const MaterialApp(home: SizedBox())));
      if (outcome == 'maintenance') {
        logic.resetPreloadState();
        release!.complete();
      }
      await flush(tester);
      final pending = store.followUpdateRecord(_key)!.pendingChapterIds;
      expect(
          pending,
          outcome == 'success'
              ? ['next']
              : outcome == 'new-token'
                  ? ['new', 'next', 'later']
                  : ['new', 'next']);
      expect(store.followUpdateRecord(_key)!.hasReminder, isTrue);
      if (outcome == 'success') {
        await tester.runAsync(() async {
          final controller = logic.pageController;
          logic.jumpToChapter(3);
          controller.dispose();
          await page.loadInfo(logic);
        });
        expect(logic.order, 3);
        expect(logic.urls, ['next-page']);
        tester.binding.scheduleFrame();
        await tester.runAsync(() => tester.pump());
        await flush(tester);
        expect(store.followUpdateRecord(_key)!.hasReminder, isFalse);
      }
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  test('reading intent does not confirm old chapters or cross-source keys',
      () async {
    final session = (await prepare()).data;
    expect(
        await session.data.followUpdateIntent!
            .confirm('old', isCurrent: () => true),
        isFalse);
    expect(
        await session.data.followUpdateIntent!
            .confirm('new', isCurrent: () => false),
        isFalse);
    final db = sqlite3.open('$path.marks');
    db.execute("CREATE TRIGGER fail_read BEFORE UPDATE ON follow_updates BEGIN "
        "SELECT RAISE(ABORT, 'fixture'); END;");
    db.dispose();
    await expectLater(
        session.data.followUpdateIntent!.confirm('new', isCurrent: () => true),
        throwsA(isA<SqliteException>()));
    expect(store.followUpdateRecord(_key)!.pendingChapterIds, ['new', 'next']);
  });
}

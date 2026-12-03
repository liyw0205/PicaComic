import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/checker.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

WorkKey _key(int i) => (source: 'picacg', id: '$i');
FollowUpdateSnapshot _snapshot(WorkKey key, [int count = 1]) =>
    FollowUpdateSnapshot(
        sourceKey: key.source,
        comicId: key.id,
        title: key.id,
        cover: '',
        chapters: List.generate(
            count,
            (i) => FollowUpdateChapter(
                id: 'ep-$i', title: '$i', readerEpisode: i + 1)));

class _Request {
  _Request(this.key);
  final WorkKey key;
  final result = Completer<Res<FollowUpdateSnapshot>>();
  void complete([int count = 1]) => result.complete(Res(_snapshot(key, count)));
}

class _Loader {
  final requests = <_Request>[];
  int active = 0;
  int peak = 0;
  Future<Res<FollowUpdateSnapshot>> call(WorkKey key) {
    final request = _Request(key);
    requests.add(request);
    active++;
    if (active > peak) peak = active;
    return request.result.future.whenComplete(() => active--);
  }

  void completeAll() {
    for (final request in requests) {
      if (!request.result.isCompleted) request.complete();
    }
  }
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Expected asynchronous state was not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late _Store store;
  late _Loader loader;
  late FollowUpdateChecker checker;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('follow-checker-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    store = _Store();
    await store.init(
        databasePath: '${temp.path}/local.db', importLegacy: false);
    store.createFolder('works');
    for (var i = 0; i < 5; i++) {
      await store.addComic(
          'works',
          FavoriteItem(
              target: '$i',
              type: FavoriteType.picacg,
              name: '$i',
              author: '',
              tags: [],
              coverPath: ''),
          i,
          false);
    }
    loader = _Loader();
    checker = FollowUpdateChecker(store: () => store, load: loader.call);
  });
  tearDown(() async {
    checker.dispose();
    loader.completeAll();
    await _until(() => checker.inFlight == 0);
    await DataMaintenance.waitForIdle();
    store.close();
    await temp.delete(recursive: true);
  });

  test('bounded checks persist every work and report real progress', () async {
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    expect(checker.running, isTrue);
    expect(checker.total, 5);
    expect(checker.completed, 0);
    loader.requests[0].complete();
    await _until(() => loader.requests.length == 3);
    expect(checker.completed, 1);
    loader.requests[1].complete();
    await _until(() => loader.requests.length == 4);
    loader.requests[2].complete();
    await _until(() => loader.requests.length == 5);
    loader.completeAll();
    await done;
    expect(checker.completed, 5);
    expect(checker.running, isFalse);
    expect(checker.errors, isEmpty);
    expect(loader.peak, 2);
    for (var i = 0; i < 5; i++) {
      expect(store.followUpdateRecord(_key(i))!.hasReminder, isFalse);
    }
  });

  test('cancel and restart retain old network slots until their futures settle',
      () async {
    final first = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    checker.cancel();
    await first;
    expect(checker.cancelled, isTrue);
    expect(checker.inFlight, 2);
    final second = checker.checkFolder('works', only: [_key(4)]);
    await _until(() => checker.total == 1);
    expect(loader.requests.length, 2);
    loader.requests[0].complete();
    await _until(() => loader.requests.length == 3);
    expect(store.followUpdateRecord(_key(0)), isNull);
    expect(loader.active, 2);
    loader.requests[2].complete();
    await second;
    expect(checker.completed, 1);
    expect(store.followUpdateRecord(_key(4)), isNotNull);
    loader.requests[1].complete();
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdateRecord(_key(1)), isNull);
    expect(loader.peak, 2);
    expect(checker.completed, 1);
  });

  test('one source failure does not block others or automatically retry',
      () async {
    checker.dispose();
    final calls = <WorkKey>[];
    checker = FollowUpdateChecker(
        store: () => store,
        load: (key) async {
          calls.add(key);
          if (key == _key(1)) return const Res.error('登录已失效');
          if (key == _key(2)) throw const FormatException('fixture');
          if (key == _key(3)) {
            return Res(FollowUpdateSnapshot(
                sourceKey: key.source, comicId: key.id, title: '', cover: ''));
          }
          return Res(_snapshot(key));
        });
    await checker.checkFolder('works');
    expect(checker.completed, 5);
    expect(calls.length, 5);
    expect(calls.toSet().length, 5);
    expect(checker.errors.keys.toSet(), {_key(1), _key(2), _key(3)});
    expect(store.followUpdateRecord(_key(1))!.checkedAt, isNull);
    expect(
        store.followUpdateRecord(_key(2))!.problem, isNot(contains('fixture')));
    expect(store.followUpdateRecord(_key(3))!.unavailable, isTrue);
    expect(store.followUpdateRecord(_key(4))!.checkedAt, isNotNull);
  });

  test('removing and readding a work invalidates active and queued results',
      () async {
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    await store.deleteComicWithTarget('works', '0', FavoriteType.picacg);
    await store.addComic(
        'works',
        FavoriteItem(
            target: '0',
            type: FavoriteType.picacg,
            name: '0',
            author: '',
            tags: [],
            coverPath: ''),
        0,
        false);
    loader.completeAll();
    await done;
    await _until(() => checker.inFlight == 0);
    expect(checker.cancelled, isTrue);
    expect(loader.requests.length, 2);
    expect(store.followUpdateRecord(_key(0)), isNull);
    expect(store.followUpdateRecord(_key(1)), isNull);
  });

  test('switching folders discards old results and shares stored baselines',
      () async {
    store.createFolder('second');
    final same = store.getAllComics('works').first;
    await store.addComic('second', same, 0, false);
    final first = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    final second = checker.checkFolder('second');
    await first;
    loader.requests[0].complete();
    await _until(() => loader.requests.length == 3);
    loader.requests[2].complete();
    await second;
    expect(checker.folder, 'second');
    final shared = store.followUpdateRecord(_key(0))!.toJson();
    loader.requests[1].complete();
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdateRecord(_key(0))!.toJson(), shared);
    expect(store.followUpdateRecord(_key(1)), isNull);
    final again = checker.checkFolder('works', only: [_key(0)]);
    await _until(() => loader.requests.length == 4);
    loader.requests[3].complete(2);
    await again;
    expect(store.followUpdateRecord(_key(0))!.pendingChapterIds, ['ep-1']);
  });

  test('restore cancels checks, prevents starts and does not silently restart',
      () async {
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    final resume = checker.pauseForRestore();
    final nested = checker.pauseForRestore();
    await done;
    expect(checker.pausedForRestore, isTrue);
    await expectLater(checker.checkFolder('works'), throwsStateError);
    loader.completeAll();
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdateRecord(_key(0)), isNull);
    nested();
    nested();
    expect(checker.pausedForRestore, isTrue);
    resume();
    resume();
    expect(checker.pausedForRestore, isFalse);
    expect(loader.requests.length, 2);
    final retry = checker.checkFolder('works', only: [_key(0)]);
    await _until(() => loader.requests.length == 3);
    loader.requests.last.complete();
    await retry;
    expect(store.followUpdateRecord(_key(0)), isNotNull);
  });

  test(
      'queued startup waits for maintenance and can be cancelled before any request',
      () async {
    final ready = Completer<void>();
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    final done = checker.checkFolder('works');
    expect(loader.requests, isEmpty);
    checker.cancel();
    release.complete();
    await maintenance;
    await done;
    expect(loader.requests, isEmpty);
  });

  test(
      'storage failure reports retryable errors without replacing successful baseline',
      () async {
    final initial = checker.checkFolder('works', only: [_key(0)]);
    await _until(() => loader.requests.length == 1);
    loader.requests[0].complete();
    await initial;
    final baseline = store.followUpdateRecord(_key(0))!.toJson();
    final db = sqlite3.open('${temp.path}/local.db.marks');
    db.execute(
        "CREATE TRIGGER fail_write BEFORE UPDATE ON follow_updates BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
    try {
      final failing = checker.checkFolder('works', only: [_key(0)]);
      await _until(() => loader.requests.length == 2);
      loader.requests[1].complete(2);
      await failing;
      expect(checker.completed, 1);
      expect(checker.errors[_key(0)], contains('保存失败'));
      expect(store.followUpdateRecord(_key(0))!.toJson(), baseline);
      expect(loader.requests.length, 2);
      db.execute('DROP TRIGGER fail_write');
      final retry = checker.checkFolder('works', only: [_key(0)]);
      await _until(() => loader.requests.length == 3);
      loader.requests[2].complete(2);
      await retry;
      expect(checker.errors, isEmpty);
      expect(store.followUpdateRecord(_key(0))!.pendingChapterIds, ['ep-1']);
    } finally {
      db.dispose();
    }
  });

  test(
      'network completion waits for maintenance and cancellation prevents queued writes',
      () async {
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    final ready = Completer<void>();
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    loader.requests[0].complete();
    await _until(() => loader.active == 1);
    expect(checker.inFlight, 2);
    expect(loader.requests.length, 2);
    checker.cancel();
    release.complete();
    await maintenance;
    await done;
    loader.completeAll();
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdateRecord(_key(0)), isNull);
    expect(loader.requests.length, 2);
  });

  test(
      'reopening the database rejects all results from the previous connection',
      () async {
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    await store.init(
        databasePath: '${temp.path}/local.db', importLegacy: false);
    loader.completeAll();
    await done;
    await _until(() => checker.inFlight == 0);
    expect(checker.cancelled, isTrue);
    expect(loader.requests.length, 2);
    expect(store.followUpdateRecord(_key(0)), isNull);
    expect(store.followUpdateRecord(_key(1)), isNull);
  });

  test(
      'automatic checks are opt in, deduplicate lifecycle triggers and persist interval',
      () async {
    final at = DateTime.utc(2026, 12, 3);
    await checker.checkAutomatically(now: at);
    expect(loader.requests, isEmpty);
    await store.configureFollowUpdates(
        folder: 'works', automatic: true, intervalHours: 3);
    final first = checker.checkAutomatically(now: at);
    final duplicate = checker.checkAutomatically(now: at);
    await _until(() => loader.requests.length == 2);
    expect(loader.requests.length, 2);
    checker.cancel();
    loader.completeAll();
    await Future.wait([first, duplicate]);
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdatePreferences.lastAutomaticAt, at);
    await store.init(
        databasePath: '${temp.path}/local.db', importLegacy: false);
    await checker.checkAutomatically(now: at.add(const Duration(hours: 2)));
    expect(loader.requests.length, 2);
    final next =
        checker.checkAutomatically(now: at.add(const Duration(hours: 3)));
    await _until(() => loader.requests.length == 4);
    checker.cancel();
    loader.completeAll();
    await next;
    expect(store.followUpdatePreferences.lastAutomaticAt,
        at.add(const Duration(hours: 3)));
  });

  test(
      'automatic check respects restore and claim failure cannot start network',
      () async {
    await store.configureFollowUpdates(
        folder: 'works', automatic: true, intervalHours: 3);
    final at = DateTime.utc(2026, 12, 3);
    final resume = checker.pauseForRestore();
    await checker.checkAutomatically(now: at);
    expect(loader.requests, isEmpty);
    expect(store.followUpdatePreferences.lastAutomaticAt, isNull);
    resume();
    final db = sqlite3.open('${temp.path}/local.db.marks');
    try {
      db.execute(
          "CREATE TRIGGER fail_claim BEFORE UPDATE ON follow_settings BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
      await checker.checkAutomatically(now: at);
      expect(loader.requests, isEmpty);
      expect(store.followUpdatePreferences.lastAutomaticAt, isNull);
      db.execute('DROP TRIGGER fail_claim');
      final retry = checker.checkAutomatically(now: at);
      await _until(() => loader.requests.length == 2);
      checker.cancel();
      loader.completeAll();
      await retry;
    } finally {
      db.dispose();
    }
  });

  test('empty selection finishes and disposed checkers ignore late responses',
      () async {
    await checker.checkFolder('works', only: []);
    expect(checker.total, 0);
    expect(checker.running, isFalse);
    final done = checker.checkFolder('works');
    await _until(() => loader.requests.length == 2);
    checker.dispose();
    await done;
    loader.completeAll();
    await _until(() => checker.inFlight == 0);
    expect(store.followUpdateRecord(_key(0)), isNull);
    await expectLater(checker.checkFolder('works'), throwsStateError);
  });
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/checker.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/follow_updates_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/follow_update_reader.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  int reads = 0;

  @override
  List<FavoriteItem> getAllComics(String folder) {
    reads++;
    return super.getAllComics(folder);
  }

  @override
  Future<void> saveData() async {}
}

class _History extends HistoryManager {
  _History() : super.create();
  @override
  Future<void> saveData() async {}
}

class _ReadingData extends PicacgReadingData {
  _ReadingData(ReadingData original, this.result)
      : super.fromChapters(original.title, original.id, original.eps!) {
    followUpdateIntent = original.followUpdateIntent;
    useDownloadedChapters = false;
  }
  final Future<Res<List<String>>> result;
  @override
  Future<Res<List<String>>> loadEp(int ep) => result;
}

const _pica = (source: 'picacg', id: '42');
const _jm = (source: 'jm', id: '42');

FavoriteItem _item(WorkKey key, [String? title]) => FavoriteItem(
    target: key.id,
    type: key.source == 'jm' ? FavoriteType.jm : FavoriteType.picacg,
    name: title ?? '${key.source}-${key.id}',
    author: '',
    tags: [],
    coverPath: '');

FollowUpdateSnapshot _snapshot(WorkKey key, [int count = 1]) =>
    FollowUpdateSnapshot(
        sourceKey: key.source,
        comicId: key.id,
        title: key.id,
        cover: '',
        chapters: List.generate(
            count,
            (i) => FollowUpdateChapter(
                id: 'ep-$i', title: '第 ${i + 1} 章', readerEpisode: i + 1)));

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await Future<void>.delayed(Duration.zero);
    }
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _choose(WidgetTester tester, String control, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(control)));
  await _tap(tester, find.byKey(ValueKey(control)));
  await tester.pump(const Duration(milliseconds: 300));
  await _tap(tester, find.text(text).last);
  await _flush(tester);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.runAsync(() => tester.tap(target));
  await tester.pump();
}

IconButton _icon(WidgetTester tester, String tooltip) =>
    tester.widget<IconButton>(find.ancestor(
        of: find.byTooltip(tooltip), matching: find.byType(IconButton)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory temp;
  late String path;
  late _Store store;
  late _History history;
  late FollowUpdateChecker checker;
  late Future<Res<FollowUpdateSnapshot>> Function(WorkKey) load;
  late List<WorkKey> requests;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('follow-page-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    path = '${temp.path}/favorites.db';
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(databasePath: path, importLegacy: false);
    history = _History();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${temp.path}/history', importLegacy: false);
    requests = [];
    load = (key) async => Res(_snapshot(key));
    checker = FollowUpdateChecker(
        store: () => store,
        load: (key) {
          requests.add(key);
          return load(key);
        });
  });
  tearDown(() async {
    checker.dispose();
    await DataMaintenance.waitForIdle();
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic != null) {
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
    }
    history.close();
    HistoryManager.cache = null;
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  Future<void> prepare({bool second = false, int chapters = 0}) async {
    store.createFolder('works');
    store.createFolder('other');
    await store.addComic('works', _item(_pica), null, false);
    if (second) await store.addComic('works', _item(_jm), null, false);
    await store.configureFollowUpdates(
        folder: 'works', automatic: false, intervalHours: 24);
    if (chapters > 0) {
      await store.applyFollowUpdateCheck(
          store.followUpdateScope('works'), _pica,
          snapshot: _snapshot(_pica));
      await store.applyFollowUpdateCheck(
          store.followUpdateScope('works'), _pica,
          snapshot: _snapshot(_pica, chapters));
    }
  }

  Future<void> showPage(WidgetTester tester,
      {void Function(WorkKey, FavoriteItem)? detail,
      FollowUpdateReader? reader,
      Future<void> Function(FollowUpdateReadSession)? openReader,
      double textScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: FollowUpdatesPage(
            store: store,
            checker: checker,
            openDetail: detail,
            reader: reader,
            openReader: openReader)));
    await tester.pump();
  }

  void sql(String statement) {
    final db = sqlite3.open('$path.marks');
    try {
      db.execute(statement);
    } finally {
      db.dispose();
    }
  }

  Future<void> chooseChapter(WidgetTester tester) async {
    await _tap(tester, find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('阅读新增章节'));
    await tester.pumpAndSettle();
  }

  testWidgets('canceling chapter selection does not load or create history',
      (tester) async {
    await tester.runAsync(() => prepare(chapters: 3));
    var reads = 0;
    await showPage(tester,
        reader: FollowUpdateReader(load: (key) async {
          reads++;
          return Res(_snapshot(key, 3));
        }),
        openReader: (_) async => fail('must not open'));
    await chooseChapter(tester);
    expect(
        find.byKey(const ValueKey(('follow-chapter', 'ep-1'))), findsOneWidget);
    expect(
        find.byKey(const ValueKey(('follow-chapter', 'ep-2'))), findsOneWidget);
    await _tap(tester, find.text('取消'));
    await _flush(tester);
    expect(reads, 0);
    expect(history.getAll(), isEmpty);
    expect(
        store.followUpdateRecord(_pica)!.pendingChapterIds, ['ep-1', 'ep-2']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chapter selection reaches reader and confirms only loaded ID',
      (tester) async {
    await tester.runAsync(() => prepare(chapters: 3));
    final content = Completer<Res<List<String>>>();
    FollowUpdateReadSession? opened;
    ComicReadingPage? page;
    Future<void>? loading;
    await showPage(tester,
        reader: FollowUpdateReader(
            load: (key) async => Res(FollowUpdateSnapshot(
                sourceKey: key.source,
                comicId: key.id,
                title: 'Book',
                cover: '',
                chapters: ['ep-2', 'ep-0', 'ep-1']
                    .indexed
                    .map((e) => FollowUpdateChapter(
                        id: e.$2, title: '同名章节', readerEpisode: e.$1 + 1))
                    .toList()))), openReader: (session) async {
      opened = session;
      page = ComicReadingPage(
          _ReadingData(session.data, content.future), 1, session.episode);
      loading = page!.loadInfo(StateController.find<ComicReadingPageLogic>());
    });
    await chooseChapter(tester);
    await _tap(tester, find.byKey(const ValueKey(('follow-chapter', 'ep-2'))));
    await _flush(tester);
    expect(opened, isNotNull);
    expect(opened!.episode, 1);
    expect(opened!.data.eps!.keys.first, 'ep-2');
    expect(history.getAll().single.page, 0);
    expect(
        store.followUpdateRecord(_pica)!.pendingChapterIds, ['ep-1', 'ep-2']);
    await tester.runAsync(() async {
      content.complete(const Res(['page']));
      await loading;
    });
    tester.binding.scheduleFrame();
    await tester.runAsync(() => tester.pump());
    await _flush(tester);
    expect(store.followUpdateRecord(_pica)!.pendingChapterIds, ['ep-1']);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
    expect(store.readingMark(_pica).isEmpty, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  for (final outcome in ['missing', 'error', 'covered']) {
    testWidgets('chapter $outcome does not navigate or clear reminder',
        (tester) async {
      await tester.runAsync(() => prepare(chapters: 2));
      final result = Completer<Res<FollowUpdateSnapshot>>();
      var opened = false;
      await showPage(tester,
          reader: FollowUpdateReader(load: (_) => result.future),
          openReader: (_) async => opened = true);
      await chooseChapter(tester);
      await _tap(
          tester, find.byKey(const ValueKey(('follow-chapter', 'ep-1'))));
      await _flush(tester);
      if (outcome == 'covered') {
        final context = tester.element(find.byType(FollowUpdatesPage));
        unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('other')))));
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() async => result.complete(outcome == 'error'
          ? const Res.error('fixture failure')
          : Res(_snapshot(_pica, outcome == 'missing' ? 1 : 2))));
      await _flush(tester);
      expect(opened, isFalse);
      expect(history.getAll(), isEmpty);
      expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('empty folders and new folders refresh without starting requests',
      (tester) async {
    await showPage(tester);
    expect(find.text('暂无本地收藏夹'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull);
    expect(_icon(tester, '检查更新').onPressed, isNull);
    await tester.runAsync(() async => store.createFolder('new'));
    await _flush(tester);
    await _choose(tester, 'follow-folder', 'new');
    expect(store.followUpdatePreferences.folder, 'new');
    expect(find.text('收藏夹暂无作品'), findsOneWidget);
    expect(requests, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'selection, automatic settings and validated interval survive reopening',
      (tester) async {
    await tester.runAsync(() => prepare());
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await showPage(tester, textScale: 1.8);
    await _tap(tester, find.byType(SwitchListTile));
    await _flush(tester);
    expect(store.followUpdatePreferences.automatic, isTrue);
    await _tap(tester, find.text('检查间隔'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '0');
    await _tap(tester, find.text('保存'));
    await tester.pump();
    expect(find.text('请输入 1 至 168 小时'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '7');
    await _tap(tester, find.text('保存'));
    await _flush(tester);
    expect(store.followUpdatePreferences.intervalHours, 7);
    expect(requests, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester
        .runAsync(() => store.init(databasePath: path, importLegacy: false));
    await showPage(tester);
    expect(find.text('7 小时'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);
    await _choose(tester, 'follow-folder', 'other');
    expect(store.followUpdatePreferences.folder, 'other');
    expect(find.text('收藏夹暂无作品'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'manual checks show progress, preserve reminders on errors and retry only failures',
      (tester) async {
    await tester.runAsync(() => prepare(second: true, chapters: 2));
    final results = <WorkKey, Completer<Res<FollowUpdateSnapshot>>>{};
    load = (key) => (results[key] = Completer()).future;
    await showPage(tester);
    await _tap(tester, find.byTooltip('检查更新'));
    await _flush(tester);
    expect(requests.toSet(), {_pica, _jm});
    expect(find.textContaining('(0/2)'), findsOneWidget);
    results[_pica]!.complete(const Res.error('fixture timeout'));
    results[_jm]!.complete(Res(_snapshot(_jm)));
    await _flush(tester);
    expect(find.textContaining('(2/2)'), findsOneWidget);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
    await _choose(tester, 'follow-filter', '错误 (1)');
    expect(find.text('picacg-42'), findsOneWidget);
    expect(find.text('jm-42'), findsNothing);
    expect(find.textContaining('fixture timeout'), findsOneWidget);
    load = (key) async => Res(_snapshot(key, 2));
    await _tap(tester, find.byTooltip('重试失败项'));
    await _flush(tester);
    expect(requests, [_pica, _jm, _pica]);
    expect(find.text('暂无匹配的记录'), findsOneWidget);
    await _choose(tester, 'follow-filter', '提醒 (1)');
    expect(find.text('picacg-42'), findsOneWidget);
    expect(store.followUpdateRecord(_pica)!.pendingChapterIds, ['ep-1']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'stop and changing folders discard late results and preserve selected folder',
      (tester) async {
    await tester.runAsync(() => prepare(second: true));
    final results = <Completer<Res<FollowUpdateSnapshot>>>[];
    load = (key) {
      final result = Completer<Res<FollowUpdateSnapshot>>();
      results.add(result);
      return result.future;
    };
    await showPage(tester);
    await _tap(tester, find.byTooltip('检查更新'));
    await _flush(tester);
    expect(requests.length, 2);
    await _tap(tester, find.byTooltip('停止检查'));
    await _flush(tester);
    expect(checker.running, isFalse);
    expect(checker.inFlight, 2);
    await _choose(tester, 'follow-folder', 'other');
    for (var i = 0; i < results.length; i++) {
      results[i].complete(Res(_snapshot(requests[i])));
    }
    await _flush(tester);
    expect(store.followUpdatePreferences.folder, 'other');
    expect(store.followUpdateRecord(_pica), isNull);
    expect(store.followUpdateRecord(_jm), isNull);
    expect(checker.inFlight, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'opening details never confirms and stale confirmation cannot clear newer reminders',
      (tester) async {
    await tester.runAsync(() => prepare(chapters: 2));
    final opened = <WorkKey>[];
    await showPage(tester, detail: (key, _) => opened.add(key));
    await _tap(tester, find.text('picacg-42'));
    expect(opened, [_pica]);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
    await _tap(tester, find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('确认提醒'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => store.applyFollowUpdateCheck(
        store.followUpdateScope('works'), _pica,
        snapshot: _snapshot(_pica, 3)));
    await tester.pump();
    await _tap(tester, find.text('确认'));
    await _flush(tester);
    expect(
        store.followUpdateRecord(_pica)!.pendingChapterIds, ['ep-1', 'ep-2']);
    expect(find.text('提醒已变化，请查看当前记录'), findsOneWidget);
    await _tap(tester, find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('确认提醒'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('确认'));
    await _flush(tester);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isFalse);
    expect(store.readingMark(_pica).isEmpty, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'failed saves retain settings and failed confirmation retains reminder',
      (tester) async {
    await tester.runAsync(() => prepare(chapters: 2));
    await showPage(tester);
    sql("CREATE TRIGGER fail_setting BEFORE INSERT ON follow_settings BEGIN "
        "SELECT RAISE(ABORT, 'fixture'); END;");
    await _tap(tester, find.byType(SwitchListTile));
    await _flush(tester);
    expect(store.followUpdatePreferences.automatic, isFalse);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(find.text('追更设置保存失败，已保留原设置'), findsOneWidget);
    sql('DROP TRIGGER fail_setting');
    sql("CREATE TRIGGER fail_confirm BEFORE UPDATE ON follow_updates BEGIN "
        "SELECT RAISE(ABORT, 'fixture'); END;");
    await _tap(tester, find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('确认提醒'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('确认'));
    await _flush(tester);
    expect(store.followUpdateRecord(_pica)!.hasReminder, isTrue);
    expect(find.text('确认保存失败，原提醒已保留'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'home count follows selected membership and shares confirmation across folders',
      (tester) async {
    await tester.runAsync(() async {
      await prepare(chapters: 3);
      await store.addComic('other', _item(_pica), null, false);
      await store.addComic('other', _item(_jm), null, false);
      await store.applyFollowUpdateCheck(store.followUpdateScope('other'), _jm,
          snapshot: _snapshot(_jm));
      await store.applyFollowUpdateCheck(store.followUpdateScope('other'), _jm,
          snapshot: _snapshot(_jm, 2));
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: FollowUpdatesTile(store: store, onTap: () {}))));
    expect(find.text('收藏追更 (1)'), findsOneWidget);
    final reads = store.reads;
    await tester.pump();
    await tester.pump();
    expect(store.reads, reads);
    await tester.runAsync(() => store.configureFollowUpdates(
        folder: 'other', automatic: false, intervalHours: 24));
    await _flush(tester);
    expect(find.text('收藏追更 (2)'), findsOneWidget);
    await tester.runAsync(
        () => store.deleteComicWithTarget('other', '42', FavoriteType.jm));
    await _flush(tester);
    expect(find.text('收藏追更 (1)'), findsOneWidget);
    await tester
        .runAsync(() => store.addComic('other', _item(_jm), null, false));
    await _flush(tester);
    expect(find.text('收藏追更 (2)'), findsOneWidget);
    await tester.runAsync(() => store.confirmFollowUpdate(
        _pica, store.followUpdateRecord(_pica)!.notificationToken!));
    await _flush(tester);
    expect(find.text('收藏追更 (1)'), findsOneWidget);
    await tester.runAsync(() => store.rename('other', 'renamed'));
    await _flush(tester);
    expect(find.text('renamed'), findsOneWidget);
    await tester.runAsync(() => store.deleteFolder('renamed'));
    await _flush(tester);
    expect(find.text('收藏追更 (0)'), findsOneWidget);
    expect(find.text('未选择收藏夹'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'long titles, large text, unavailable sources and restore pause remain usable',
      (tester) async {
    await tester.runAsync(() async {
      store.createFolder('works');
      await store.addComic('works', _item(_pica, '很长的作品名称' * 20), null, false);
      await store.configureFollowUpdates(
          folder: 'works', automatic: false, intervalHours: 24);
    });
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    load = (key) async => Res(FollowUpdateSnapshot(
        sourceKey: key.source,
        comicId: key.id,
        title: '',
        cover: '',
        unavailableReason: '来源未提供可靠的更新依据'));
    await showPage(tester, textScale: 2);
    await _tap(tester, find.byTooltip('检查更新'));
    await _flush(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pump();
    expect(find.text('无法判断：来源未提供可靠的更新依据'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final resume = checker.pauseForRestore();
    await tester.pump();
    expect(_icon(tester, '检查更新').onPressed, isNull);
    resume();
    await tester.pump();
    expect(_icon(tester, '检查更新').onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}

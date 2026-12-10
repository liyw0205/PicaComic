import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  int saves = 0;
  @override
  Future<void> saveData() async {
    saves++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory root, temp;
  late _Store store;
  late List<ComicSource> sources;
  late BaseComicPage<ComicInfoData> page;
  late ComicPageLogic<ComicInfoData> logic;
  int loads = 0;
  ComicInfoData comic([Map<String, String>? chapters]) => ComicInfoData(
      'Book',
      '',
      '',
      '',
      {},
      chapters ?? {'one': 'One', 'two': 'Two'},
      null,
      null,
      1,
      null,
      'chapter-entry',
      'book');

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('chapter-entry-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    appdata = Appdata();
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false);
    sources = ComicSource.sources;
    loads = 0;
    ComicSource.sources = [
      ComicSource.named(
        name: 'Chapter entry',
        key: 'chapter-entry',
        filePath: 'fixture.js',
        loadComicPages: (_, __) async {
          loads++;
          return const Res.error('Manual marking must not load a reader');
        },
      )
    ];
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    ComicSource.sources = sources;
    logic.controller.dispose();
    StateController.remove<ComicPageLogic<ComicInfoData>>(page.tag);
    await temp.delete(recursive: true);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.runAsync(() => tester.tap(target));
    await flush(tester);
  }

  Future<void> open(WidgetTester tester, {bool legacy = false}) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(body: Builder(builder: (context) {
        page = const ComicPage(sourceKey: 'chapter-entry', id: 'book')
            .build(context) as BaseComicPage<ComicInfoData>;
        final model = comic();
        logic = StateController.put(
            ComicPageLogic<ComicInfoData>()
              ..data = model
              ..loading = false
              ..history = legacy
                  ? History(HistoryType('chapter-entry'.hashCode),
                      DateTime(2026), 'Book', '', '', 1, 4, 'book', {1})
                  : null,
            tag: page.tag);
        return StateBuilder<ComicPageLogic<ComicInfoData>>(
            tag: page.tag,
            builder: (_) =>
                CustomScrollView(slivers: [...page.buildEpisodeInfo(context)]));
      })),
    ));
  }

  testWidgets(
      'actual directory marks without reading and refreshes colors immediately',
      (tester) async {
    await open(tester);
    final scope = page.translationBook!.chapterReadScope!;
    await tap(tester, find.byTooltip('章节状态'));
    await tap(tester, find.text('One').last);
    await tap(tester, find.text('标记已读'));
    expect(store.chapterReadOverrides(scope), {0: true});
    final context = tester.element(find.text('One'));
    expect(tester.widget<Text>(find.text('One')).style!.color,
        Theme.of(context).colorScheme.outline);
    expect(logic.history, isNull);
    expect(loads, 0);
    expect(store.readingMark(scope.work).isEmpty, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'reverse display and explicit unread override preserve legacy history',
      (tester) async {
    await open(tester, legacy: true);
    final before = logic.history!.toMap();
    await tap(tester, find.byTooltip('排序'));
    expect(tester.getTopLeft(find.text('Two')).dx,
        lessThan(tester.getTopLeft(find.text('One')).dx));
    await tap(tester, find.byTooltip('章节状态'));
    await tap(tester, find.text('未读'));
    await tap(tester, find.text('One').last);
    await tap(tester, find.text('标记未读'));
    expect(store.chapterReadOverrides(page.translationBook!.chapterReadScope!),
        {0: false});
    expect(tester.widget<Text>(find.text('One')).style!.color, isNull);
    expect(logic.history!.toMap(), before);
    expect(loads, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('directory reorder projects stable chapter states by ID',
      (tester) async {
    await open(tester);
    await tester.runAsync(() => store.setChapterReadStates(
        page.translationBook!.chapterReadScope!, [0],
        read: true));
    logic.data = comic({'two': 'Second', 'one': 'First'});
    logic.update();
    await flush(tester);
    expect(tester.widget<Text>(find.text('First')).style!.color, isNotNull);
    expect(tester.widget<Text>(find.text('Second')).style!.color, isNull);
    expect(store.chapterReadOverrides(page.translationBook!.chapterReadScope!),
        {1: true});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('changing the actual directory invalidates an open editor',
      (tester) async {
    await open(tester);
    final scope = page.translationBook!.chapterReadScope!;
    await tap(tester, find.byTooltip('章节状态'));
    logic.data = comic({'two': 'Second', 'one': 'First'});
    await tap(tester, find.text('全部已读'));
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(store.saves, 0);
    expect(loads, 0);
    expect(find.text('标记已读'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

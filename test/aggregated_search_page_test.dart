import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/read_progress_filter.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

BaseComic comic(String key, String id) =>
    CustomComic(id, '', '', id, [], '', key);

ComicSource source(String key, SearchFunction load, {bool options = false}) =>
    ComicSource.named(
      key: key,
      name: key,
      filePath: 'fixture',
      searchPageData: SearchPageData.named(
        loadPage: load,
        enableLanguageFilter: key == 'nhentai',
        searchOptions: options
            ? [
                SearchOptions(
                    LinkedHashMap.of(
                        {'recent': 'Recent', 'popular': 'Popular'}),
                    'Sort')
              ]
            : null,
      ),
      comicTileBuilderOverride: (context, item, _) => InkWell(
        key: ValueKey('$key/${item.id}'),
        onTap: () => unawaited(Navigator.of(context).push<void>(
            MaterialPageRoute(
                builder: (_) => ComicPage(sourceKey: key, id: item.id)))),
        child: Center(child: Text('$key/${item.id}')),
      ),
      comicPageBuilder: (_, id, __) =>
          Scaffold(appBar: AppBar(), body: Text('detail:$key/$id')),
    );

Future<void> pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> pumpSwitch(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void testSearchWidgets(
        String description, Future<void> Function(WidgetTester) body) =>
    testWidgets(description, (tester) async {
      await tester.runAsync(() async {
        try {
          await body(tester);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await DataMaintenance.waitForIdle();
        }
      });
    });

void main() {
  AppTranslation.translations = {};
  late List<ComicSource> oldSources;
  late List<String> oldSettings;
  late List<String> oldHistory;
  late List<String> oldBlocking;
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('aggregate-page-tests-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    await DataMaintenance.waitForIdle();
  });
  tearDownAll(() => root.delete(recursive: true));

  setUp(() {
    oldSources = ComicSource.sources;
    oldSettings = List.of(appdata.settings);
    oldHistory = List.of(appdata.searchHistory);
    oldBlocking = List.of(appdata.blockingKeyword);
    SharedPreferences.setMockInitialValues({});
    appdata.settings[25] = '0';
    appdata.settings[44] = '0,1.0';
    appdata.settings[69] = '0';
    appdata.settings[83] = '1';
    appdata.settings[92] = '0';
    appdata.settings[100] = '';
    appdata.blockingKeyword.clear();
    appdata.searchHistory.clear();
  });
  tearDown(() {
    ComicSource.sources = oldSources;
    appdata.settings = oldSettings;
    appdata.searchHistory
      ..clear()
      ..addAll(oldHistory);
    appdata.blockingKeyword
      ..clear()
      ..addAll(oldBlocking);
  });

  Future<void> open(WidgetTester tester, {Widget? home}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: home ?? const AggregatedSearchPage(keyword: 'query'),
    ));
    await pump(tester);
  }

  testSearchWidgets(
      'comic and video selector searches matching sources and removes merged mode',
      (tester) async {
    final called = <String>[];
    ComicSource.sources = [
      source('ehentai', (_, __, ___) async {
        called.add('ehentai');
        return Res([comic('ehentai', '1')], subData: 1);
      }),
      source('hanime', (_, __, ___) async {
        called.add('hanime');
        return Res([comic('hanime', '1')], subData: 1);
      }),
    ];
    await open(tester);
    expect(called.toSet(), {'ehentai', 'hanime'});
    expect(find.text('合并'), findsNothing);
    expect(find.text('分源'), findsNothing);
    final selector = find.byKey(const Key('aggregate-type-selector'));
    expect(selector, findsOneWidget);

    await tester.tap(find.descendant(of: selector, matching: find.text('视频')));
    await pump(tester);
    expect(called.where((k) => k == 'hanime').length, 2);
    expect(called.where((k) => k == 'ehentai').length, 1);
    expect(find.text('hanime (1)'), findsOneWidget);
    expect(find.text('ehentai (1)'), findsNothing);

    await tester.tap(find.descendant(of: selector, matching: find.text('漫画')));
    await pump(tester);
    expect(called.where((k) => k == 'ehentai').length, 2);
    expect(called.where((k) => k == 'hanime').length, 2);
    expect(find.text('ehentai (1)'), findsOneWidget);
    expect(find.text('hanime (1)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testSearchWidgets(
      'a slow source does not block another source paging in separate view',
      (tester) async {
    final slow = Completer<Res<List<BaseComic>>>();
    final pages = <int>[];
    ComicSource.sources = [
      source('a', (_, page, __) async {
        pages.add(page);
        return Res([comic('a', '$page')], subData: 2);
      }),
      source('b', (_, __, ___) => slow.future),
    ];
    await open(tester);
    await tester.tap(find.widgetWithText(TextButton, '加载更多').first);
    await pump(tester);
    expect(pages, [1, 2]);
    expect(find.text('a/2'), findsOneWidget);
    slow.complete(Res([comic('b', 'done')], subData: 1));
    await pump(tester);
    expect(find.text('b/done'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('src-tab-b')));
    await pumpSwitch(tester);
    expect(find.text('b/done'), findsOneWidget);
  });

  testSearchWidgets(
      'source errors preserve successful results and retry the failed page',
      (tester) async {
    final pages = <int>[];
    var fail = true;
    ComicSource.sources = [
      source('a', (_, page, __) async {
        pages.add(page);
        if (page == 2 && fail) {
          fail = false;
          return const Res.error('fixture failure');
        }
        return Res([comic('a', '$page')], subData: 2);
      })
    ];
    await open(tester);
    await tester.tap(find.text('加载更多'));
    await pump(tester);
    expect(find.text('fixture failure'), findsOneWidget);
    expect(find.text('a/1'), findsOneWidget);
    await tester.tap(find.byTooltip('重试'));
    await pump(tester);
    expect(pages, [1, 2, 2]);
    expect(find.text('a/2'), findsOneWidget);
    expect(find.text('fixture failure'), findsNothing);
  });

  testSearchWidgets(
      'new keyword discards late results and source selection preserves the keyword',
      (tester) async {
    final old = Completer<Res<List<BaseComic>>>();
    final words = <String>[];
    ComicSource.sources = [
      source('a', (word, _, __) {
        words.add(word);
        return word == 'query'
            ? old.future
            : Future.value(Res([comic('a', word)], subData: 1));
      }),
      source('b', (word, _, __) async => Res([comic('b', word)], subData: 1)),
    ];
    await open(tester);
    await tester.enterText(find.byType(TextField), 'new');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pump(tester);
    old.complete(Res([comic('a', 'stale')], subData: 1));
    await pump(tester);
    expect(find.text('a/new'), findsOneWidget);
    expect(find.text('a/stale'), findsNothing);
    await tester.ensureVisible(find.byTooltip('搜索来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('搜索来源'));
    await pump(tester);
    await tester.tap(find.widgetWithText(CheckboxListTile, 'b'));
    await tester.tap(find.text('确认'));
    await pump(tester);
    expect(words, ['query', 'new', 'new']);
    expect(find.text('b/new'), findsNothing);
    expect(find.text('a/new'), findsOneWidget);
  });

  testSearchWidgets(
      'options and language snapshots survive switching to single-source search',
      (tester) async {
    final calls = <(String, String)>[];
    ComicSource.sources = [
      source('nhentai', (word, _, options) async {
        calls.add((word, options.single));
        return Res([comic('nhentai', 'one')], subData: 1);
      }, options: true)
    ];
    await open(tester,
        home: const AggregatedSearchPage(
          keyword: 'tag',
          initialLanguageIndex: 2,
          initialOptions: {
            'nhentai': ['popular']
          },
        ));
    expect(calls.single, ('tag language:english', 'popular'));
    await tester.tap(find.byTooltip('搜索选项'));
    await pump(tester);
    await tester.tap(find.text('Recent'));
    await tester.tap(find.text('确认'));
    await pump(tester);
    expect(calls.last, ('tag language:english', 'recent'));
    await tester.tap(find.byTooltip('单源搜索'));
    await pump(tester);
    expect(find.byType(SearchResultPage), findsOneWidget);
    expect(calls.last, ('tag language:english', 'recent'));
    expect(calls.length, 3);
    Navigator.of(tester.element(find.byType(SearchResultPage))).pop();
    await tester.pumpAndSettle();
    expect(calls.length, 3);
  });

  testSearchWidgets(
      'presearch opens the aggregate flow through the existing target selector',
      (tester) async {
    final calls = <String>[];
    ComicSource.sources = [
      source('a', (word, _, __) async {
        calls.add(word);
        return const Res([], subData: 1);
      })
    ];
    await open(tester, home: PreSearchPage(initialValue: 'entry'));
    await tester.tap(find.byTooltip('聚合搜索'));
    await pump(tester);
    expect(find.byType(AggregatedSearchPage), findsOneWidget);
    expect(calls, ['entry']);
    await tester.pageBack();
    await pump(tester);
  });

  testSearchWidgets(
      'filtered empty pages can continue and progress remains isolated by source',
      (tester) async {
    {
      final dir = await Directory.systemTemp.createTemp('aggregate-progress-');
      final oldCache = HistoryManager.cache;
      final history = HistoryManager.create();
      try {
        HistoryManager.cache = history;
        await history.init(
            databasePath: '${dir.path}/history.db', importLegacy: false);
        await history.addHistory(History(const HistoryType(5), DateTime(2026),
            'read', '', '', 1, 100, 'read', {}, 100));
        appdata.settings[100] =
            const ReadProgressFilterSettings(enabled: true).encode();
        appdata.blockingKeyword.add('blocked');
        ComicSource.sources = [
          source(
              'nhentai',
              (_, page, __) async => Res([
                    if (page == 1) ...[
                      comic('nhentai', 'read'),
                      comic('nhentai', 'blocked')
                    ] else
                      comic('nhentai', 'next'),
                  ], subData: 2)),
          source('other',
              (_, __, ___) async => Res([comic('other', 'read')], subData: 1)),
        ];
        await open(tester);
        expect(find.text('nhentai/read'), findsNothing);
        expect(find.text('nhentai/blocked'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('src-tab-other')));
        await pumpSwitch(tester);
        expect(find.text('other/read'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('src-tab-nhentai')));
        await pumpSwitch(tester);
        await tester.tap(find.text('加载更多'));
        await pump(tester);
        expect(find.text('nhentai/next'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await DataMaintenance.waitForIdle();
      } finally {
        history.close();
        HistoryManager.cache = oldCache;
        await dir.delete(recursive: true);
      }
    }
  });

  testSearchWidgets(
      'stop prevents queued sources from starting and resume keeps completed results',
      (tester) async {
    final gates = List.generate(4, (_) => Completer<Res<List<BaseComic>>>());
    final calls = <int>[];
    ComicSource.sources = [
      for (var i = 0; i < 4; i++)
        source('$i', (_, __, ___) {
          calls.add(i);
          return gates[i].future;
        }),
    ];
    await open(tester);
    expect(calls, [0, 1, 2]);
    await tester.tap(find.byTooltip('停止'));
    gates[0].complete(Res([comic('0', 'done')], subData: 1));
    await pump(tester);
    expect(calls, [0, 1, 2]);
    expect(find.text('0/done'), findsOneWidget);
    await tester.tap(find.byTooltip('继续'));
    await pump(tester);
    expect(calls, [0, 1, 2, 3]);
    for (var i = 1; i < 4; i++) {
      gates[i].complete(Res([comic('$i', 'done')], subData: 1));
    }
    await pump(tester);
  });

  testSearchWidgets(
      'language changes use the submitted keyword while preserving an unsubmitted edit',
      (tester) async {
    final words = <String>[];
    ComicSource.sources = [
      source('nhentai', (word, _, __) async {
        words.add(word);
        return const Res([], subData: 1);
      })
    ];
    await open(tester);
    await tester.enterText(find.byType(TextField), 'draft');
    await tester.tap(find.byTooltip('语言'));
    await pump(tester);
    await tester.tap(find.text('english'));
    await pump(tester);
    expect(words, ['query', 'query language:english']);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft');
    SearchResultPage.updateDefaultLanguage(3);
    await pump(tester);
    expect(words.last, 'query language:japanese');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pump(tester);
    expect(words.last, 'draft language:japanese');
  });

  testSearchWidgets(
      'returning from a book preserves separate scroll position without requests',
      (tester) async {
    var calls = 0;
    ComicSource.sources = [
      source('a', (_, __, ___) async {
        calls++;
        return Res(List.generate(100, (i) => comic('a', '$i')), subData: 1);
      })
    ];
    await open(tester);
    await tester.drag(
        find.byType(CustomScrollView).first, const Offset(0, -1100));
    await tester.pumpAndSettle();
    double offset() => tester
        .state<ScrollableState>(find
            .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable))
            .first)
        .position
        .pixels;
    final before = offset();
    expect(before, greaterThan(0));
    await tester.tap(find.widgetWithText(InkWell, 'a/15').hitTestable());
    await tester.pumpAndSettle();
    expect(find.textContaining('detail:a/'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(offset(), before);
    expect(calls, 1);
  });

  testSearchWidgets(
      'narrow screens and large text keep search and source controls usable',
      (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    ComicSource.sources = [
      source('a long source name for wrapping',
          (_, __, ___) async => const Res([], subData: 2),
          options: true)
    ];
    await open(tester);
    final selector = find.byKey(const Key('aggregate-type-selector'));
    await tester.tap(find.descendant(of: selector, matching: find.text('视频')));
    await pump(tester);
    await tester.ensureVisible(find.byTooltip('搜索来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('搜索来源'));
    await pump(tester);
    expect(tester.takeException(), isNull);
  });

  testSearchWidgets(
      'source switcher shows one or two rows by type, keeps state and pages one source at a time',
      (tester) async {
    final calls = <String>[];
    ComicSource.sources = [
      source('comicA', (_, __, ___) async {
        calls.add('comicA');
        return Res([comic('comicA', '1')], subData: 2);
      }),
      source('comicB', (_, __, ___) async {
        calls.add('comicB');
        return Res([comic('comicB', '1')], subData: 1);
      }),
      source('hanime', (_, __, ___) async {
        calls.add('hanime');
        return Res([comic('hanime', '1')], subData: 1);
      }),
    ];
    await open(tester, home: const AggregatedSearchPage(keyword: ''));
    expect(calls, isEmpty);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pump(tester);
    expect(calls.toSet(), {'comicA', 'comicB', 'hanime'});

    // "All" shows both comic and video horizontal rows.
    expect(find.byKey(const ValueKey('src-tab-comicA')), findsOneWidget);
    expect(find.byKey(const ValueKey('src-tab-hanime')), findsOneWidget);
    expect(find.text('comicA/1'), findsOneWidget);
    expect(find.text('comicB/1'), findsNothing);

    // Switching tab shows that source and keeps the previous source alive.
    await tester.tap(find.byKey(const ValueKey('src-tab-comicB')));
    await pumpSwitch(tester);
    expect(find.text('comicB/1'), findsOneWidget);
    expect(calls.where((e) => e == 'comicB').length, 1);

    // Selecting "comic" shows only comic tabs (no video tab).
    final selector = find.byKey(const Key('aggregate-type-selector'));
    await tester.tap(find.descendant(of: selector, matching: find.text('漫画')));
    await pump(tester);
    expect(find.byKey(const ValueKey('src-tab-comicA')), findsOneWidget);
    expect(find.byKey(const ValueKey('src-tab-hanime')), findsNothing);

    await tester.tap(find.descendant(of: selector, matching: find.text('视频')));
    await pump(tester);
    expect(find.byKey(const ValueKey('src-tab-comicA')), findsNothing);
    expect(find.byKey(const ValueKey('src-tab-hanime')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testSearchWidgets(
      'video source list follows the one/two column setting',
      (tester) async {
    ComicSource.sources = [
      source('hanime', (_, __, ___) async {
        return Res(
            [comic('hanime', '1'), comic('hanime', '2')], subData: 1);
      }),
    ];
    appdata.settings[113] = '1';
    await open(tester);
    final first = find.byKey(const ValueKey('hanime/1'));
    final second = find.byKey(const ValueKey('hanime/2'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);

    await tester.pumpWidget(const SizedBox());
    appdata.settings[113] = '0';
    await open(tester);
    final firstRow = find.byKey(const ValueKey(('video', 'hanime', '1')));
    final secondRow = find.byKey(const ValueKey(('video', 'hanime', '2')));
    expect(firstRow, findsOneWidget);
    expect(secondRow, findsOneWidget);
    expect(tester.getTopLeft(firstRow).dy,
        lessThan(tester.getTopLeft(secondRow).dy));
    expect(tester.takeException(), isNull);
  });

  testSearchWidgets(
      'CF error card offers verify-and-retry and plain retry, non-CF keeps raw summary',
      (tester) async {
    ComicSource.sources = [
      source('hanime', (_, __, ___) async {
        return const Res.error(
            'CloudflareException: https://hanime1.me/search?query=x');
      }),
      source(
          'other',
          (_, __, ___) async =>
              const Res.error('Login expired: session cookie missing')),
    ];
    addTearDown(() {
      CloudflareChallengeCenter.instance.complete('https://hanime1.me');
    });
    await open(tester);
    expect(find.text('验证并重新搜索'), findsOneWidget);
    expect(find.text('直接重试'), findsOneWidget);
    expect(find.textContaining('CloudflareException'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('src-tab-other')));
    await pump(tester);
    expect(find.textContaining('Login expired: session cookie missing'),
        findsOneWidget);
    expect(find.text('验证并重新搜索'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testSearchWidgets(
      'CF verification scope only covers currently searched sources',
      (tester) async {
    final center = CloudflareChallengeCenter.instance;
    addTearDown(() {
      center.complete('https://hanime1.me');
      center.complete('https://e-hentai.org');
      center.setScope(CloudflareScope.none);
    });
    center.enqueue(CloudflareException('https://hanime1.me/watch?v=1'));
    center.enqueue(CloudflareException('https://e-hentai.org/g/1/2'));
    center.setScope(const CloudflareScope.all());
    ComicSource.sources = [
      source('hanime',
          (_, __, ___) async => Res([comic('hanime', '1')], subData: 1)),
    ];
    await open(tester);
    await tester.pump(const Duration(milliseconds: 50));
    expect(center.visiblePending.map((c) => c.sourceKey).toList(), ['hanime']);
    expect(center.visiblePending.every((c) => center.scope.allows(c)), isTrue);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/explore_page.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  final exploreKey = GlobalKey();

  void configure(List<String> pages) {
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    ComicSource.sources = [
      ComicSource.named(
        name: 'test',
        key: 'explore-settings-test',
        filePath: 'test',
        explorePages: [
          for (final title in ['Page A', 'Page B', 'Page C'])
            ExplorePageData.named(
              title: title,
              type: ExplorePageType.override,
              overridePageBuilder: (_) => Center(child: Text('Content $title')),
            ),
        ],
      ),
    ];
    appdata.appSettings.explorePages = pages;
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
  }

  Widget host({String? initialPageKey}) => MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: ExplorePage(key: exploreKey, initialPageKey: initialPageKey)),
      );

  testWidgets('refresh ignores stale multipart results', (tester) async {
    final requests = <Completer<Res<List<ExplorePagePart>>>>[];
    var calls = 0;
    final source = ComicSource.named(
      name: 'test',
      key: 'explore-async-test',
      filePath: 'test',
      explorePages: [
        ExplorePageData.named(
          title: 'Async Explore',
          type: ExplorePageType.singlePageWithMultiPart,
          loadMultiPart: () {
            calls++;
            final request = Completer<Res<List<ExplorePagePart>>>();
            requests.add(request);
            return request.future;
          },
        ),
      ],
    );
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    ComicSource.sources = [source];
    appdata.appSettings.explorePages = ['Async Explore'];
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const ExplorePage(),
    ));
    await tester.pump();
    expect(calls, 1);

    await tester.tap(find.byKey(const Key('FAB')));
    await tester.pump();
    expect(calls, 2);

    requests[0].complete(const Res([
      ExplorePagePart('stale', [], null),
    ]));
    await tester.pump();
    expect(find.text('stale'), findsNothing);

    requests[1].complete(const Res([
      ExplorePagePart('fresh', [], null),
    ]));
    await tester.pump();
    expect(find.text('fresh'), findsOneWidget);
  });

  testWidgets('explore tabs follow same-length settings reorder',
      (tester) async {
    configure(['Page A', 'Page B']);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    final state = tester.state(find.byType(ExplorePage));
    expect(
      tester.getTopLeft(find.text('Page A')).dx,
      lessThan(tester.getTopLeft(find.text('Page B')).dx),
    );

    await tester.tap(find.text('Page B'));
    await tester.pumpAndSettle();
    expect(find.text('Content Page B'), findsOneWidget);

    appdata.appSettings.explorePages = ['Page B', 'Page A'];
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('Page B')).dx,
      lessThan(tester.getTopLeft(find.text('Page A')).dx),
    );
    expect(tester.state(find.byType(ExplorePage)), same(state));
    expect(
        tester
            .widget<PageView>(find.byType(PageView).first)
            .controller!
            .page
            ?.round(),
        0);
    expect(find.text('Content Page B'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching explore tabs keeps visited sources cached',
      (tester) async {
    final calls = <String, int>{'Page A': 0, 'Page B': 0, 'Page C': 0};
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    ComicSource.sources = [
      ComicSource.named(
        name: 'test',
        key: 'explore-keepalive-test',
        filePath: 'test',
        explorePages: [
          for (final title in ['Page A', 'Page B', 'Page C'])
            ExplorePageData.named(
              title: title,
              type: ExplorePageType.singlePageWithMultiPart,
              loadMultiPart: () async {
                calls[title] = calls[title]! + 1;
                return Res<List<ExplorePagePart>>([
                  ExplorePagePart('Section $title', [], null),
                ]);
              },
            ),
        ],
      ),
    ];
    appdata.appSettings.explorePages = ['Page A', 'Page B', 'Page C'];
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const ExplorePage(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Section Page A'), findsOneWidget);
    expect(calls['Page A'], 1);
    await tester.tap(find.text('Page B'));
    await tester.pumpAndSettle();
    expect(find.text('Section Page B'), findsOneWidget);
    expect(calls['Page B'], 1);
    // Visited tabs are cached; returning to Page A does not reload it.
    await tester.tap(find.text('Page C'));
    await tester.pumpAndSettle();
    expect(calls['Page C'], 1);
    await tester.tap(find.text('Page A'));
    await tester.pumpAndSettle();
    expect(find.text('Section Page A'), findsOneWidget);
    expect(calls['Page A'], 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh reloads multipart sections and shows errors on failure',
      (tester) async {
    final requests = <Completer<Res<List<ExplorePagePart>>>>[];
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    ComicSource.sources = [
      ComicSource.named(
        name: 'test',
        key: 'explore-merge-test',
        filePath: 'test',
        explorePages: [
          ExplorePageData.named(
            title: 'Merge Explore',
            type: ExplorePageType.singlePageWithMultiPart,
            loadMultiPart: () {
              final request = Completer<Res<List<ExplorePagePart>>>();
              requests.add(request);
              return request.future;
            },
          ),
        ],
      ),
    ];
    appdata.appSettings.explorePages = ['Merge Explore'];
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const ExplorePage(),
    ));
    await tester.pump();
    expect(requests, hasLength(1));
    requests[0].complete(const Res<List<ExplorePagePart>>([
      ExplorePagePart('Shelf', [], null),
    ]));
    await tester.pump();
    expect(find.text('Shelf'), findsOneWidget);

    await tester.tap(find.byKey(const Key('FAB')));
    await tester.pump();
    expect(requests, hasLength(2));
    await tester.pump();
    // Existing content stays visible during manual refresh (no spinner flash).
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Shelf'), findsOneWidget);
    requests[1].complete(const Res.error('offline'));
    await tester.pump();
    await tester.pump();
    expect(find.text('offline'), findsOneWidget);

    // Tap the retry action on the error page to recover.
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(requests, hasLength(3));
    requests[2].complete(const Res<List<ExplorePagePart>>([
      ExplorePagePart('Shelf', [], null),
      ExplorePagePart('New shelf', [], null),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Shelf'), findsOneWidget);
    expect(find.text('New shelf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mixed refresh reloads the page sections', (tester) async {
    final oldSources = ComicSource.sources;
    final oldPages = appdata.appSettings.explorePages;
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
    const key = 'mixed-source';
    BaseComic item(String id, String title) =>
        CustomComic(title, '', '', id, [], '', key);
    var first = true;
    ComicSource.sources = [
      ComicSource.named(
        name: 'test',
        key: key,
        filePath: 'test',
        comicTileBuilderOverride: (_, comic, __) => Text(comic.title),
        explorePages: [
          ExplorePageData.named(
            title: 'Mixed',
            type: ExplorePageType.mixed,
            loadMixed: (_) async {
              final title = first ? 'Original' : 'Updated';
              first = false;
              return Res([
                [item('1', title)],
                const ExplorePagePart('Shelf', [], null),
                [item('2', '$title after')],
              ], subData: 1);
            },
          ),
        ],
      ),
    ];
    appdata.appSettings.explorePages = ['Mixed'];
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.text('Original'), findsOneWidget);
    await tester.tap(find.byKey(const Key('FAB')));
    await tester.pumpAndSettle();
    final shelf = tester.getTopLeft(find.text('Shelf')).dy;
    expect(tester.getTopLeft(find.text('Updated')).dy, lessThan(shelf));
    expect(
        tester.getTopLeft(find.text('Updated after')).dy, greaterThan(shelf));
    expect(find.text('Original'), findsNothing);
  });

  testWidgets('main page keeps explore alive without timed background refresh',
      (tester) async {
    final sources = ComicSource.sources;
    final previousData = appdata;
    final previousNavigator = App.mainNavigatorKey;
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata()
      ..firstUse[3] = '1'
      ..settings[2] = '0'
      ..settings[23] = '2'
      ..settings[61] = '0';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      ComicSource.sources = sources;
      appdata = previousData;
      App.mainNavigatorKey = previousNavigator;
    });
    var loads = 0;
    ComicSource.sources = [
      ComicSource.named(
        name: 'Test video',
        key: 'iwara',
        filePath: 'test',
        explorePages: [
          ExplorePageData.named(
            title: 'Videos',
            type: ExplorePageType.override,
            overridePageBuilder: (_) => VideoPagedGrid<String>(
              identity: (value) => value,
              tile: (_, value) => Text(value),
              load: (page, token) async {
                loads++;
                return const Res(['video-1'], subData: 1);
              },
            ),
          ),
          ExplorePageData.named(
            title: 'Other',
            type: ExplorePageType.override,
            overridePageBuilder: (_) => const Text('Another source'),
          ),
        ],
      ),
    ];
    appdata.appSettings.explorePages = ['Videos', 'Other'];
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const MainPage()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('video-1'), findsOneWidget);
    expect(loads, 1);

    // Switching to settings (index 4) hides Explore but
    // keeps its state alive, and advancing 6 minutes triggers no request.
    await tester.tap(find.byKey(const Key('bottom-pane-4')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('settings-search-field')), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsNothing);
    await tester.pump(const Duration(minutes: 6));
    await tester.tap(find.byKey(const Key('bottom-pane-2')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('video-1'), findsOneWidget);
    expect(loads, 1);

    // Manual FAB refresh reloads the visible explore tab.
    await tester.tap(find.byKey(const Key('FAB')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(loads, 2);
    expect(find.text('video-1'), findsOneWidget);
  });

  testWidgets('initial explore key opens the matching source tab',
      (tester) async {
    configure(['Page A', 'Page B']);
    await tester.pumpWidget(host(initialPageKey: 'Page B'));
    await tester.pumpAndSettle();
    expect(find.text('Content Page B'), findsOneWidget);
    expect(
        tester
            .widget<PageView>(find.byType(PageView).first)
            .controller!
            .page
            ?.round(),
        1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing the requested page selects the matching explore tab',
      (tester) async {
    configure(['Page A', 'Page B']);
    await tester.pumpWidget(host(initialPageKey: 'Page A'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(host(initialPageKey: 'Page B'));
    await tester.pumpAndSettle();
    expect(find.text('Content Page B'), findsOneWidget);
    expect(
        tester
            .widget<PageView>(find.byType(PageView).first)
            .controller!
            .page
            ?.round(),
        1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty explore configuration has no refresh action',
      (tester) async {
    configure([]);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('FAB')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explore settings can become populated and empty again',
      (tester) async {
    configure([]);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    appdata.appSettings.explorePages = ['Page A', 'Page B'];
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.text('Content Page A'), findsOneWidget);
    expect(find.byKey(const Key('FAB')), findsOneWidget);

    await tester.tap(find.text('Page B'));
    await tester.pumpAndSettle();
    expect(find.text('Content Page B'), findsOneWidget);

    appdata.appSettings.explorePages = [];
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.text('Page A'), findsNothing);
    expect(find.text('Page B'), findsNothing);
    expect(find.byKey(const Key('FAB')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removing the selected explore tab selects an available page',
      (tester) async {
    configure(['Page A', 'Page B']);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Page B'));
    await tester.pumpAndSettle();

    appdata.appSettings.explorePages = ['Missing page', 'Page A'];
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.text('Missing page'), findsNothing);
    expect(find.text('Page B'), findsNothing);
    expect(find.text('Content Page A'), findsOneWidget);
    expect(
        tester
            .widget<PageView>(find.byType(PageView).first)
            .controller!
            .page
            ?.round(),
        0);
    await tester.tap(find.byKey(const Key('FAB')));
    await tester.pumpAndSettle();
    expect(find.text('Content Page A'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explore can reorder during a tab animation and then close',
      (tester) async {
    configure(['Page A', 'Page B']);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Page B'));
    await tester.pump(const Duration(milliseconds: 50));

    appdata.appSettings.explorePages = ['Page B', 'Page A'];
    await tester.pumpWidget(host());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'two-row source navigation separates comic/video and caches visited',
      (tester) async {
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
    final loads = <String, int>{};
    List<ExplorePageData> pagesFor(List<String> names) => [
          for (final title in names)
            ExplorePageData.named(
              title: title,
              type: ExplorePageType.singlePageWithMultiPart,
              loadMultiPart: () async {
                loads[title] = (loads[title] ?? 0) + 1;
                return Res<List<ExplorePagePart>>([
                  ExplorePagePart('Section $title', [], null),
                ]);
              },
            ),
        ];
    ComicSource.sources = [
      ComicSource.named(
          name: 'comic',
          key: 'picacg',
          filePath: 'test',
          explorePages: pagesFor(['C1', 'C2'])),
      ComicSource.named(
          name: 'video',
          key: 'iwara',
          filePath: 'test',
          explorePages: pagesFor(['V1', 'V2'])),
    ];
    appdata.appSettings.explorePages = ['C1', 'C2', 'V1', 'V2'];

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const Scaffold(body: ExplorePage()),
    ));
    await tester.pumpAndSettle();

    // Both rows visible: C1 on the first row, V1 on the second row below C2.
    final c1Y = tester.getTopLeft(find.text('C1').first).dy;
    final c2Y = tester.getTopLeft(find.text('C2').first).dy;
    final v1Y = tester.getTopLeft(find.text('V1').first).dy;
    expect(c1Y, moreOrLessEquals(c2Y, epsilon: 2));
    expect(v1Y, greaterThan(c2Y + 20));
    expect(loads['C1'], 1);
    expect(loads['V1'] ?? 0, 0);

    // Horizontal swipe on body stays inside comic group (moves to C2, not V1).
    await tester.drag(find.text('Section C1'), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('Section C2'), findsOneWidget);
    expect(loads['V1'] ?? 0, 0);

    // Switching to V1 row shows V1; switching back to C1 does not reload C1.
    await tester.tap(find.byKey(const ValueKey('src-tab-V1')));
    await tester.pumpAndSettle();
    expect(find.text('Section V1'), findsOneWidget);
    expect(loads['V1'], 1);
    await tester.tap(find.byKey(const ValueKey('src-tab-C1')));
    await tester.pumpAndSettle();
    expect(find.text('Section C1'), findsOneWidget);
    expect(loads['C1'], 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'only comic row shown when no video source enabled, and empty state has enable button',
      (tester) async {
    final oldSources = ComicSource.sources;
    final oldPages = List<String>.from(appdata.appSettings.explorePages);
    addTearDown(() {
      ComicSource.sources = oldSources;
      appdata.appSettings.explorePages = oldPages;
    });
    ComicSource.sources = [
      ComicSource.named(
          name: 'comic',
          key: 'picacg',
          filePath: 'test',
          explorePages: [
            ExplorePageData.named(
                title: 'OnlyComic',
                type: ExplorePageType.override,
                overridePageBuilder: (_) => const Text('OnlyComic body')),
          ]),
    ];
    appdata.appSettings.explorePages = ['OnlyComic'];
    await tester
        .pumpWidget(MaterialApp(home: const Scaffold(body: ExplorePage())));
    await tester.pumpAndSettle();
    expect(find.text('OnlyComic'), findsWidgets);
    expect(find.text('OnlyComic body'), findsOneWidget);

    // Nothing enabled: both rows disappear and enable button appears.
    ComicSource.sources = [];
    appdata.appSettings.explorePages = [];
    await tester
        .pumpWidget(MaterialApp(home: const Scaffold(body: ExplorePage())));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('src-tab-OnlyComic')), findsNothing);
    expect(find.byKey(const Key('enable-sources-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

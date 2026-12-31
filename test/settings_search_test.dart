import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/sync_transport.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/category_page.dart';
import 'package:pica_comic/pages/explore_page.dart';
import 'package:pica_comic/pages/favorites/main_favorites_page.dart';
import 'package:pica_comic/pages/me_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/pages/settings/app_files_page.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StallingSyncTransport implements SyncTransport {
  _StallingSyncTransport(this.gate);

  final Future<void> gate;

  @override
  Future<List<String>> list() async {
    await gate;
    return const [];
  }

  @override
  Future<String> readText(String name) async => throw StateError('unused');

  @override
  Future<void> download(String name, String destination) async {}

  @override
  Future<void> upload(String source, String name) async {}

  @override
  Future<void> writeText(String name, String text) async {}

  @override
  Future<SyncPointer> pointer() async => const SyncPointer(null);

  @override
  Future<bool> compareAndSetPointer(SyncPointer previous, String text) async =>
      true;

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late Map<ComicSource, Map<String, dynamic>> previousSourceData;
  late LocalFavoritesManager favorites;
  final previousFavorites = LocalFavoritesManager.cache;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('settings-search-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    final translations =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = {
      for (final locale in translations.entries)
        locale.key as String: Map<String, String>.from(locale.value as Map),
    };
    await CacheManager().clear();
    favorites = LocalFavoritesManager.create();
    await favorites.init(
        databasePath: '${root.path}/favorites.db', importLegacy: false);
    LocalFavoritesManager.cache = favorites;
    await HistoryManager()
        .init(databasePath: '${root.path}/history.db', importLegacy: false);
  });

  tearDownAll(() async {
    favorites.close();
    LocalFavoritesManager.cache = previousFavorites;
    await root.delete(recursive: true);
  });

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    previousSourceData = {
      for (final source in ComicSource.builtIn) source: source.data,
    };
    ComicSource.builtIn.firstWhere((source) => source.key == 'picacg').data = {
      'appChannel': '1',
      'imageQuality': 'high',
    };
    ComicSource.sources = [];
    appdata = Appdata();
    appdata.settings[50] = 'cn';
  });

  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    for (final entry in previousSourceData.entries) {
      entry.key.data = entry.value;
    }
  });

  test('search matches localized labels, category and keywords', () {
    const entry = SettingsSearchEntry(
      title: '按阅读进度隐藏',
      category: 0,
      section: '阅读记录',
      keywords: ['已读'],
    );

    expect(searchSettings('HIDE BY', entries: const [entry]), hasLength(1));
    expect(searchSettings('阅读记录', entries: const [entry]), hasLength(1));
    expect(searchSettings('browse', entries: const [entry]), hasLength(1));
    expect(searchSettings('   ', entries: const [entry]), isEmpty);
    expect(searchSettings('missing', entries: const [entry]), isEmpty);
  });

  test('old settings values keep their original page after the tabs move',
      () async {
    // Historical settings[23]: 0=我, 1=收藏, 2=探索, 3=分类 (and 4=设置).
    for (final (id, tab) in [
      ('0', MainTab.me),
      ('1', MainTab.favorites),
      ('2', MainTab.explore),
      ('3', MainTab.category),
      ('4', MainTab.settings),
    ]) {
      final legacy = Appdata().settings..[23] = id;
      await appdata.readDataFromJson({'settings': legacy}, persist: false);
      expect(appdata.initialTab, tab);
      expect(appdata.settings[23], id);
    }
  });

  test(
      'settings[23] round-trips from disk and defaults only new installs to explore',
      () async {
    final data = Appdata();
    expect(data.initialTab, MainTab.explore);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    for (final (id, tab) in [
      ('0', MainTab.me),
      ('1', MainTab.favorites),
      ('3', MainTab.category),
    ]) {
      final legacy = Appdata().settings..[23] = id;
      await File('${root.path}/settings.bak').writeAsString(jsonEncode(legacy));
      await File('${root.path}/settings').writeAsString(jsonEncode(legacy));
      final loaded = Appdata()..settings[23] = '2';
      await loaded.readSettings(prefs);
      expect(loaded.settings[23], id);
      expect(loaded.initialTab, tab);
    }
    for (final name in ['settings', 'settings.bak']) {
      final file = File('${root.path}/$name');
      if (await file.exists()) await file.delete();
    }
  });

  test('slow or failing WebDAV upload never blocks local settings writes',
      () async {
    SecretStoreRegistry.configure(MemorySecretStore());
    final data = appdata;
    data.settings[45] = 'https://dav.example;;;/pica';
    addTearDown(() {
      data.settings[45] = '';
      Webdav.transportFactory = WebdavSyncTransport.new;
    });

    final gate = Completer<void>();
    final transport = _StallingSyncTransport(gate.future);
    var factories = 0;
    Webdav.transportFactory = (_) {
      factories++;
      return transport;
    };
    data.settings[25] = '1';
    await data.updateSettings().timeout(const Duration(seconds: 3));
    await data.waitForSettingsWrites();
    var saved = jsonDecode(await File('${root.path}/settings').readAsString())
        as List<dynamic>;
    expect(saved[25], '1');
    expect(factories, 0, reason: 'WebDAV upload must be debounced');
    data.scheduleSettingsSync(delay: const Duration(milliseconds: 50));
    data.scheduleSettingsSync(delay: const Duration(milliseconds: 80));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(factories, 1, reason: 'debounced calls must coalesce into one sync');

    // A second toggle while the first upload is still hanging still resolves.
    data.settings[25] = '0';
    await data.updateSettings().timeout(const Duration(seconds: 1));
    await data.waitForSettingsWrites();
    saved = jsonDecode(await File('${root.path}/settings').readAsString())
        as List<dynamic>;
    expect(saved[25], '0');

    // Release the stalled transport with an error; background sync swallows it.
    gate.completeError(StateError('slow webdav offline'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await DataMaintenance.waitForIdle();
  });

  testWidgets('MainPage opens the tab saved by each legacy settings[23] value',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final oldFirstUse = List<String>.from(appdata.firstUse);
    final oldSettings = List<String>.from(appdata.settings);
    addTearDown(() {
      appdata.firstUse.setAll(0, oldFirstUse);
      appdata.settings.setAll(0, oldSettings);
    });
    appdata.firstUse[3] = '1';
    appdata.settings[2] = '0';
    appdata.settings[61] = '0';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    for (final (String id, Type pageType) in [
      ('0', MePage),
      ('1', FavoritesPage),
      ('2', ExplorePage),
      ('3', AllCategoryPage),
      ('4', SettingsPage),
    ]) {
      appdata.settings[23] = id;
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(id),
        navigatorKey: App.navigatorKey,
        home: const MainPage(),
      ));
      await tester.pump();
      // Drain the 250 ms top/bottom bar animation started in initState.
      await tester.pump(const Duration(milliseconds: 300));
      final pane = tester.state(find.byType(NaviPane)) as NaviPaneState;
      expect(pane.currentPage, appdata.initialTab.index);
      expect(find.byType(pageType), findsOneWidget,
          reason: 'settings[23]=$id should open $pageType');
      // Bottom order: me, favorites, explore, category, settings; settings
      // gear is next to download on non-settings tabs and hidden on settings.
      final bottomLabels = [
        for (var i = 0; i < 5; i++)
          tester
              .widgetList<Semantics>(find.descendant(
                  of: find.byKey(Key('bottom-pane-$i')),
                  matching: find.byType(Semantics)))
              .map((w) => w.properties.label)
              .firstWhere((label) => label != null)
      ];
      expect(bottomLabels, ['我', '收藏', '探索', '分类', '设置']);
      final settingsAction =
          find.widgetWithIcon(IconButton, Icons.settings_outlined);
      if (id == '4') {
        expect(settingsAction, findsNothing);
      } else {
        expect(settingsAction, findsOneWidget);
        final downloadRight = tester
            .getTopRight(
                find.widgetWithIcon(IconButton, Icons.download_outlined))
            .dx;
        expect(tester.getTopLeft(settingsAction).dx,
            greaterThanOrEqualTo(downloadRight - 1));
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
  });

  testWidgets('initial page menu saves the chosen tab across restarts',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() async {
      for (final name in ['settings', 'settings.bak']) {
        final file = File('${root.path}/$name');
        if (await file.exists()) await file.delete();
      }
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      home: const SettingsPage(initialPage: 0),
    ));
    await tester.pumpAndSettle();
    final tile = find.widgetWithText(ListTile, '初始页面');
    expect(
        find.descendant(of: tile, matching: find.text('探索')), findsOneWidget);
    for (final (label, tab) in [
      ('分类', MainTab.category),
      ('设置', MainTab.settings)
    ]) {
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(PopupMenuItem<int>, label));
        await appdata.waitForSettingsWrites();
        final prefs = await SharedPreferences.getInstance();
        final loaded = Appdata();
        await loaded.readSettings(prefs);
        expect(loaded.initialTab, tab);
      });
      await tester.pumpAndSettle();
      expect(find.descendant(of: tile, matching: find.text(label)),
          findsOneWidget);
    }
  });

  testWidgets('download manager and mounted settings share queue switches',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[112] = '0';
    appdata.settings[111] = '1';
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: Row(children: [
      Expanded(child: SettingsPage(initialPage: 5)),
      Expanded(child: DownloadingPage()),
    ]))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('download-queue-entry')));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadQueuePanel), findsNWidgets(2));
    for (final (key, index, expected) in [
      ('download-wifi-only', 112, true),
      ('download-continue-on-item-error', 111, false)
    ]) {
      final tiles = find.byKey(Key(key));
      await tester.ensureVisible(tiles.last);
      await tester.pumpAndSettle();
      await tester.tap(tiles.last);
      await tester.pump();
      expect(appdata.settings[index], expected ? '1' : '0');
      expect(tester.widgetList<SwitchListTile>(tiles).map((tile) => tile.value),
          [expected, expected]);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DownloadQueuePanel), findsOneWidget);
  });

  testWidgets(
      'system back returns narrow settings to the category list before leaving',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> openSettings() async {
      await tester.tap(find.text('open-settings'));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('settings-page-body-5')), findsOneWidget);
    }

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SettingsPage(initialPage: 5),
              ),
            ),
            child: const Text('open-settings'),
          ),
        ),
      ),
    ));

    // System back returns to the category list, not out of settings.
    await openSettings();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-page-body-5')), findsNothing);
    expect(find.text('open-settings'), findsNothing);

    // A second system back leaves the settings route.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('open-settings'), findsOneWidget);

    // The back button stays pinned and tappable after scrolling down.
    await openSettings();
    final appBar = tester.widget<SliverAppBar>(find.byType(SliverAppBar));
    expect(appBar.pinned, isTrue);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await tester.pumpAndSettle();
    final back = find.descendant(
        of: find.byType(SliverAppBar),
        matching: find.widgetWithIcon(IconButton, Icons.arrow_back));
    expect(back, findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-page-body-5')), findsNothing);
  });

  test('application files has a real app/data search target', () {
    for (final query in ['应用文件', '占用统计', 'files']) {
      final result =
          searchSettings(query, entries: settingsSearchIndexForTesting)
              .singleWhere((entry) => entry.title == '应用文件');
      expect(result.category, 5);
      expect(result.section, '文件与缓存');
    }
  });

  testWidgets('app files opens through settings without initializing downloads',
      (tester) async {
    final previousDownloadManager = DownloadManager.cache;
    await tester.runAsync(() =>
        File('${root.path}/settings').writeAsString('synthetic settings'));
    await tester
        .pumpWidget(const MaterialApp(home: SettingsPage(initialPage: 5)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('应用文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用文件'));
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (find.byType(AppFilesManagerPage).evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
    });
    await tester.pumpAndSettle();
    expect(find.byType(AppFilesManagerPage), findsOneWidget);
    expect(DownloadManager.cache, same(previousDownloadManager));
    await tester.scrollUntilVisible(find.text('settings'), 120,
        scrollable: find.descendant(
            of: find.byType(ListView), matching: find.byType(Scrollable)));
    await tester.pumpAndSettle();
    expect(find.text('settings'), findsOneWidget);
    await tester.tap(find.text('settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开应用设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
        await tester
            .runAsync(() => File('${root.path}/settings').readAsString()),
        'synthetic settings');
  });

  test('data management category sits above APP and owns the four data actions',
      () {
    expect(settingsSearchCategories,
        ['浏览', '聚合源', '阅读', '外观', '本地收藏', '数据与下载', '应用与安全', '网络与调试', '关于']);
    for (final (title, category, section) in [
      ('下载并行', 5, '下载与队列'),
      ('语言', 3, '语言与界面'),
      ('应用日志', 7, '诊断与调试'),
      ('MCP 调试', 7, '诊断与调试'),
      ('版本历史', 6, '应用更新')
    ]) {
      final entry =
          settingsSearchIndexForTesting.singleWhere((e) => e.title == title);
      expect((entry.category, entry.section), (category, section));
    }
    for (final title in ['删除所有数据', '导出用户数据', '导入用户数据', 'WebDAV 数据同步']) {
      final result =
          searchSettings(title, entries: settingsSearchIndexForTesting);
      expect(result.where((e) => e.category == 5), hasLength(1), reason: title);
      expect(result.where((e) => e.title == title && e.category == 6), isEmpty);
    }
  });

  testWidgets(
      'APP page hides data transfer buttons while Data Management shows them',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(MaterialApp(
        home: SettingsPage(key: const ValueKey('app-tab'), initialPage: 6)));
    await tester.pumpAndSettle();
    for (final title in ['删除所有数据', '导出用户数据', '导入用户数据', 'WebDAV 数据同步']) {
      expect(find.text(title), findsNothing,
          reason: 'APP should not show $title');
    }
    expect(find.text('应用文件'), findsNothing);
    expect(find.text('版本历史'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
        home: SettingsPage(key: const ValueKey('data-tab'), initialPage: 5)));
    await tester.pumpAndSettle();
    for (final title in ['删除所有数据', '导出用户数据', '导入用户数据', 'WebDAV 数据同步']) {
      expect(find.text(title), findsOneWidget,
          reason: 'Data management should show $title');
    }
    expect(tester.takeException(), isNull);
  });

  test('source groups match search paths and removed actions stay absent', () {
    appdata.settings[82] = '111111';
    expect(settingsSearchCategories[1], '聚合源');
    expect(searchSettings('在线源').single.section, '添加聚合源');
    expect(searchSettings('删除 cookie'), isEmpty);
    expect(searchSettings('默认排除标签').single.section, 'nhentai');
  });

  test('duplicate target occurrence follows currently available settings', () {
    final entries = settingsSearchIndexForTesting;
    appdata.settings[82] = '000001';
    var result = searchSettings('nhentai', entries: entries).singleWhere(
      (entry) => entry.title == '点标签时叠加到当前标签' && entry.section == 'nhentai',
    );
    expect(result.occurrence, 0);

    appdata.settings[82] = '010001';
    result = searchSettings('nhentai', entries: entries).singleWhere(
      (entry) => entry.title == '点标签时叠加到当前标签' && entry.section == 'nhentai',
    );
    expect(result.occurrence, 1);
  });

  test('disabled source and platform-only settings are not returned', () {
    final entries = settingsSearchIndexForTesting;
    appdata.settings[82] = '000000';
    expect(searchSettings('默认排除标签', entries: entries), isEmpty);
    expect(
      searchSettings('使用音量键翻页', entries: entries).isNotEmpty,
      App.isAndroid,
    );
    expect(searchSettings('隐藏阈值', entries: entries), isEmpty);

    appdata.settings[100] = jsonEncode({
      'version': 1,
      'enabled': true,
      'threshold': 80,
    });
    expect(searchSettings('隐藏阈值', entries: entries), hasLength(1));

    appdata.settings[32] = '1';
    expect(searchSettings('纯黑色模式', entries: entries), isEmpty);
    expect(searchSettings('设置下载目录', entries: entries).isNotEmpty,
        App.isAndroid || App.isDesktop);
    expect(
        searchSettings('高刷新率模式', entries: entries).isNotEmpty, App.isAndroid);
    expect(searchSettings('显示时间和电量', entries: entries), isEmpty);
    expect(searchSettings('限制图片最大显示宽度', entries: entries), isEmpty);
  });

  for (final locale in ['cn', 'tw', 'en']) {
    testWidgets('all visible indexed settings resolve on real pages ($locale)',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      appdata.settings[50] = locale;
      appdata.settings[82] = '111111';
      appdata.settings[100] = jsonEncode({
        'version': 1,
        'enabled': true,
        'threshold': 80,
      });
      ComicSource.sources = List.of(ComicSource.builtIn);
      for (var category = 0;
          category < settingsSearchCategories.length;
          category++) {
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: SettingsPage(
              key: ValueKey('page-$locale-$category'), initialPage: category),
        ));
        await tester.pumpAndSettle();
        final page = tester
            .element(find.byKey(ValueKey('settings-page-body-$category')));
        final entries = searchSettings(settingsSearchCategories[category])
            .where((entry) => entry.category == category);
        expect(entries, isNotEmpty);
        for (final entry in entries) {
          expect(findSettingsSearchTarget(page, entry), isNotNull,
              reason: '$locale: ${entry.path} / ${entry.title}');
        }
        final controls = find.descendant(
          of: find.byKey(ValueKey('settings-page-body-$category')),
          matching: find.byWidgetPredicate((widget) =>
              widget is ListTile &&
              (widget.onTap != null || widget.trailing != null)),
        );
        for (final element in controls.evaluate()) {
          final tile = element.widget as ListTile;
          final title = tile.title;
          final label = title is Text
              ? title.data
              : title is Row
                  ? title.children.whereType<Text>().firstOrNull?.data
                  : null;
          if (label == null) continue;
          expect(
              entries.any((entry) =>
                  entry.targetKey == tile.key && tile.key != null ||
                  (entry.targetText?.call() ?? entry.title.tl) == label),
              isTrue,
              reason: '$locale: unindexed control $category / $label');
        }
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('search availability refreshes when visible settings change',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage()));
    final field = find.byKey(const ValueKey('settings-search-field'));
    await tester.enterText(field, '隐藏阈值');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的设置'), findsOneWidget);
    appdata.settings[100] = jsonEncode({
      'version': 1,
      'enabled': true,
      'threshold': 80,
    });
    ReaderSettings.instance.restored();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-search-0-内容筛选-隐藏阈值-0')),
        findsOneWidget);
    appdata.settings[100] = '';
    ReaderSettings.instance.restored();
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('duplicate source setting opens the actual NH control',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[82] = '010001';
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage()));
    await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')), '点标签');
    await tester.pumpAndSettle();
    final entry = searchSettings('点标签')
        .singleWhere((entry) => entry.section == 'nhentai');
    final result = find.byKey(ValueKey(
        'settings-search-1-nhentai-${entry.title}-${entry.occurrence}'));
    await tester.tap(result);
    await tester.pumpAndSettle();
    final page =
        tester.element(find.byKey(const ValueKey('settings-page-body-1')));
    final target = findSettingsSearchTarget(page, entry)!;
    expect(entry.targetKey, const ValueKey('settings-nh-tag-stack'));
    final nhControl = find.byKey(entry.targetKey!);
    expect(target, same(tester.element(nhControl)));
    final rect = tester.getRect(nhControl);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThan(tester.view.physicalSize.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom sources with identical names use stable keys',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[82] = '000000';
    ComicSource.sources = [
      for (final key in ['custom-a', 'custom-b'])
        ComicSource.named(
            name: 'Same name',
            key: key,
            filePath: '$key.js',
            version: '1.0.0',
            url: 'https://example.test/$key.js'),
    ];
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage()));
    final field = find.byKey(const ValueKey('settings-search-field'));
    await tester.enterText(field, 'custom-b');
    await tester.pumpAndSettle();
    final entry = searchSettings('custom-b').single;
    await tester.tap(find.byKey(ValueKey(
        'settings-search-1-custom-b-${entry.title}-${entry.occurrence}')));
    await tester.pumpAndSettle();
    final page =
        tester.element(find.byKey(const ValueKey('settings-page-body-1')));
    expect(findSettingsSearchTarget(page, entry),
        same(tester.element(find.byKey(entry.targetKey!))));
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling a source refreshes search and duplicate navigation',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[82] = '010001';
    ComicSource.sources = ComicSource.builtIn
        .where((source) => ['ehentai', 'nhentai'].contains(source.key))
        .toList();
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage(initialPage: 1)));
    await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')), '点标签');
    await tester.pumpAndSettle();
    expect(searchSettings('点标签'), hasLength(2));
    final switchFinder = find.descendant(
        of: find.byKey(const ValueKey('settings-built-in-source-ehentai')),
        matching: find.byType(Switch));
    await tester.runAsync(() => tester.tap(switchFinder));
    for (var attempt = 0;
        attempt < 100 && ComicSource.find('ehentai') != null;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final entry = searchSettings('点标签').single;
    expect(entry.section, 'nhentai');
    expect(entry.occurrence, 0);
    expect(entry.targetKey, const ValueKey('settings-nh-tag-stack'));
    final result = find.byKey(ValueKey(
        'settings-search-1-nhentai-${entry.title}-${entry.occurrence}'));
    expect(result, findsOneWidget);
    await tester.tap(result);
    await tester.pumpAndSettle();
    final page =
        tester.element(find.byKey(const ValueKey('settings-page-body-1')));
    final target = findSettingsSearchTarget(page, entry)!;
    final nhControl = find.byKey(entry.targetKey!);
    expect(target, same(tester.element(nhControl)));
    final rect = tester.getRect(nhControl);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThan(tester.view.physicalSize.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow search results fit with large text', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[50] = 'en';
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!),
      home: const SettingsPage(),
    ));
    await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')), '已加载评论');
    await tester.pumpAndSettle();
    final result =
        find.byKey(const ValueKey('settings-search-5-文件与缓存-自动保存评论-0'));
    expect(result, findsOneWidget);
    final label = find.descendant(
        of: result, matching: find.text('Automatically save comments'));
    expect(label, findsOneWidget);
    final rect = tester.getRect(label);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });

  testWidgets('search opens the category and scrolls to the setting',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage()));
    await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')), '使用深色背景');
    await tester.pumpAndSettle();
    final result =
        find.byKey(const ValueKey('settings-search-2-屏幕与图片-使用深色背景-0'));
    expect(result, findsOneWidget);

    await tester.tap(result);
    await tester.pumpAndSettle();

    final page = find.byKey(const ValueKey('settings-page-body-2'));
    final target = find.descendant(
      of: page,
      matching: find.text('使用深色背景'),
    );
    expect(target, findsOneWidget);
    final rect = tester.getRect(target);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThan(tester.view.physicalSize.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty state and clear action restore settings categories',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const SettingsPage()));
    await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')), 'no-such-setting');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的设置'), findsOneWidget);

    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(find.text('浏览'), findsOneWidget);
    expect(find.text('没有匹配的设置'), findsNothing);
  });

  testWidgets('target lookup selects the requested duplicate title',
      (tester) async {
    final pageKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: SingleChildScrollView(
          child: KeyedSubtree(
            key: pageKey,
            child: const Column(
              children: [
                Text('Duplicate setting'),
                SizedBox(height: 900),
                Text('Duplicate setting'),
              ],
            ),
          ),
        ),
      ),
    ));

    const entry = SettingsSearchEntry(
      title: 'Duplicate setting',
      category: 0,
      occurrence: 1,
    );
    final target = findSettingsSearchTarget(pageKey.currentContext!, entry);
    expect(target, same(tester.element(find.text('Duplicate setting').last)));
    await Scrollable.ensureVisible(target!, duration: Duration.zero);
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.text('Duplicate setting').last);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThan(tester.view.physicalSize.height));
  });

  testWidgets(
      'WebDAV dialog saves settings without forcing upload and hides password',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final previousSettings = List<String>.from(appdata.settings);
    addTearDown(() {
      appdata.settings.setAll(0, previousSettings);
    });
    appdata.settings[45] = '';

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => unawaited(syncDataSettings(context)),
            child: const Text('open-webdav'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open-webdav'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text('WebDAV 数据同步'), findsOneWidget);
    expect(find.byKey(const Key('webdav-save-button')), findsOneWidget);
    expect(find.byKey(const Key('webdav-upload-button')), findsOneWidget);
    expect(find.byKey(const Key('webdav-download-button')), findsOneWidget);

    // Password field is obscured by default and toggled by visibility icon.
    TextField pwdField = tester
        .widget<TextField>(find.byKey(const Key('webdav-password-field')));
    expect(pwdField.obscureText, isTrue);

    // Invalid URL scheme is rejected with inline message and dialog stays open.
    await tester.enterText(
        find.byKey(const Key('webdav-url-field')), 'ftp://bad.example');
    await tester.tap(find.byKey(const Key('webdav-save-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('http://'), findsWidgets);
    expect(find.text('WebDAV 数据同步'), findsOneWidget);

    // Leaving URL empty saves without network and closes the dialog.
    await tester.runAsync(() async {
      await tester.enterText(find.byKey(const Key('webdav-url-field')), '');
      await tester.tap(find.byKey(const Key('webdav-save-button')));
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
        if (find.text('WebDAV 数据同步').evaluate().isEmpty) break;
      }
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('WebDAV 数据同步'), findsNothing);
    expect(appdata.settings[45], '');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'favorites bottom tab supports long-press shortcuts to open folder picker',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final oldFirstUse = List<String>.from(appdata.firstUse);
    final oldSettings = List<String>.from(appdata.settings);
    addTearDown(() {
      appdata.firstUse.setAll(0, oldFirstUse);
      appdata.settings.setAll(0, oldSettings);
    });
    appdata.firstUse[3] = '1';
    appdata.settings[2] = '0';
    appdata.settings[23] = '0';
    appdata.settings[61] = '0';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(MaterialApp(
      key: const ValueKey('fav-long-press'),
      navigatorKey: App.navigatorKey,
      home: const MainPage(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Bottom index 1 is favorites in [我, 收藏, 探索, 分类, 设置].
    await tester.longPress(find.byKey(const Key('bottom-pane-1')));
    await tester.pumpAndSettle();
    expect(find.text('选择收藏夹'), findsOneWidget);

    // Close the popup via its close action so no folder database is required.
    await tester.tap(find.widgetWithIcon(IconButton, Icons.close).last);
    await tester.pumpAndSettle();
    expect(find.text('选择收藏夹'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'WebDAV lightning button tests connection with timeout and closes transport',
      (tester) async {
    final previousFactory = Webdav.transportFactory;
    final transport = _FakeTestTransport();
    Webdav.transportFactory = (_) => transport;
    addTearDown(() {
      Webdav.transportFactory = previousFactory;
    });

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => unawaited(syncDataSettings(context)),
            child: const Text('open-webdav-test'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open-webdav-test'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byKey(const Key('webdav-url-field')), 'https://dav.example.com/');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('webdav-test-button')));
      await tester.pump();
      expect(transport.listCalls, 1);
      await Future<void>.delayed(const Duration(milliseconds: 2700));
      await tester.pump();
    });
    expect(transport.closed, isTrue);
    expect(tester.takeException(), isNull);
  });
}

class _FakeTestTransport extends _StallingSyncTransport {
  _FakeTestTransport() : super(Future.value());

  int listCalls = 0;
  bool closed = false;

  @override
  Future<List<String>> list() async {
    listCalls++;
    return const [];
  }

  @override
  void close() {
    closed = true;
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/pages/settings/app_files_page.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/tools/translations.dart';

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

  test('application files has a real app/data search target', () {
    for (final query in ['应用文件', '占用统计', 'files']) {
      final result =
          searchSettings(query, entries: settingsSearchIndexForTesting)
              .singleWhere((entry) => entry.title == '应用文件');
      expect(result.category, 5);
      expect(result.section, '数据');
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
    expect(find.byKey(const ValueKey('settings-search-0-null-隐藏阈值-0')),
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
        find.byKey(const ValueKey('settings-search-5-null-自动保存评论-0'));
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
        find.byKey(const ValueKey('settings-search-2-null-使用深色背景-0'));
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
}

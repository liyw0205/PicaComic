import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/pages/history_page.dart';
import 'package:pica_comic/pages/me_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _Images extends Fake implements ImageManager {
  final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');

  @override
  Stream<DownloadProgress> getImage(String url,
          [Map<String, String>? headers]) =>
      Stream.value(DownloadProgress(1, 1, url, '', png));

  @override
  Stream<DownloadProgress> getCustomThumbnail(String url, String sourceKey,
          [Map<String, String>? headers]) =>
      getImage(url, headers);
}

class _Store extends HistoryManager {
  _Store() : super.create();
  Completer<void>? deletionGate;
  bool failDelete = false;
  int deletes = 0;

  @override
  Future<void> removeBrowsingHistory(History history) async {
    deletes++;
    await deletionGate?.future;
    if (failDelete) throw StateError('injected delete failure');
    await super.removeBrowsingHistory(history);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late _Store store;
  late String previousDownloadPath;
  late String previousSync;
  late HistoryManager? previousStore;
  late HistoryManager previousAppHistory;
  late ImageManager? previousImages;
  late List<ComicSource> previousSources;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-browsing-page-');
    App.dataPath = root.path;
    previousDownloadPath = appdata.settings[22];
    appdata.settings[22] = '${root.path}/downloads';
    await DownloadManager().init();
  });

  setUp(() async {
    previousStore = HistoryManager.cache;
    previousAppHistory = appdata.history;
    previousImages = ImageManager.cache;
    previousSync = appdata.settings[45];
    previousSources = ComicSource.sources;
    appdata.settings[45] = '';
    ComicSource.sources = [];
    store = _Store();
    HistoryManager.cache = store;
    appdata.history = store;
    ImageManager.cache = _Images();
    await store.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    await store.clearHistory();
    await store.clearBrowsingHistory();
    await store.addHistory(History(const HistoryType(99), DateTime(2020),
        'Read comic', '', 'read-cover', 3, 17, 'read'));
    await store.addBrowsingHistory(History(
        const HistoryType(99),
        DateTime(2026),
        'Unread comic',
        'Browse author',
        'unread-cover',
        0,
        0,
        'unread'));
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    HistoryManager.cache = previousStore;
    appdata.history = previousAppHistory;
    ImageManager.cache = previousImages;
    ComicSource.sources = previousSources;
    appdata.settings[45] = previousSync;
  });

  tearDownAll(() async {
    await DownloadManager().dispose();
    DownloadManager().path = null;
    appdata.settings[22] = previousDownloadPath;
    await root.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester, {bool browsing = true}) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: HistoryPage(browsing: browsing),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'browse list includes unread details while reading history excludes them',
      (tester) async {
    await open(tester);
    expect(find.text('浏览记录(2)'), findsOneWidget);
    expect(find.text('Unread comic'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester, browsing: false);
    expect(find.text('历史记录(1)'), findsOneWidget);
    expect(find.text('Unread comic'), findsNothing);
    expect(find.text('Read comic'), findsOneWidget);
  });

  testWidgets('browse search and clear only affect browse records',
      (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'unread');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('Unread comic'), findsOneWidget);
    expect(find.text('Read comic'), findsNothing);
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(find.text('要清除浏览记录吗?'), findsOneWidget);
    final clear = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '清除'))
        .onPressed!;
    await tester.runAsync(() async => clear());
    await tester.pumpAndSettle();
    expect(store.count(browsing: true), 0);
    expect(store.findSync('read')!.page, 17);
    expect(find.text('暂无记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('history filter separates comics and videos evenly',
      (tester) async {
    await tester.runAsync(() async {
      await store.addBrowsingHistory(History(
          const HistoryType(missavSourceId),
          DateTime(2026, 1, 2),
          'Video record',
          '',
          'video-cover',
          0,
          0,
          'video-target'));
    });
    await open(tester);
    expect(find.text('浏览记录(3)'), findsOneWidget);
    expect(find.text('Unread comic'), findsOneWidget);
    expect(find.text('Video record'), findsOneWidget);
    await tester.tap(find.text('视频'));
    await tester.pumpAndSettle();
    expect(find.text('Video record'), findsOneWidget);
    expect(find.text('Unread comic'), findsNothing);
    expect(find.text('Read comic'), findsNothing);
    expect(find.text('浏览记录(1)'), findsOneWidget);
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(find.text('Video record'), findsNothing);
    expect(find.text('Unread comic'), findsOneWidget);
    expect(find.text('Read comic'), findsOneWidget);
    expect(find.text('浏览记录(2)'), findsOneWidget);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.text('Video record'), findsOneWidget);
    expect(find.text('Unread comic'), findsOneWidget);
    expect(find.text('浏览记录(3)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());

    await open(tester, browsing: false);
    expect(find.text('历史记录(1)'), findsOneWidget);
    expect(find.byKey(const Key('history-kind-filter')), findsOneWidget);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('漫画'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('browse deletion waits and prevents duplicate submissions',
      (tester) async {
    await open(tester);
    await tester.longPress(find.text('Unread comic'));
    await tester.pumpAndSettle();
    expect(find.text('要删除这条浏览记录吗'), findsOneWidget);
    store.deletionGate = Completer<void>();
    final submit = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '删除'))
        .onPressed!;
    await tester.runAsync(() async => submit());
    await tester.pump();
    expect(store.count(browsing: true), 2);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.runAsync(() async => submit());
    expect(store.deletes, 1);
    await tester.runAsync(() async {
      store.deletionGate!.complete();
      await DataMaintenance.waitForIdle();
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('浏览记录(1)'), findsOneWidget);
    expect(store.count(), 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed browse deletion keeps record and allows retry',
      (tester) async {
    await open(tester);
    await tester.longPress(find.text('Unread comic'));
    await tester.pumpAndSettle();
    store.failDelete = true;
    await tester.runAsync(() async {
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '删除'))
          .onPressed!();
    });
    await tester.pumpAndSettle();
    expect(find.text('操作失败'), findsOneWidget);
    expect(store.count(browsing: true), 2);
    store.failDelete = false;
    await tester.runAsync(() async {
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '删除'))
          .onPressed!();
      await DataMaintenance.waitForIdle();
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Unread comic'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'opening a browse item navigates to its source and reloads order on return',
      (tester) async {
    final opened = <String>[];
    final source = ComicSource.named(
      name: 'Fixture source',
      key: 'browse-fixture',
      filePath: 'built-in',
      comicPageBuilder: (context, id, cover) {
        opened.add(id);
        return Scaffold(appBar: AppBar(title: Text('Detail $id')));
      },
    );
    ComicSource.sources = [source];
    final type = HistoryType(source.intKey);
    await tester.runAsync(() async {
      await store.clearBrowsingHistory();
      await store.addBrowsingHistory(
          History(type, DateTime(2026), 'Newest', '', 'cover', 0, 0, 'newest'));
      await store.addBrowsingHistory(
          History(type, DateTime(2025), 'Older', '', 'cover', 0, 0, 'older'));
    });
    await open(tester);
    await tester.tap(find.text('Older'));
    await tester.pumpAndSettle();
    expect(opened, contains('older'));
    expect(find.text('Detail older'), findsOneWidget);
    await tester.runAsync(() => store.addBrowsingHistory(History(
        type, DateTime(2027), 'Older refreshed', '', 'cover', 0, 0, 'older')));
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Older refreshed'), findsOneWidget);
    expect(find.text('Older'), findsNothing);
    final tiles = tester
        .widgetList<NormalComicTile>(find.byType(NormalComicTile))
        .toList();
    expect(tiles.first.name, 'Older refreshed');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [const Size(360, 800), const Size(1280, 900)]) {
    testWidgets('me browse entry refreshes and navigates at $size',
        (tester) async {
      tester.view.resetPhysicalSize();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(body: MePage()),
      ));
      await tester.pumpAndSettle();
      expect(find.text('历史记录(1)'), findsOneWidget);
      expect(find.text('浏览记录(2)'), findsOneWidget);
      await tester.runAsync(() => store.addBrowsingHistory(History(
          const HistoryType(99),
          DateTime(2026),
          'Another',
          '',
          'cover',
          0,
          0,
          'another')));
      await tester.pump();
      expect(find.text('浏览记录(3)'), findsOneWidget);
      expect(find.text('历史记录(1)'), findsOneWidget);
      await tester.tap(find.text('浏览记录(3)'));
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<BrowsingHistoryPage>(find.byType(BrowsingHistoryPage))
              .browsing,
          isTrue);
      expect(find.text('Unread comic'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

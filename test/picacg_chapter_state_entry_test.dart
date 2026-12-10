import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/ocr_types.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/picacg/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/follow_update_reader.dart';
import 'package:pica_comic/pages/reader/history_widget_reader.dart';
import 'package:pica_comic/tools/translations.dart';

const _url = 'https://fixture.test/chapter-state-page.png';
const _ids = ['one', 'two', 'three'];
const _names = ['Same', 'Same', 'Third'];
const _key = (source: 'picacg', id: 'book');

class _Network extends PicacgNetwork {
  _Network() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);
  final stableLoads = <String>[];
  final legacyLoads = <int>[];

  @override
  Future<Res<List<String>>> getComicContentForChapter(
      String id, String chapterId, int order) async {
    stableLoads.add(chapterId);
    return const Res([_url]);
  }

  @override
  Future<Res<List<String>>> getComicContent(String id, int index,
      {String? expectedChapterId}) async {
    legacyLoads.add(index);
    return const Res([_url]);
  }
}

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

FollowUpdateSnapshot _snapshot(List<String> ids) => FollowUpdateSnapshot(
    sourceKey: 'picacg',
    comicId: 'book',
    title: 'Book',
    cover: '',
    chapters: ids.indexed
        .map((e) => FollowUpdateChapter(
            id: e.$2, title: _names[e.$1], readerEpisode: e.$1 + 1))
        .toList());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, temp;
  late _Store store;
  late _History history;
  late _Network network;
  late List<ComicSource> oldSources;
  late PicacgNetwork? oldNetwork;
  late PicacgComicPage ordinary;
  late ComicPageLogic<ComicItem> ordinaryLogic;
  late Uint8List png;
  var imageRequests = 0;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('picacg-chapter-entry-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
    SecretStoreRegistry.configure(MemorySecretStore());
    SingleInstanceCookieJar('${root.path}/cookies.sqlite');
    ImageManager().dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        imageRequests++;
        handler.reject(DioException(
            requestOptions: options,
            error: StateError('Cached fixture must not request an image')));
      },
    ));
    png = image.encodePng(image.Image(width: 12, height: 16));
    await CacheManager().writeCache(_url, png);
  });
  tearDownAll(() async {
    ReaderTranslationTasks.queue.dispose();
    PageTranslation.instance.close();
    ImageManager.cache?.dio.close(force: true);
    ImageManager.cache = null;
    SingleInstanceCookieJar.instance?.dispose();
    SingleInstanceCookieJar.instance = null;
    await CacheManager().clear();
    CacheManager.instance = null;
    await root.delete(recursive: true);
  });
  setUp(() async {
    imageRequests = 0;
    temp = await root.createTemp('case-');
    appdata = Appdata();
    appdata.settings[9] = '1';
    appdata.settings[28] = '0';
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false);
    history = _History();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${temp.path}/history', importLegacy: false);
    oldSources = ComicSource.sources;
    ComicSource.sources = [
      ComicSource.named(
          name: 'Pica fixture', key: 'picacg', filePath: 'fixture.js')
    ];
    oldNetwork = PicacgNetwork.cache;
    network = _Network();
    PicacgNetwork.cache = network;
    final comic = ComicItem(
        Profile('creator', '', '', 0, 1, 'Creator', '', null, null, null),
        'Book',
        '',
        '',
        '',
        '',
        [],
        [],
        0,
        0,
        false,
        false,
        3,
        'book',
        3,
        '',
        _names,
        [],
        chapterIds: _ids);
    ordinary = const PicacgComicPage('book', '');
    ordinaryLogic = StateController.put(
        ComicPageLogic<ComicItem>()
          ..data = comic
          ..loading = false,
        tag: ordinary.tag);
  });
  tearDown(() async {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic != null) {
      logic.releaseImageTasks();
      await logic.readerImages.waitForIdle();
      logic.clearPhotoViewControllers();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
    }
    await ReaderTranslationTasks.queue.clear();
    await DataMaintenance.waitForIdle();
    ordinaryLogic.controller.dispose();
    StateController.remove<ComicPageLogic<ComicItem>>(ordinary.tag);
    history.close();
    HistoryManager.cache = null;
    store.close();
    LocalFavoritesManager.cache = null;
    PicacgNetwork.cache = oldNetwork;
    ComicSource.sources = oldSources;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await temp.delete(recursive: true);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<ChapterReadScope> manualUnread(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: Builder(
                builder: (context) => CustomScrollView(
                    slivers: [...ordinary.buildEpisodeInfo(context)])))));
    final scope = ordinary.translationBook!.chapterReadScope!;
    await tester.tap(find.byTooltip('章节状态'));
    await flush(tester);
    await tester.tap(find.text('未读'));
    await flush(tester);
    await tester.tap(find.text('全部未读'));
    await flush(tester);
    expect(store.chapterReadOverrides(scope), {0: false, 1: false, 2: false});
    expect(history.getAll(), isEmpty);
    expect(history.count(browsing: true), 0);
    return scope;
  }

  Future<ComicReadingPage> render(WidgetTester tester, ReadingData data,
      {int order = 1}) async {
    final page = ComicReadingPage(data, 1, order);
    final logic = StateController.find<ComicReadingPageLogic>();
    await tester.runAsync(() => page.loadInfo(logic));
    // Start cache IO and decoding in the real async zone, not the fake clock.
    await tester.runAsync(() => tester.pumpWidget(MaterialApp(
          navigatorKey: App.navigatorKey,
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: StateBuilder<ComicReadingPageLogic>(
            init: logic,
            builder: (value) => Scaffold(
              body: Builder(
                builder: (context) => value.isLoading || value.urls.isEmpty
                    ? const SizedBox()
                    : Stack(
                        children: [
                          page.buildComicView(value, context, data.id)
                        ],
                      ),
              ),
            ),
          ),
        )));
    await flush(tester);
    await tester.runAsync(() => logic.readerImages.waitForIdle());
    await tester.pump();
    expect(logic.urls, [_url]);
    final decoded = find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null);
    expect(decoded, findsOneWidget);
    final rendered = tester.widget<RawImage>(decoded).image!;
    expect(rendered.width, 12);
    expect(rendered.height, 16);
    expect(imageRequests, 0);
    expect(tester.takeException(), isNull);
    return page;
  }

  testWidgets(
      'ordinary manual unread is overridden by actual follow-up reading',
      (tester) async {
    final chapterScope = await manualUnread(tester);
    store.createFolder('works');
    await tester.runAsync(() async {
      await store.addComic(
          'works',
          FavoriteItem(
              target: 'book',
              type: FavoriteType.picacg,
              name: 'Book',
              author: '',
              tags: [],
              coverPath: ''),
          null,
          false);
    });
    final followScope = store.followUpdateScope('works');
    await tester.runAsync(() async {
      await store.applyFollowUpdateCheck(followScope, _key,
          snapshot: _snapshot(['one']));
      await store.applyFollowUpdateCheck(followScope, _key,
          snapshot: _snapshot(_ids));
    });
    final token = store.followUpdateRecord(_key)!.notificationToken!;
    final result = await tester.runAsync(() =>
        FollowUpdateReader(load: (_) async => Res(_snapshot(_ids))).prepare(
            store: store,
            scope: followScope,
            key: _key,
            token: token,
            chapterId: 'two',
            isCurrent: () => true));
    expect(result!.error, isFalse, reason: result.errorMessage);
    final session = result.data;
    expect(
        session.data.chapterReadScope!.chapterKeys, chapterScope.chapterKeys);
    await tester.runAsync(() => session.prepareHistory());
    await render(tester, session.data, order: session.episode);
    expect(network.stableLoads, ['two']);
    expect(store.chapterReadOverrides(chapterScope),
        {0: false, 1: true, 2: false});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ordinary manual unread is overridden by actual widget reading',
      (tester) async {
    final chapterScope = await manualUnread(tester);
    await tester.runAsync(() => history.addHistory(History(
        HistoryType.picacg, DateTime(2026), 'Book', '', '', 3, 1, 'book')));
    final result = await tester.runAsync(() => HistoryWidgetReader(
            loadChapters: (_, __) async => Res(_snapshot(_ids)))
        .prepare(
            HistoryWidgetIdentity(type: 0, sourceKey: 'picacg', target: 'book'),
            isCurrent: () => true));
    expect(result!.error, isFalse, reason: result.errorMessage);
    final session = result.data;
    addTearDown(session.close);
    expect(
        session.data.chapterReadScope!.chapterKeys, chapterScope.chapterKeys);
    await render(tester, session.data, order: session.position()!.ep);
    expect(network.stableLoads, ['three']);
    expect(store.chapterReadOverrides(chapterScope),
        {0: false, 1: false, 2: true});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('repeated legacy titles keep their menu and last chapter',
      (tester) async {
    final data = PicacgReadingData('Book', 'book', _names);
    final page = await render(tester, data);
    final logic = StateController.find<ComicReadingPageLogic>();
    await tester.runAsync(() async {
      unawaited(showDialog<void>(
          context: App.globalContext!,
          builder: (_) => Dialog(child: EpsView(data))));
    });
    await tester.pumpAndSettle();
    expect(find.text('Same'), findsNWidgets(2));
    expect(find.text('Third'), findsOneWidget);
    await tester.tap(find.text('Third'));
    await flush(tester);
    expect(logic.order, 3);
    await tester.runAsync(() => page.loadInfo(logic));
    await flush(tester);
    expect(network.legacyLoads, [1, 3]);
    expect(
        store.chapterReadOverrides(data.chapterReadScope!), {0: true, 2: true});
    expect(
        find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.image != null),
        findsOneWidget);
    expect(imageRequests, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final stable in [false, true]) {
    test(
        'reopened translation preserves duplicate title identities, stable=$stable',
        () async {
      final data = PicacgReadingData('Book', 'book', _names,
          chapterIds: stable ? _ids : null);
      final identity = data.translationPage(3, 0);
      final seed = PageTranslation(
          '${root.path}/page_translation.db',
          (_) async => [
                TextBlock(
                    rect: const PixelRect(1, 1, 10, 12),
                    lines: [],
                    text: 'Hello',
                    vertical: false,
                    background: 0xffffff,
                    foreground: 0)
              ]);
      await seed.translate(
          identity, 'English', () async => png, (_) async => ['Seed']);
      seed.close();
      const config = TranslationConfig(
          'https://fixture.test', '', 'fixture-key', 'English',
          service: TranslationService.script,
          profileId: 'fixture',
          script:
              'function translate({texts}) { return {texts:texts.map(t => "Restored: " + t)}; }');
      await config.save();
      final queue = ReaderTranslationTasks.queue;
      ReaderTranslationTasks.enqueue(data, 3, 1, config);
      queue.pause(queue.list().single.id);
      await queue.idle;
      final reopened = ChapterTasks(ReaderTranslationTasks.path,
          (_) => throw StateError('Only the production prepare may run'));
      try {
        final task = reopened.list().single;
        final process = await queue.prepare(task);
        await process(0, () {});
        final entry = PageTranslation.instance
            .libraryEntries()
            .singleWhere((entry) => entry.scriptDigest == config.scriptDigest);
        expect(entry.page, identity);
        expect(entry.blocks.single.translation, 'Restored: Hello');
        expect(task.context['book']['eps'].values, _names);
        expect(task.context['book']['chapterIds'], stable ? _ids : isNull);
        expect(stable ? network.stableLoads : network.legacyLoads,
            stable ? ['three'] : [3]);
      } finally {
        reopened.dispose();
      }
    });
  }
}

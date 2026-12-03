import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/pages/image_favorites.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _Routes extends NavigatorObserver {
  Route<dynamic>? latest;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    latest = route;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, media;
  late LocalLibrary library;
  late String oldMode, oldSync;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('local-favorites-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
    library = LocalLibrary.instance;
  });
  setUp(() async {
    media = await root.createTemp('Book-');
    final chapter = await Directory('${media.path}/2').create();
    for (final page in ['2', '10']) {
      await File('${chapter.path}/$page.png')
          .writeAsBytes(image.encodePng(image.Image(width: 8, height: 8)));
    }
    oldMode = appdata.settings[9];
    oldSync = appdata.settings[45];
    appdata.settings[9] = '1';
    appdata.settings[45] = '';
    await HistoryManager().init(importLegacy: false);
  });

  Future<void> release() async {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;
    logic.releaseImageTasks();
    await logic.readerImages.waitForIdle();
    logic.pageController.dispose();
    logic.scrollController.dispose();
    logic.focusNode.dispose();
    logic.clearPhotoViewControllers();
    StateController.remove<ComicReadingPageLogic>();
  }

  tearDown(() async {
    hideAllMessages();
    await release();
    await DataMaintenance.waitForIdle();
    for (final item in library.index.roots) {
      await library.index.remove(item.id);
    }
    HistoryManager().close();
    await File('${root.path}/history.db').delete();
    appdata.settings[9] = oldMode;
    appdata.settings[45] = oldSync;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await media.delete(recursive: true);
  });
  tearDownAll(() async {
    library.images.close();
    library.index.close();
    await root.delete(recursive: true);
  });

  Future<LocalFolderReadingData> scan() async {
    final task = library.scan(
        LocalLibraryLocation.file(media.path, 'Book'), LocalScanMode.book);
    await task.scan();
    await task.commit();
    final current = library.index.roots.single;
    return LocalFolderReadingData(library.index.books(current.id).single,
        current, library.index, library.images);
  }

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<ImageFavorite> save(WidgetTester tester) async {
    final data = (await tester.runAsync(scan))!;
    final page = ComicReadingPage(data, 1, 1);
    await tester.runAsync(release);
    final logic = StateController.put(
        ComicReadingPageLogic(1, data, 1, () {})..tools = true);
    logic.urls = (await tester.runAsync(() => data.loadEp(1)))!.data;
    logic.isLoading = false;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: OverlayWidget(Scaffold(
            body: Builder(
                builder: (context) => Stack(children: [
                      page.buildBottomToolBar(logic, context, true)
                    ]))))));
    final button = tester.widget<IconButton>(find.ancestor(
        of: find.byIcon(Icons.favorite_outline),
        matching: find.byType(IconButton)));
    await tester
        .runAsync(() => (button.onPressed! as Future<void> Function())());
    await tester.pump(const Duration(seconds: 3));
    final favorite = ImageFavoriteManager.getAll().single;
    expect(favorite.otherInfo['localChapterId'], data.book.chapters.single.id);
    expect(favorite.otherInfo['localPageId'],
        data.book.chapters.single.pages.first.id);
    expect(favorite.identity!.sourceKey, 'local-folder');
    expect(favorite.identity!.comicId, data.id);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(release);
    return favorite;
  }

  testWidgets(
      'local favorite saves original bytes, reloads missing copy and reopens stable page after reorder',
      (tester) async {
    final favorite = await save(tester);
    final before = library.index.book(favorite.identity!.comicId)!;
    final provider = CachedImageProvider(library.cover(before));
    final oldKey = await provider.obtainKey(ImageConfiguration.empty);
    final frozenKey = oldKey.key;
    final source = File('${media.path}/2/2.png');
    final stored = File('${root.path}/images/${favorite.imagePath}');
    await tester.runAsync(() async {
      expect(await stored.readAsBytes(), await source.readAsBytes());
      expect(stored.path, isNot(source.path));
      await stored.delete();
      await File('${media.path}/2/1.png')
          .writeAsBytes(image.encodePng(image.Image(width: 8, height: 8)));
      await Directory('${media.path}/1').create();
      await File('${media.path}/1/1.png')
          .writeAsBytes(image.encodePng(image.Image(width: 8, height: 8)));
      await scan();
    });
    final changedKey = await provider.obtainKey(ImageConfiguration.empty);
    expect(changedKey, isNot(oldKey));
    expect(oldKey.key, frozenKey);
    final routes = _Routes();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        navigatorObservers: [routes],
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: OverlayWidget(Scaffold(
            body: SizedBox(
                width: 180,
                height: 250,
                child: FavoriteImageTile(favorite))))));
    await flush(tester);
    expect(await tester.runAsync(stored.exists), isTrue);
    expect(await tester.runAsync(stored.readAsBytes),
        await tester.runAsync(source.readAsBytes));
    routes.latest = null;
    await tester.runAsync(() async {
      FavoriteImageTile(favorite).onTap();
      for (var i = 0; i < 50 && routes.latest == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(routes.latest, isA<AppPageRoute>());
    final destination = (routes.latest! as AppPageRoute)
        .builder(App.globalContext!) as ComicReadingPage;
    expect(destination.readingData, isA<LocalFolderReadingData>());
    expect(destination.initialEp, 2);
    expect(destination.initialPage, 2);
    expect(destination.readingData.id, favorite.identity!.comicId);
    expect(HistoryManager().findSync(destination.readingData.id)!.type,
        HistoryType.localFolder);
    await tester.pumpWidget(const SizedBox());
    expect(await tester.runAsync(source.exists), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing original page does not reopen a different local page',
      (tester) async {
    final favorite = await save(tester);
    await tester.runAsync(() async {
      await File('${media.path}/2/2.png').delete();
      await scan();
    });
    final routes = _Routes();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        navigatorObservers: [routes],
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const OverlayWidget(Scaffold(body: SizedBox()))));
    routes.latest = null;
    FavoriteImageTile(favorite).onTap();
    await flush(tester);
    expect(routes.latest, isNull);
    expect(find.text('原图片暂不可用，请重新扫描或关联本地目录'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox());
  });
}

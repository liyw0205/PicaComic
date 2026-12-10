import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart'
    hide LocalLibraryPage;
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/local_library/scan_task.dart';
import 'package:pica_comic/pages/local_library_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _Library extends LocalLibrary {
  _Library(super.index, super.images, this.selection);
  LocalLibraryLocation? selection;
  LocalDirectoryAccess? access;
  @override
  Future<LocalLibraryLocation?> pick() async => selection;
  @override
  LocalLibraryScanTask scan(LocalLibraryLocation location, LocalScanMode mode,
          {String? reattachRootId}) =>
      LocalLibraryScanTask(
          index: index,
          location: location,
          access: access ?? LocalFileDirectoryAccess(),
          reattachRootId: reattachRootId,
          mode: mode);
}

class _Access implements LocalDirectoryAccess {
  final ready = Completer<void>(), release = Completer<void>();
  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    if (!ready.isCompleted) ready.complete();
    await release.future;
    yield LocalDirectoryEntry('$directory/1.png', '1.png', isDirectory: false);
  }
}

class _ChapterStore extends LocalFavoritesManager {
  _ChapterStore() : super.create();
  @override
  Future<void> saveData() async {}
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.runAsync(() => tester.tap(target));
  await _flush(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, temp, media;
  late _Library library;
  late HistoryManager history;
  late String oldSync;
  HistoryManager? oldHistory;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('local-page-');
    App.dataPath = App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    media = await Directory('${temp.path}/Book').create();
    final chapter = await Directory('${media.path}/Chapter').create();
    await File('${chapter.path}/1.png')
        .writeAsBytes(image.encodePng(image.Image(width: 8, height: 8)));
    library = _Library(LocalLibraryIndex('${temp.path}/index'),
        LocalLibraryImages(), LocalLibraryLocation.file(media.path, 'Book'));
    oldHistory = HistoryManager.cache;
    oldSync = appdata.settings[45];
    appdata.settings[45] = '';
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${temp.path}/history', importLegacy: false);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    library.images.close();
    library.index.close();
    history.close();
    HistoryManager.cache = oldHistory;
    appdata.settings[45] = oldSync;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await temp.delete(recursive: true);
  });

  Future<LocalLibraryBook> register() async {
    final task = library.scan(library.selection!, LocalScanMode.book);
    await task.scan();
    await task.commit();
    return library.index.books(library.index.roots.single.id).single;
  }

  testWidgets(
      'adding previews before explicit registration, searches and opens the persisted book',
      (tester) async {
    final opened = <LocalLibraryBook>[];
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalLibraryPage(
            library: library, openBook: (book) async => opened.add(book))));
    await _tap(tester, find.byTooltip('添加目录'));
    await _tap(tester, find.text('单部漫画（子目录为章节）'));
    expect(find.text('扫描到 1 部漫画'), findsOneWidget);
    expect(library.index.roots, isEmpty);
    await _tap(tester, find.text('取消'));
    expect(library.index.roots, isEmpty);
    await _tap(tester, find.byTooltip('添加目录'));
    await _tap(tester, find.text('单部漫画（子目录为章节）'));
    await _tap(tester, find.text('确认登记'));
    final book = library.index.books(library.index.roots.single.id).single;
    expect(find.byKey(ValueKey(book.id)), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await _flush(tester);
    expect(find.text('没有找到漫画'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'book');
    await _flush(tester);
    await _tap(tester, find.byKey(ValueKey(book.id)));
    expect(opened.single.id, book.id);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'cancelled scan discards a late result and removal leaves the original files',
      (tester) async {
    final book = (await tester.runAsync(register))!;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalLibraryPage(library: library)));
    await _flush(tester);
    final access = _Access();
    library.access = access;
    await _tap(tester, find.byTooltip('目录操作'));
    await _tap(tester, find.text('重新扫描'));
    expect(access.ready.isCompleted, isTrue);
    await _tap(tester, find.text('取消'));
    access.release.complete();
    await _flush(tester);
    expect(library.index.book(book.id)!.toJson(), book.toJson());
    await _tap(tester, find.byTooltip('目录操作'));
    await _tap(tester, find.text('移除登记'));
    await _tap(tester, find.text('移除').last);
    expect(library.index.roots, isEmpty);
    expect(
        await tester
            .runAsync(() => File('${media.path}/Chapter/1.png').exists()),
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'reauthorization rejects a different directory without changing identities',
      (tester) async {
    final book = (await tester.runAsync(register))!;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalLibraryPage(library: library)));
    await _flush(tester);
    library.selection =
        LocalLibraryLocation.file('${temp.path}/Other', 'Other');
    await _tap(tester, find.byTooltip('目录操作'));
    await _tap(tester, find.text('重新授权'));
    expect(find.text('请选择原目录；其他目录请通过添加入口登记'), findsOneWidget);
    expect(library.index.book(book.id)!.toJson(), book.toJson());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'reattachment requires explicit confirmation and preview before preserving moved identities',
      (tester) async {
    final book = (await tester.runAsync(register))!;
    await tester.runAsync(() => library.index.savePosition(book, 1, 1));
    final original = library.index.roots.single;
    final position = library.index.position(book.id);
    final moved =
        (await tester.runAsync(() => media.rename('${temp.path}/Moved')))!;
    library.selection = LocalLibraryLocation.file(moved.path, 'Moved');
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalLibraryPage(library: library)));
    await _flush(tester);

    Future<void> reattach() async {
      await _tap(tester, find.byTooltip('目录操作'));
      await _tap(tester, find.text('重新关联目录'));
    }

    await reattach();
    expect(find.textContaining('同一相对位置'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(library.index.roots.single.location.key, original.location.key);
    await reattach();
    await _tap(tester, find.text('关联并扫描'));
    expect(find.text('扫描到 1 部漫画'), findsOneWidget);
    expect(library.index.roots.single.location.key, original.location.key);
    await _tap(tester, find.text('取消'));
    expect(library.index.book(book.id)!.toJson(), book.toJson());
    await reattach();
    await _tap(tester, find.text('关联并扫描'));
    await _tap(tester, find.text('确认登记'));
    final current = library.index.book(book.id)!;
    expect(library.index.roots.single.id, original.id);
    expect(library.index.roots.single.location.key, library.selection!.key);
    expect(current.chapters.single.id, book.chapters.single.id);
    expect(current.chapters.single.pages.single.id,
        book.chapters.single.pages.single.id);
    expect(library.index.position(book.id), position);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'restored directory is pending until the original directory is explicitly linked',
      (tester) async {
    final original = (await tester.runAsync(register))!;
    final archive = LocalLibraryBackup.decode(library.index.exportLibrary());
    await tester.runAsync(() async {
      library.index.closeForRestore();
      File(library.index.path).deleteSync();
      library.index.reopenForRestore();
      library.index.mergeBackup(
          library: archive, pendingDirectory: '${temp.path}/pending');
    });
    final opened = <int>[];
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalBookPage(original.id,
            library: library,
            openReader: (_, page, chapter) async => opened.add(page))));
    await _flush(tester);
    await _tap(tester, find.text('开始阅读'));
    expect(opened, isEmpty);
    expect(find.text('请先在本地漫画库重新关联目录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalLibraryPage(library: library)));
    await _flush(tester);
    expect(find.text('1 部漫画 · 待重新关联'), findsOneWidget);
    await _tap(tester, find.byTooltip('目录操作'));
    await _tap(tester, find.text('重新关联目录'));
    await _tap(tester, find.text('关联并扫描'));
    expect(find.text('扫描到 1 部漫画'), findsOneWidget);
    await _tap(tester, find.text('确认登记'));
    expect(library.index.roots.single.needsReattach, isFalse);
    expect(library.index.book(original.id)!.chapters.single.pages.single.id,
        original.chapters.single.pages.single.id);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'detail only records browsing, chapter reading creates history and a missing position is retained',
      (tester) async {
    final book = (await tester.runAsync(register))!;
    final positions = <(int, int)>[];
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalBookPage(book.id,
            library: library,
            openReader: (data, page, chapter) async =>
                positions.add((chapter, page)))));
    await _flush(tester);
    expect(history.count(browsing: true), 1);
    expect(history.findSync(book.id), isNull);
    await _tap(tester, find.text('开始阅读'));
    expect(positions, [(1, 1)]);
    expect(history.findSync(book.id)!.type, HistoryType.localFolder);
    await tester.runAsync(() => library.index.savePosition(book, 1, 1));
    await tester.runAsync(() async {
      await File('${media.path}/Chapter/1.png').delete();
      await File('${media.path}/Chapter/2.png')
          .writeAsBytes(image.encodePng(image.Image(width: 8, height: 8)));
      await register();
    });
    await _flush(tester);
    await _tap(tester, find.text('继续阅读'));
    expect(positions.length, 1);
    expect(find.text('原阅读位置已缺失，请选择章节；原进度已保留'), findsOneWidget);
    await _tap(tester, find.text('Chapter').last);
    expect(positions, [(1, 1), (1, 1)]);
    expect(library.index.position(book.id)!.page,
        book.chapters.single.pages.single.id);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'long names fit narrow layouts and large text while previewing chapters',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final name = List.filled(12, '长标题漫画').join();
    library.selection = LocalLibraryLocation.file(media.path, name);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (_, child) => MediaQuery(
            data: const MediaQueryData(
                size: Size(320, 640), textScaler: TextScaler.linear(1.6)),
            child: child!),
        home: LocalLibraryPage(library: library)));
    await _tap(tester, find.byTooltip('添加目录'));
    await _tap(tester, find.text('单部漫画（子目录为章节）'));
    expect(find.text('扫描到 1 部漫画'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _tap(tester, find.text('确认登记'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'local detail chapter states share reader identities without creating reading history',
      (tester) async {
    final book = (await tester.runAsync(register))!;
    final previous = LocalFavoritesManager.cache;
    final store = _ChapterStore();
    LocalFavoritesManager.cache = store;
    await tester.runAsync(() => store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false));
    addTearDown(() {
      store.close();
      LocalFavoritesManager.cache = previous;
    });
    final data = LocalFolderReadingData(
        book, library.index.roots.single, library.index, library.images);
    final scope = data.chapterReadScope!;
    var readings = 0;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: LocalBookPage(book.id, library: library,
            openReader: (_, __, ___) async {
          readings++;
        })));
    await _flush(tester);
    final browsing = history.getPage(browsing: true).single.toMap();
    await _tap(tester, find.byTooltip('章节状态'));
    await _tap(tester, find.text('Chapter').last);
    await _tap(tester, find.text('标记已读'));
    expect(store.chapterReadOverrides(scope), {0: true});
    expect(tester.widget<Text>(find.text('Chapter')).style!.color, isNotNull);
    await _tap(tester, find.byTooltip('章节状态'));
    await _tap(tester, find.text('未读'));
    await _tap(tester, find.text('全部未读'));
    expect(store.chapterReadOverrides(scope), {0: false});
    expect(tester.widget<Text>(find.text('Chapter')).style!.color, isNull);
    expect(history.getPage(), isEmpty);
    expect(history.getPage(browsing: true).single.toMap(), browsing);
    expect(library.index.position(book.id), isNull);
    expect(readings, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

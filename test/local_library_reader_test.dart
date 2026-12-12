import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory temp, media;
  late LocalLibraryIndex index;
  late LocalLibraryImages images;
  late LocalLibraryLocation location;
  late HistoryManager history;
  HistoryManager? oldHistory;
  late String oldSync;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local-reader-');
    media = await Directory('${temp.path}/Book').create();
    for (final chapter in ['2', '10']) {
      final directory = await Directory('${media.path}/$chapter').create();
      for (final page in ['2', '10']) {
        await File('${directory.path}/$page.png')
            .writeAsBytes([int.parse(page)]);
      }
    }
    location = LocalLibraryLocation.file(media.path, 'Book');
    index = LocalLibraryIndex('${temp.path}/index');
    images = LocalLibraryImages();
    oldHistory = HistoryManager.cache;
    oldSync = appdata.settings[45];
    appdata.settings[45] = '';
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${temp.path}/history', importLegacy: false);
  });

  void release() {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;
    logic.releaseImageTasks();
    logic.pageController.dispose();
    logic.scrollController.dispose();
    logic.focusNode.dispose();
    logic.clearPhotoViewControllers();
    StateController.remove<ComicReadingPageLogic>();
  }

  tearDown(() async {
    release();
    await DataMaintenance.waitForIdle();
    images.close();
    index.close();
    history.close();
    HistoryManager.cache = oldHistory;
    appdata.settings[45] = oldSync;
    await temp.delete(recursive: true);
  });

  Future<LocalFolderReadingData> scan() async {
    final scope = await index.beginScan(location, LocalScanMode.book);
    final books = await LocalLibraryScanner(LocalFileDirectoryAccess())
        .scan(location.root, mode: LocalScanMode.book);
    expect(await index.applyScan(scope, books), isTrue);
    final root = index.roots.single;
    return LocalFolderReadingData(
        index.books(root.id).single, root, index, images);
  }

  test(
      'real local chapters use the original reader stream and stable translation identity',
      () async {
    final first = await scan();
    expect(first.type, ComicType.localFolder);
    expect(first.sourceKey, 'local-folder');
    expect(first.downloaded, isFalse);
    final pages = (await first.loadEp(2)).data;
    expect((await first.loadImage(2, 1, pages[1]).single).data, [10]);
    final translated = first.translationPage(2, 1);
    final retained = first.book.chapters[1].pages[1];
    await index.savePosition(first.book, 2, 2);
    await File('${media.path}/10/1.png').writeAsBytes([1]);
    await Directory('${media.path}/1').create();
    await File('${media.path}/1/1.png').writeAsBytes([1]);
    final reordered = await scan();
    expect(reordered.resume(), (ep: 3, page: 3));
    expect(reordered.book.chapters[2].pages[2].id, retained.id);
    expect(reordered.translationPage(3, 2), translated);
    expect((await first.loadEp(2)).data, pages);
    expect((await first.loadImage(2, 1, pages[1]).single).data, [10]);
    index.close();
    index = LocalLibraryIndex('${temp.path}/index');
    final reopened = LocalFolderReadingData(
        reordered.book, index.roots.single, index, images);
    expect(reopened.resume(), (ep: 3, page: 3));
  });

  test(
      'missing saved page keeps position and asks for an explicit chapter choice',
      () async {
    final original = await scan();
    await index.savePosition(original.book, 2, 2);
    final position = index.position(original.id);
    await File('${media.path}/10/10.png').delete();
    final changed = await scan();
    expect(changed.resume(), isNull);
    expect(index.position(original.id), position);
    await index.remove(changed.root.id);
    expect(index.position(original.id), position);
    final restored = await scan();
    expect(restored.id, original.id);
    expect(restored.resume(), isNull);
  });

  for (final mode in ['1', '2', '3', '4', '5', '6']) {
    testWidgets('local reader mode $mode renders files and returns after jumps',
        (tester) async {
      final previous = appdata.settings[9];
      appdata.settings[9] = mode;
      addTearDown(() => appdata.settings[9] = previous);
      final data = (await tester.runAsync(() async {
        final png = image.encodePng(image.Image(width: 40, height: 60));
        for (var page = 1; page <= 12; page++) {
          await File('${media.path}/2/$page.png').writeAsBytes(png);
        }
        return scan();
      }))!;
      final page = ComicReadingPage(data, 1, 1);
      release();
      final logic = ComicReadingPageLogic(1, data, 1, () {});
      logic.urls = (await tester.runAsync(() => data.loadEp(1)))!.data;
      logic.isLoading = false;
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: StateBuilder<ComicReadingPageLogic>(
              init: logic,
              builder: (value) => Builder(
                  builder: (context) => Stack(children: [
                        page.buildComicView(value, context, data.id)
                      ])))));
      Future<void> render() async {
        bool decoded() => tester
            .widgetList<RawImage>(find.byType(RawImage))
            .any((image) => image.image != null);
        await tester.runAsync(() async {
          final waiting = Stopwatch()..start();
          while (!decoded() && waiting.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump(const Duration(milliseconds: 16));
          }
        });
        expect(decoded(), isTrue,
            reason: 'Local reader must decode an image within five seconds');
        expect(tester.takeException(), isNull);
      }

      await render();
      logic.jumpToPage(10);
      await render();
      logic.jumpToPage(1);
      await render();
      expect(logic.index, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => logic.readerImages.waitForIdle());
    });

    test(
        'reader mode $mode persists actual local page instead of display index',
        () async {
      final previous = appdata.settings[9];
      appdata.settings[9] = mode;
      addTearDown(() => appdata.settings[9] = previous);
      final data = await scan();
      await history.addHistory(History(HistoryType.localFolder, DateTime.now(),
          data.title, '', '', 0, 0, data.id, {}));
      ComicReadingPage(data, 1, 2);
      final logic = StateController.find<ComicReadingPageLogic>();
      logic.urls = (await data.loadEp(2)).data;
      logic.isLoading = false;
      logic.index = 2;
      final (first, _) = logic.visibleImageRange;
      await DataMaintenance.waitForIdle();
      expect(index.position(data.id), (
        chapter: data.book.chapters[1].id,
        page: data.book.chapters[1].pages[first].id
      ));
      expect(history.findSync(data.id)!.type, HistoryType.localFolder);
      expect(data.resume(), (ep: 2, page: first + 1));
    });
  }

  test(
      'loading a new chapter or reaching a spacer does not overwrite stable progress',
      () async {
    final data = await scan();
    await history.addHistory(History(HistoryType.localFolder, DateTime.now(),
        data.title, '', '', 0, 0, data.id, {}));
    ComicReadingPage(data, 1, 2);
    final logic = StateController.find<ComicReadingPageLogic>();
    logic.urls = (await data.loadEp(2)).data;
    logic.isLoading = false;
    logic.index = 2;
    await DataMaintenance.waitForIdle();
    final before = index.position(data.id);
    logic.index = 0;
    await DataMaintenance.waitForIdle();
    expect(index.position(data.id), before);
    logic.isLoading = true;
    logic.order = 1;
    logic.urls = [];
    logic.index = 1;
    await DataMaintenance.waitForIdle();
    expect(index.position(data.id), before);
    expect(history.findSync(data.id)!.maxPage, 2);
  });
}

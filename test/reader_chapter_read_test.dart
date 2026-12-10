import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  int saves = 0;
  @override
  Future<void> saveData() async {
    saves++;
  }
}

class _Data extends JmReadingData {
  _Data() : super('Book', 'book', ['one', 'two'], ['One', 'Two']);
  Future<Res<List<String>>> Function(int) load =
      (_) async => const Res(['page']);
  final provider =
      MemoryImage(image.encodePng(image.Image(width: 8, height: 12)));
  @override
  Future<Res<List<String>>> loadEp(int ep) => load(ep);
  @override
  ImageProvider createImageProvider(int ep, int page, String url,
          {ImageTaskScope? taskScope}) =>
      provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory root, temp;
  late _Store store;
  late _Data data;
  late ComicReadingPage page;
  late ComicReadingPageLogic logic;
  late ChapterReadScope scope;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reader-chapter-read-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    appdata = Appdata();
    appdata.settings[9] = '1';
    appdata.settings[28] = '0';
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false);
    data = _Data();
    scope = data.chapterReadScope!;
    page = ComicReadingPage(data, 1, 1);
    logic = StateController.find<ComicReadingPageLogic>();
  });
  tearDown(() async {
    logic.releaseImageTasks();
    await logic.readerImages.waitForIdle();
    logic.clearPhotoViewControllers();
    logic.pageController.dispose();
    logic.scrollController.dispose();
    logic.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await temp.delete(recursive: true);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pump();
  }

  Future<void> frame(WidgetTester tester) async {
    await tester.runAsync(() => tester.pumpWidget(MaterialApp(
            home: StateBuilder<ComicReadingPageLogic>(
          init: logic,
          builder: (value) => Builder(
              builder: (context) => value.isLoading || value.urls.isEmpty
                  ? const SizedBox()
                  : Stack(children: [
                      page.buildComicView(value, context, data.id)
                    ])),
        ))));
    await flush(tester);
  }

  testWidgets('successful nonempty first frame marks only the loaded chapter',
      (tester) async {
    await tester.runAsync(() => page.loadInfo(logic));
    expect(store.chapterReadOverrides(scope), isEmpty);
    await frame(tester);
    expect(store.chapterReadOverrides(scope), {0: true});
    expect(store.saves, 1);
    expect(logic.errorMessage, isNull);
    expect(logic.urls, ['page']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final outcome in [
    'error',
    'empty',
    'throw',
    'late-load',
    'closed',
    'changed-chapter',
    'changed-directory'
  ]) {
    testWidgets('$outcome cannot mark a chapter as read', (tester) async {
      late Completer<Res<List<String>>> response;
      late Future<void> loading;
      await tester.runAsync(() async {
        response = Completer<Res<List<String>>>();
        data.load = (_) => response.future;
        loading = page.loadInfo(logic);
      });
      if (outcome == 'late-load') logic.resetPreloadState();
      await tester.runAsync(() async {
        if (outcome == 'throw') {
          response.completeError(StateError('fixture failure'));
        } else {
          response.complete(outcome == 'error'
              ? const Res.error('fixture failure')
              : Res(outcome == 'empty' ? <String>[] : ['page']));
        }
        await loading;
      });
      if (outcome == 'closed') logic.releaseImageTasks();
      if (outcome == 'changed-chapter') logic.order = 2;
      if (outcome == 'changed-directory') data.eps['three'] = 'Three';
      await tester.runAsync(
          () => tester.pumpWidget(const MaterialApp(home: SizedBox())));
      await flush(tester);
      expect(store.chapterReadOverrides(scope), isEmpty);
      expect(store.saves, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'actual rereading overrides explicit unread without duplicate writes',
      (tester) async {
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [0], read: false));
    await tester.runAsync(() => page.loadInfo(logic));
    await frame(tester);
    expect(store.chapterReadOverrides(scope), {0: true});
    expect(store.saves, 2);
    await tester.runAsync(() => page.loadInfo(logic));
    await tester.runAsync(() => tester.pump());
    await flush(tester);
    expect(store.saves, 2);
    expect(store.readingMark(scope.work).isEmpty, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('read save failure leaves the loaded reader usable',
      (tester) async {
    final db = sqlite3.open('${temp.path}/favorites.marks');
    db.execute("CREATE TRIGGER fail BEFORE INSERT ON chapter_read_states "
        "BEGIN SELECT RAISE(FAIL, 'fixture'); END");
    db.dispose();
    await tester.runAsync(() => page.loadInfo(logic));
    await frame(tester);
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(logic.errorMessage, isNull);
    expect(logic.urls, ['page']);
    expect(logic.isLoading, isFalse);
    expect(store.saves, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'queued mark rejects a chapter change before the actual database write',
      (tester) async {
    late Completer<void> release;
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    await tester.runAsync(() async {
      release = Completer<void>();
      final ready = Completer<void>();
      unawaited(DataMaintenance.run(() async {
        ready.complete();
        await release.future;
      }));
      await ready.future;
      await page.loadInfo(logic);
    });
    await tester
        .runAsync(() => tester.pumpWidget(const MaterialApp(home: SizedBox())));
    logic.order = 2;
    release.complete();
    await flush(tester);
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(store.saves, 0);
    await tester.pumpWidget(const SizedBox());
  });
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comment_snapshots/store.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/download_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/saved_comments_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

class _NoImages extends Fake implements ImageManager {
  int calls = 0;
  @override
  Stream<DownloadProgress> getImage(String url,
      [Map<String, String>? headers]) {
    calls++;
    throw StateError('Offline comments must not request images');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late CommentSnapshotStore store;
  late List<ComicSource> oldSources;
  late ImageManager? oldImages;
  late _NoImages images;
  late ComicSource source;
  var calls = <List<Object?>>[];
  var chapterCalls = 0;
  late Future<Res<List<Comment>>> Function() response;
  final scope = CommentSnapshotScope.comic('fixture', 'book');

  void testSavedWidgets(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      await tester.runAsync(() async {
        try {
          await body(tester);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await DataMaintenance.waitForIdle();
        }
      });
    });
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('saved-comments-ui-');
    App.dataPath = App.cachePath = root.path;
    store = CommentSnapshotStore.instance;
  });
  setUp(() async {
    oldSources = ComicSource.sources;
    oldImages = ImageManager.cache;
    images = _NoImages();
    ImageManager.cache = images;
    calls = [];
    chapterCalls = 0;
    response = () async => const Res(
        [Comment('User', null, 'fresh first page', null, null, null)],
        subData: 3);
    source = ComicSource.named(
      name: 'Fixture',
      key: 'fixture',
      filePath: '',
      commentsLoader: (id, sub, page, reply) {
        calls.add([id, sub, page, reply]);
        return response();
      },
      chapterCommentsLoader: (id, chapter, page, reply) {
        chapterCalls++;
        calls.add([id, chapter, page, reply]);
        return response();
      },
    );
    ComicSource.sources = [source];
    appdata.settings[101] = '0';
    await store.clearAll();
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    expect(images.calls, 0);
    ImageManager.cache = oldImages;
    ComicSource.sources = oldSources;
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic != null) {
      logic.releaseImageTasks();
      logic.clearPhotoViewControllers();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
    }
  });
  tearDownAll(() async {
    store.closeForRestore();
    await root.delete(recursive: true);
  });

  Future<void> seed(CommentSnapshotScope target, String text,
      {int? maxPage = 3, List<SavedComment> replies = const []}) async {
    await store.savePage(
        store.begin(target, title: 'Book', chapterTitle: target.chapterId),
        CommentSnapshotPage(
            1,
            [
              SavedComment(
                  content: text,
                  userName: 'User',
                  id: 'thread',
                  avatar: 'https://invalid.test/avatar.jpg',
                  frame: 'https://invalid.test/frame.png',
                  time: '2026-12-04T00:00:00Z',
                  replyCount: 10,
                  replies: replies)
            ],
            maxPage: maxPage));
  }

  Future<void> open(WidgetTester tester, Widget child, {Size? size}) async {
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory), home: child));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await DataMaintenance.waitForIdle();
    await tester.pump(const Duration(milliseconds: 350));
  }

  IconButton button(WidgetTester tester, String tooltip) => tester
      .widgetList<IconButton>(find.byType(IconButton))
      .singleWhere((item) => item.tooltip == tooltip);

  testSavedWidgets(
      'removed source reads saved pages and replies without network',
      (tester) async {
    final writer = store.begin(scope);
    await store.savePage(
        writer,
        CommentSnapshotPage(
            1,
            [
              SavedComment(
                  content: 'page one',
                  userName: 'User',
                  id: 'thread',
                  avatar: 'https://invalid.test/avatar',
                  replyCount: 10)
            ],
            maxPage: 3));
    await store.savePage(
        writer,
        CommentSnapshotPage(3, [SavedComment(content: 'page three')],
            maxPage: 3));
    await seed(scope.reply('thread'), 'saved reply', maxPage: 1);
    ComicSource.sources = [];
    await open(tester, SavedCommentThreadPage(scope: scope, store: store),
        size: const Size(320, 700));
    expect(find.text('page one'), findsOneWidget);
    expect(find.textContaining('部分'), findsOneWidget);
    expect(button(tester, '在线刷新').onPressed, isNull);
    await tester.tap(find.text('已保存回复'));
    await settle(tester);
    expect(find.text('saved reply'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一页'));
    await settle(tester);
    expect(find.text('page three'), findsOneWidget);
    expect(find.text('第 3 页'), findsOneWidget);
    expect(button(tester, '下一页').onPressed, isNull);
    await tester.tap(find.byTooltip('上一页'));
    await settle(tester);
    expect(find.text('page one'), findsOneWidget);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testSavedWidgets(
      'manual refresh replaces only this first page with automatic saving disabled',
      (tester) async {
    await seed(scope, 'old first');
    await seed(scope.reply('thread'), 'old reply');
    final version = store.snapshot(scope)!.version;
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    expect(calls, isEmpty);
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(find.text('fresh first page'), findsOneWidget);
    expect(store.snapshot(scope)!.version, isNot(version));
    expect(store.snapshot(scope)!.isComplete, isFalse);
    expect(store.snapshot(scope)!.savedPageCount, 1);
    expect(store.readPage(scope.reply('thread'), 1)!.comments.single.content,
        'old reply');
    expect(calls, [
      ['book', null, 1, null]
    ]);
    expect(appdata.settings[101], '0');
  });

  testSavedWidgets(
      'locked version survives refresh while online result can be viewed',
      (tester) async {
    await seed(scope, 'kept text');
    final version = store.snapshot(scope)!.version;
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    await tester.tap(find.byType(SwitchListTile));
    await settle(tester);
    expect(store.snapshot(scope)!.locked, isTrue);
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(find.text('fresh first page'), findsOneWidget);
    expect(find.text('在线结果，已保存版本未变'), findsOneWidget);
    expect(store.snapshot(scope)!.version, version);
    await tester.tap(find.text('查看已保存'));
    await settle(tester);
    expect(find.text('kept text'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await settle(tester);
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(store.snapshot(scope)!.version, isNot(version));
    expect(calls, hasLength(2));
  });

  testSavedWidgets(
      'failed refresh preserves visible comments and saved version',
      (tester) async {
    await seed(scope, 'kept text');
    final version = store.snapshot(scope)!.version;
    response = () async => const Res.error('fixture request failed');
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(find.text('kept text'), findsOneWidget);
    expect(find.text('评论刷新失败，已保留旧版本'), findsOneWidget);
    expect(store.snapshot(scope)!.version, version);
    expect(calls, hasLength(1));
  });

  testSavedWidgets(
      'real SQLite failure rolls back a refresh and permits explicit retry',
      (tester) async {
    await seed(scope, 'kept text');
    final version = store.snapshot(scope)!.version;
    final db = sqlite3.open(store.path);
    db.execute(
        "CREATE TRIGGER fail_saved_comments BEFORE INSERT ON pages BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    try {
      await open(tester, SavedCommentThreadPage(scope: scope, store: store));
      await tester.tap(find.byTooltip('在线刷新'));
      await settle(tester);
      expect(find.text('kept text'), findsOneWidget);
      expect(find.text('评论保存失败，已保留旧版本'), findsOneWidget);
      expect(store.snapshot(scope)!.version, version);
    } finally {
      db.execute('DROP TRIGGER fail_saved_comments');
      db.dispose();
    }
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(find.text('fresh first page'), findsOneWidget);
    expect(calls, hasLength(2));
  });

  for (final change in ['account', 'removal', 'replacement', 'scope', 'pop']) {
    testSavedWidgets('late manual $change result cannot replace saved comments',
        (tester) async {
      await seed(scope, 'kept text');
      final version = store.snapshot(scope)!.version;
      final result = Completer<Res<List<Comment>>>();
      response = () => result.future;
      source.data['account'] = ['old', 'synthetic'];
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
          navigatorKey: navigator,
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: const Scaffold()));
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => SavedCommentThreadPage(scope: scope, store: store))));
      await settle(tester);
      await tester.tap(find.byTooltip('在线刷新'));
      await tester.pump();
      expect(calls, hasLength(1));
      switch (change) {
        case 'account':
          source.data['account'] = ['new', 'synthetic'];
        case 'removal':
          ComicSource.sources = [];
        case 'replacement':
          ComicSource.sources = [
            ComicSource.named(name: 'New', key: 'fixture', filePath: '')
          ];
        case 'scope':
          await tester.pumpWidget(MaterialApp(
              theme: ThemeData(splashFactory: NoSplash.splashFactory),
              home: SavedCommentThreadPage(
                  scope: scope.reply('different'), store: store)));
        case 'pop':
          navigator.currentState!.pop();
          await tester.pump();
      }
      result.complete(const Res(
          [Comment('User', null, 'late', null, null, null)],
          subData: 1));
      await settle(tester);
      expect(store.snapshot(scope)!.version, version);
      expect(store.readPage(scope, 1)!.comments.single.content, 'kept text');
      expect(store.snapshot(scope.reply('different')), isNull);
    });
  }

  testSavedWidgets(
      'ordinary subId and chapter scopes pass distinct real parameters',
      (tester) async {
    final sub = CommentSnapshotScope.comic('fixture', 'book', subId: 'chapter');
    final chapter = CommentSnapshotScope.chapter('fixture', 'book', 'chapter');
    await seed(sub, 'sub text');
    await seed(chapter, 'chapter text');
    await open(tester, SavedCommentThreadPage(scope: sub, store: store));
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(store.readPage(chapter, 1)!.comments.single.content, 'chapter text');
    expect(chapterCalls, 0);
    await open(tester, SavedCommentThreadPage(scope: chapter, store: store));
    await tester.tap(find.byTooltip('在线刷新'));
    await settle(tester);
    expect(calls, [
      ['book', 'chapter', 1, null],
      ['book', 'chapter', 1, null]
    ]);
    expect(chapterCalls, 1);
    expect(
        store.snapshot(sub)!.version, isNot(store.snapshot(chapter)!.version));
  });

  testSavedWidgets('EH markup and JM loaded nested replies remain text-only',
      (tester) async {
    final eh = CommentSnapshotScope.comic(
        'ehentai', 'https://e-hentai.org/g/123/token/');
    await seed(eh,
        '<div>saved &amp; text<img src="https://invalid.test/image"><br>last line</div>',
        replies: [
          SavedComment(
              content: 'nested child', avatar: 'https://invalid.test/child')
        ]);
    ComicSource.sources = [];
    await open(tester, SavedCommentThreadPage(scope: eh, store: store),
        size: const Size(320, 700));
    expect(find.text('saved & text\nlast line'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.text('已保存回复 (1)'));
    await settle(tester);
    expect(find.text('nested child'), findsOneWidget);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testSavedWidgets('valid empty saved page is not shown as an unsaved thread',
      (tester) async {
    await store.savePage(
        store.begin(scope), CommentSnapshotPage(1, [], maxPage: 0));
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    expect(find.text('暂无评论'), findsOneWidget);
    expect(find.textContaining('完整'), findsOneWidget);
    expect(calls, isEmpty);
  });

  testSavedWidgets(
      'restore blocks a pending refresh and preserves readable text',
      (tester) async {
    await seed(scope, 'kept during restore');
    final version = store.snapshot(scope)!.version;
    final result = Completer<Res<List<Comment>>>();
    response = () => result.future;
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    await tester.tap(find.byTooltip('在线刷新'));
    await tester.pump();
    store.closeForRestore();
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: SavedCommentThreadPage(scope: scope, store: store)));
    expect(find.text('kept during restore'), findsOneWidget);
    expect(tester.takeException(), isNull);
    store.reopenForRestore();
    result.complete(const Res(
        [Comment('User', null, 'late restore', null, null, null)],
        subData: 1));
    await settle(tester);
    expect(store.snapshot(scope)!.version, version);
    expect(find.text('kept during restore'), findsOneWidget);
    expect(calls, hasLength(1));
  });

  testSavedWidgets('deleting one saved scope leaves other scopes untouched',
      (tester) async {
    await seed(scope, 'delete this');
    await seed(scope.reply('thread'), 'keep reply');
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    await tester.tap(find.byTooltip('删除'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await settle(tester);
    expect(store.snapshot(scope), isNull);
    expect(find.text('尚未保存评论'), findsOneWidget);
    expect(store.readPage(scope.reply('thread'), 1)!.comments.single.content,
        'keep reply');
    expect(calls, isEmpty);
  });

  testSavedWidgets('changing scope during restore cannot display another book',
      (tester) async {
    await seed(scope, 'old book text');
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    store.closeForRestore();
    try {
      await open(tester,
          SavedCommentThreadPage(scope: scope.reply('other'), store: store));
      expect(find.text('old book text'), findsNothing);
      expect(find.text('尚未保存评论'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      store.reopenForRestore();
    }
    expect(calls, isEmpty);
  });

  testSavedWidgets(
      'a late delete confirmation cannot delete a refreshed version',
      (tester) async {
    await seed(scope, 'old version');
    await open(tester, SavedCommentThreadPage(scope: scope, store: store));
    await tester.tap(find.byTooltip('删除'));
    await tester.pump(const Duration(milliseconds: 350));
    await seed(scope, 'new version');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await settle(tester);
    expect(find.text('new version'), findsOneWidget);
    expect(find.text('已保存版本已变化，请重新确认'), findsOneWidget);
    expect(store.readPage(scope, 1)!.comments.single.content, 'new version');
    expect(calls, isEmpty);
  });

  testSavedWidgets('download entry uses original source and book after removal',
      (tester) async {
    await seed(scope, 'download saved text');
    ComicSource.sources = [];
    final item = CustomDownloadedItem(
        0,
        [0],
        {'chapter': 'Chapter'},
        'unrelated-download-id',
        'Book',
        '',
        [],
        'fixture',
        'Fixture',
        '',
        'book');
    final logic = DownloadPageLogic();
    await open(tester, Scaffold(body: DownloadedComicInfoView(item, logic)));
    await tester.tap(find.byTooltip('已保存评论'));
    await settle(tester);
    expect(find.byType(SavedCommentsPage), findsOneWidget);
    await tester.tap(find.text('作品评论'));
    await settle(tester);
    expect(find.text('download saved text'), findsOneWidget);
    expect(calls, isEmpty);
    logic.dispose();
  });

  for (final size in [const Size(320, 700), const Size(1000, 700)]) {
    testSavedWidgets('reader toolbar opens shared saved comments at $size',
        (tester) async {
      final chapter =
          CommentSnapshotScope.chapter('fixture', 'book', 'stable-chapter');
      await seed(chapter, 'reader saved text');
      final data = CustomReadingData(
          'book', 'Book', null, {'stable-chapter': 'Chapter'},
          sourceKeyOverride: 'fixture');
      final reader = ComicReadingPage(data, 1, 1);
      final logic = StateController.find<ComicReadingPageLogic>()..tools = true;
      ComicSource.sources = [];
      await open(
          tester,
          Scaffold(
              body: Builder(
                  builder: (context) => Stack(
                      children: [reader.buildTopToolBar(logic, context)]))),
          size: size);
      await tester.tap(find.byTooltip('已保存评论'));
      await settle(tester);
      final page =
          tester.widget<SavedCommentsPage>(find.byType(SavedCommentsPage));
      expect((page.source, page.comicId, page.chapterId),
          ('fixture', 'book', 'stable-chapter'));
      await tester.tap(find.text('stable-chapter'));
      await settle(tester);
      expect(find.text('reader saved text'), findsOneWidget);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/comment.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';

const _chapterLabel = '\u7ae0\u8282\u8bc4\u8bba';
const _refreshLabel = '\u5237\u65b0';
const _methods = '''
loadChapterComments: (...args) => {
  calls.push({kind: "chapter", args});
  return new Promise((resolve, reject) => pendingComments.push({resolve, reject}));
},
sendChapterComment: (...args) => {
  calls.push({kind: "send", args});
  return deferSend ? new Promise(resolve => { globalThis.finishSend = resolve; })
    : sendResult;
},
loadComments: (...args) => {
  calls.push({kind: "ordinary", args});
  throw new Error("Ordinary comments must not serve a chapter");
},
sendComment: () => { throw new Error("Wrong send hook"); }
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late SingleInstanceCookieJar jar;
  late ComicSource source;

  Future<ComicSource> install(String methods,
      {String key = 'chapter_ui'}) async {
    final parsed = await ComicSourceParser().parse('''
class ChapterUi extends ComicSource {
  name = "Chapter UI"
  key = "$key"
  version = "1.0.0"
  comic = { $methods }
}
''', '$key.js');
    ComicSource.sources.add(parsed);
    return parsed;
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-chapter-ui-');
    App.dataPath = root.path;
    await Directory('${root.path}/comic_source').create();
    jar = SingleInstanceCookieJar(':memory:');
    await JsEngine().init(throwOnError: true);
  });

  setUp(() async {
    ComicSource.sources = [];
    JsEngine().runCode('''
ComicSource.sources = {};
globalThis.calls = []; globalThis.pendingComments = [];
globalThis.sendResult = true; globalThis.deferSend = false;
''');
    source = await install(_methods);
  });

  void releaseLogic() {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;
    logic.releaseImageTasks();
    logic.pageController.dispose();
    logic.scrollController.dispose();
    logic.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
  }

  tearDown(() {
    hideAllMessages();
    releaseLogic();
    ComicSource.sources = [];
  });

  tearDownAll(() async {
    JsEngine().dispose();
    jar.dispose();
    SingleInstanceCookieJar.instance = null;
    await root.delete(recursive: true);
  });

  List<List<dynamic>> requests(String kind) =>
      (JsEngine().runCode('calls.filter(c => c.kind === ${jsonEncode(kind)})')
              as List)
          .map((c) => List<dynamic>.from(c['args'] as List))
          .toList();

  Future<void> pump(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      // QuickJS dispatches real ReceivePort events outside the widget clock.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  ComicReadingPageLogic register(ReadingData data, {int order = 1}) =>
      StateController.put(ComicReadingPageLogic(order, data, 1, () {}));

  Future<ComicReadingPageLogic> panel(WidgetTester tester,
      {ReadingData? data, int order = 1, Size? size}) async {
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    final reading = data ??
        CustomReadingData('comic', 'Comic', source,
            {'ep-z': 'First chapter', 'ep-a': 'Second chapter'});
    final logic = register(reading, order: order);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (_, child) => OverlayWidget(child!),
      home: Scaffold(body: EpsView(reading)),
    ));
    addTearDown(() async {
      hideAllMessages();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await pump(tester);
    return logic;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byTooltip(_chapterLabel));
    await pump(tester);
    expect(requests('chapter'), hasLength(1));
  }

  Future<void> resolve(WidgetTester tester, int index, String content,
      {int? total = 1, int? replies, String? id = 'root'}) async {
    JsEngine().runCode('pendingComments[$index].resolve(${jsonEncode({
          'comments': [
            {
              'content': content,
              'userName': 'User',
              'replyCount': replies,
              'id': id
            }
          ],
          if (total != null) 'maxPage': total,
        })});');
    await pump(tester);
  }

  Future<void> reject(WidgetTester tester, int index, String error) async {
    JsEngine().runCode(
        'pendingComments[$index].reject(new Error(${jsonEncode(error)}));');
    await pump(tester);
  }

  Future<void> submit(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).last, text);
    await tester.tap(find.byIcon(Icons.send).last);
    await pump(tester);
  }

  for (final methods in [
    '',
    'loadComments: async () => ({comments: []})',
    'sendChapterComment: async () => true',
    'loadChapterComments: "not a function"',
  ]) {
    testWidgets('chapter entry requires a real loader: $methods',
        (tester) async {
      final other = (await tester
          .runAsync(() => install(methods, key: 'unsupported_chapter')))!;
      await panel(tester,
          data: CustomReadingData(
              'comic', 'Comic', other, {'stable': 'Chapter'}));
      expect(find.byTooltip(_chapterLabel), findsNothing);
      expect(requests('chapter'), isEmpty);
    });
  }

  test('missing chapters or removed sources cannot invent a chapter ID', () {
    final data = CustomReadingData('comic', 'Comic', source, null);
    final logic = register(data);
    expect(createReaderChapterComments(logic), isNull);
    logic.data = CustomReadingData('comic', 'Comic', source, {'': 'No ID'});
    expect(createReaderChapterComments(logic), isNull);
    logic.data =
        CustomReadingData('comic', 'Comic', source, {'valid': 'Chapter'});
    ComicSource.sources = [];
    expect(createReaderChapterComments(logic), isNull);
  });

  testWidgets('JM retains its own chapter entry', (tester) async {
    final data = JmReadingData('JM', 'comic', ['jm-ep'], ['JM chapter']);
    final logic = await panel(tester, data: data);
    expect(find.byTooltip(_chapterLabel), findsOneWidget);
    expect(createReaderChapterComments(logic), isNull);
    expect(requests('chapter'), isEmpty);
  });

  for (final size in [const Size(360, 720), const Size(1100, 800)]) {
    testWidgets('reversed chapter list uses stable current ID at $size',
        (tester) async {
      await panel(tester, order: 2, size: size);
      await tester.tap(find.byType(Switch));
      await pump(tester);
      await open(tester);
      expect(requests('chapter').single, ['comic', 'ep-a', 1, null]);
      await resolve(tester, 0, 'Current chapter');
      expect(find.text('Current chapter'), findsOneWidget);
      expect(requests('ordinary'), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('real JS chapter pagination, replies and sending share the page',
      (tester) async {
    await panel(tester, order: 2);
    await open(tester);
    await resolve(tester, 0, 'Root', total: 2, replies: 2);
    expect(requests('chapter').last, ['comic', 'ep-a', 2, null]);
    await resolve(tester, 1, 'More', total: 2);
    expect(find.text('Root'), findsOneWidget);
    expect(find.text('More'), findsOneWidget);
    final rootTile = find.widgetWithText(CommentTile, 'Root');
    await tester.tap(find.descendant(
        of: rootTile, matching: find.byIcon(Icons.mode_comment_outlined)));
    await pump(tester);
    expect(requests('chapter').last, ['comic', 'ep-a', 1, 'root']);
    await resolve(tester, 2, 'Reply');
    const content = 'Quoted "reply"\nnext line';
    await submit(tester, content);
    expect(requests('send').single, ['comic', 'ep-a', content, 'root']);
    expect(requests('chapter').last, ['comic', 'ep-a', 1, 'root']);
    expect(requests('chapter'), hasLength(4));
    await resolve(tester, 3, 'Fresh reply');
    expect(find.text('Fresh reply'), findsOneWidget);
    expect(requests('ordinary'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rebuilding during initial loading does not request twice',
      (tester) async {
    await panel(tester);
    await open(tester);
    tester.binding.buildOwner!.reassemble(tester.binding.rootElement!);
    await pump(tester);
    expect(requests('chapter'), hasLength(1));
    await resolve(tester, 0, 'Loaded once');
    expect(find.text('Loaded once'), findsOneWidget);
  });

  for (final id in [null, '', ' ']) {
    testWidgets('a comment without a valid reply ID cannot open a thread: $id',
        (tester) async {
      await panel(tester);
      await open(tester);
      await resolve(tester, 0, 'No reply ID', replies: 2, id: id);
      final tile = tester.widget<CommentTile>(find.byType(CommentTile));
      expect(tile.onTap, isNull);
      expect(requests('chapter'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('load-only chapter source does not borrow ordinary sending',
      (tester) async {
    final readOnly = (await tester.runAsync(() => install('''
loadChapterComments: (...args) => {
  calls.push({kind: "chapter", args});
  return Promise.resolve({comments: []});
},
sendComment: () => { throw new Error("Ordinary send must stay separate"); }
''', key: 'read_only_chapter')))!;
    await panel(tester,
        data: CustomReadingData('comic', 'Comic', readOnly, {'ep': 'Chapter'}));
    await open(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.byIcon(Icons.send), findsNothing);
    expect(find.text('\u6682\u65e0\u8bc4\u8bba'), findsOneWidget);
    expect(requests('chapter'), hasLength(1));
  });

  testWidgets(
      'pagination error retries the same page and rebuild never retries',
      (tester) async {
    await panel(tester);
    await open(tester);
    await resolve(tester, 0, 'First', total: 2);
    await reject(tester, 1, 'Page failed');
    final retry = find.widgetWithIcon(TextButton, Icons.refresh);
    expect(retry, findsOneWidget);
    tester.binding.buildOwner!.reassemble(tester.binding.rootElement!);
    await pump(tester);
    expect(requests('chapter'), hasLength(2));
    await tester.tap(retry);
    await pump(tester);
    expect(requests('chapter').last, ['comic', 'ep-z', 2, null]);
    await resolve(tester, 2, 'Retried', total: 2);
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Retried'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty known pages wait for explicit continuation',
      (tester) async {
    await panel(tester);
    await open(tester);
    JsEngine()
        .runCode('pendingComments[0].resolve({comments: [], maxPage: 3});');
    await pump(tester);
    expect(requests('chapter'), hasLength(1));
    final more = find.widgetWithIcon(TextButton, Icons.expand_more);
    await tester.tap(more);
    await pump(tester);
    expect(requests('chapter').last[2], 2);
    await resolve(tester, 1, 'Second', total: 2);
    expect(find.text('Second'), findsOneWidget);
    expect(requests('chapter'), hasLength(2));
  });

  testWidgets('refresh failure preserves loaded comments and can retry',
      (tester) async {
    await panel(tester);
    await open(tester);
    await resolve(tester, 0, 'Saved online');
    await tester.tap(find.byTooltip(_refreshLabel));
    await pump(tester);
    expect(requests('chapter').last[2], 1);
    await reject(tester, 1, 'Refresh failed');
    expect(find.text('Saved online'), findsOneWidget);
    expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.refresh))
            .onPressed,
        isNotNull);
    await tester.tap(find.byTooltip(_refreshLabel));
    await pump(tester);
    await resolve(tester, 2, 'Refreshed');
    expect(find.text('Refreshed'), findsOneWidget);
    expect(find.text('Saved online'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('refresh invalidates an older in-flight page', (tester) async {
    await panel(tester);
    await open(tester);
    await resolve(tester, 0, 'First', total: 2);
    await tester.tap(find.byTooltip(_refreshLabel));
    await pump(tester);
    await resolve(tester, 2, 'Fresh');
    await resolve(tester, 1, 'Old second', total: 2);
    expect(find.text('Fresh'), findsOneWidget);
    expect(find.text('Old second'), findsNothing);
    expect(requests('chapter'), hasLength(3));
  });

  testWidgets('failed sending retains the draft and refreshes only on success',
      (tester) async {
    await panel(tester);
    await open(tester);
    await resolve(tester, 0, 'Original');
    JsEngine().runCode('sendResult = false');
    await submit(tester, 'Draft');
    expect(find.text('Original'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Draft');
    expect(requests('chapter'), hasLength(1));
    JsEngine().runCode('sendResult = true');
    await tester.tap(find.byIcon(Icons.send));
    await pump(tester);
    expect(requests('send'), hasLength(2));
    expect(requests('chapter'), hasLength(2));
    await resolve(tester, 1, 'After send');
    expect(find.text('After send'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  for (final changeSource in [false, true]) {
    testWidgets(
        'late chapter results are rejected after scope changes ($changeSource)',
        (tester) async {
      final logic = await panel(tester);
      await open(tester);
      if (changeSource) {
        ComicSource.sources = [];
        await tester.runAsync(() => install('', key: source.key));
      } else {
        logic.jumpToChapter(2);
        logic.jumpToChapter(1);
      }
      await resolve(tester, 0, 'Stale chapter');
      expect(find.text('Stale chapter'), findsNothing);
      expect(find.byType(NetworkError), findsOneWidget);
      expect(requests('chapter'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('closing during initial load does not start more requests',
      (tester) async {
    await panel(tester);
    await open(tester);
    App.navigatorKey.currentState!.pop();
    await pump(tester);
    await resolve(tester, 0, 'Late', total: 3);
    expect(find.text('Late'), findsNothing);
    expect(requests('chapter'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late send after closing does not refresh', (tester) async {
    await panel(tester);
    await open(tester);
    await resolve(tester, 0, 'Original');
    JsEngine().runCode('deferSend = true');
    await submit(tester, 'Pending');
    expect(requests('chapter'), hasLength(1));
    expect(JsEngine().runCode('typeof finishSend'), 'function');
    App.navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SourceCommentsPage), findsOneWidget);
    JsEngine().runCode('finishSend(true)');
    await pump(tester);
    expect(requests('chapter'), hasLength(1));
    expect(requests('send'), hasLength(1));
    await pump(tester);
    expect(find.byType(SourceCommentsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a covered route still accepts a send during its entrance',
      (tester) async {
    final logic = await panel(tester);
    final page = createReaderChapterComments(logic)!;
    final route = PageRouteBuilder<void>(
      transitionDuration: const Duration(seconds: 10),
      pageBuilder: (_, __, ___) => Scaffold(body: page),
    );
    final navigator = App.navigatorKey.currentState!;
    navigator.push(route);
    await pump(tester);
    await resolve(tester, 0, 'Original');
    JsEngine().runCode('deferSend = true');
    await submit(tester, 'Pending');
    expect(requests('send'), hasLength(1));
    navigator.push(SideBarRoute<void>(
        'Cover', const Center(child: Text('Covered')),
        width: 500));
    await pump(tester);
    expect(route.isCurrent, isFalse);
    expect(route.animation!.status, AnimationStatus.forward);
    JsEngine().runCode('finishSend(true)');
    await pump(tester);
    expect(requests('chapter'), hasLength(2));
    await resolve(tester, 1, 'After send');
    navigator.pop();
    await tester.pump(const Duration(seconds: 11));
    await pump(tester);
    expect(find.text('After send'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'same comic and chapter IDs stay isolated across source replacement',
      (tester) async {
    final other = (await tester
        .runAsync(() => install(_methods, key: 'second_chapter_ui')))!;
    Future<void> render(ComicSource owner) => tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (_, child) => OverlayWidget(child!),
          home: Scaffold(
            body: SourceCommentsPage.chapter(
              source: owner,
              comicId: 'comic',
              chapterId: 'same-chapter',
            ),
          ),
        ));
    await render(source);
    await pump(tester);
    await render(other);
    await pump(tester);
    await resolve(tester, 1, 'Second source');
    await resolve(tester, 0, 'First source');
    expect(find.text('Second source'), findsOneWidget);
    expect(find.text('First source'), findsNothing);
    expect(requests('chapter'), hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an old send cannot clear a new source draft or refresh its list',
      (tester) async {
    final other = (await tester
        .runAsync(() => install(_methods, key: 'second_chapter_ui')))!;
    Future<void> render(ComicSource owner) => tester.pumpWidget(MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (_, child) => OverlayWidget(child!),
          home: Scaffold(
            body: SourceCommentsPage.chapter(
              source: owner,
              comicId: 'comic',
              chapterId: 'same-chapter',
            ),
          ),
        ));
    await render(source);
    await pump(tester);
    await resolve(tester, 0, 'First source');
    JsEngine().runCode('deferSend = true');
    await submit(tester, 'Old draft');
    await render(other);
    await pump(tester);
    await resolve(tester, 1, 'Second source');
    await tester.enterText(find.byType(TextField), 'New draft');
    JsEngine().runCode('finishSend(true)');
    await pump(tester);
    expect(find.text('Second source'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'New draft');
    expect(requests('chapter'), hasLength(2));
    expect(requests('send'), hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

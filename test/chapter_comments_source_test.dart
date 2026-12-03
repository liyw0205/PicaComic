import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/network/cookie_jar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late SingleInstanceCookieJar jar;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-chapter-comments-');
    App.dataPath = root.path;
    await Directory('${root.path}/comic_source').create();
    jar = SingleInstanceCookieJar(':memory:');
    await JsEngine().init(throwOnError: true);
  });

  setUp(() {
    ComicSource.sources = [];
    JsEngine().runCode('ComicSource.sources = {}; globalThis.calls = [];');
  });

  tearDownAll(() async {
    ComicSource.sources = [];
    JsEngine().dispose();
    jar.dispose();
    SingleInstanceCookieJar.instance = null;
    await root.delete(recursive: true);
  });

  Future<ComicSource> install(String methods,
      {String key = 'chapter_fixture', ComicSourceParser? parser}) async {
    final source = await (parser ?? ComicSourceParser()).parse('''
class ChapterFixture extends ComicSource {
  name = "Chapter Fixture"
  key = "$key"
  version = "1.0.0"
  comic = { $methods }
}
''', 'fixture/$key.js');
    ComicSource.sources.add(source);
    return source;
  }

  test('old sources and non-function declarations have no chapter capability',
      () async {
    for (final methods in [
      '',
      'loadChapterComments: "not a function", sendChapterComment: false',
    ]) {
      ComicSource.sources = [];
      final source = await install(methods);
      expect(source.chapterCommentsLoader, isNull);
      expect(source.sendChapterCommentFunc, isNull);
    }
    expect(ComicSource.unknown('unknown').chapterCommentsLoader, isNull);
    expect(ComicSource.unknown('unknown').sendChapterCommentFunc, isNull);
  });

  test('chapter IDs, reply IDs and escaped text reach the actual JS hooks',
      () async {
    final source = await install('''
      loadChapterComments: async (...args) => {
        calls.push(args);
        return { comments: [{ userName: "User", content: "Text",
          replyCount: 2, id: 7 }], maxPage: 3 };
      },
      sendChapterComment: async (...args) => { calls.push(args); }
    ''');
    const comic = 'comic"\\\n';
    const chapter = 'chapter\u4e00';
    const content = 'content\u4e00\n"\\';
    final result = await source.chapterCommentsLoader!(comic, chapter, 2, '7');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.subData, 3);
    expect(result.data.single.id, '7');
    expect(result.data.single.replyCount, 2);
    expect(result.data.single.avatar, isNull);
    expect(result.data.single.time, isNull);
    expect(
        (await source.sendChapterCommentFunc!(comic, chapter, content, null))
            .success,
        isTrue);
    expect(JsEngine().runCode('calls'), [
      [comic, chapter, 2, '7'],
      [comic, chapter, content, null],
    ]);
  });

  for (final response in [
    'null',
    '{}',
    '{comments: null}',
    '{comments: [null]}',
    '{comments: [{content: 1}]}',
    '{comments: [{content: "ok", replyCount: -1}]}',
    '{comments: [], maxPage: "2"}',
    '{comments: [{content: "ok"}], maxPage: 0}',
  ]) {
    test('malformed chapter response is an error: $response', () async {
      final source =
          await install('loadChapterComments: async () => ($response)');
      expect(
          (await source.chapterCommentsLoader!('comic', 'chapter', 1, null))
              .error,
          isTrue);
    });
  }

  test('a successful empty page is distinct from a malformed response',
      () async {
    final source = await install(
        'loadChapterComments: async () => ({comments: [], maxPage: 0})');
    final result =
        await source.chapterCommentsLoader!('comic', 'chapter', 1, null);
    expect(result.error, isFalse);
    expect(result.data, isEmpty);
    expect(result.subData, 0);
  });

  test('invalid requests and explicit send failure never report success',
      () async {
    final source = await install('''
      loadChapterComments: async () => { calls.push("load");
        return {comments: []}; },
      sendChapterComment: async () => { calls.push("send"); return false; }
    ''');
    expect(
        (await source.chapterCommentsLoader!('comic', 'chapter', 0, null))
            .error,
        isTrue);
    expect(
        (await source.sendChapterCommentFunc!('comic', 'chapter', ' ', null))
            .error,
        isTrue);
    expect(JsEngine().runCode('calls'), isEmpty);
    expect(
        (await source.sendChapterCommentFunc!('comic', 'chapter', 'text', null))
            .error,
        isTrue);
    expect(JsEngine().runCode('calls'), ['send']);
  });

  test('ordinary comments retain their separate subId and hooks', () async {
    final source = await install('''
      loadComments: async (...args) => { calls.push(args);
        return {comments: [], maxPage: 1}; },
      loadChapterComments: async () => ({comments: []})
    ''');
    await source.commentsLoader!('comic', 'ordinary-sub-id', 1, null);
    expect(JsEngine().runCode('calls'), [
      ['comic', 'ordinary-sub-id', 1, null]
    ]);
  });

  test('a reused parser keeps each chapter hook bound to its own source',
      () async {
    final parser = ComicSourceParser();
    final first = await install('''
      loadChapterComments: async () => ({comments: [{content: "first"}]}),
      sendChapterComment: async () => { calls.push("first"); }
    ''', key: 'first_chapter', parser: parser);
    await install('''
      loadChapterComments: async () => ({comments: [{content: "second"}]}),
      sendChapterComment: async () => { calls.push("second"); }
    ''', key: 'second_chapter', parser: parser);
    final result =
        await first.chapterCommentsLoader!('comic', 'chapter', 1, null);
    expect(result.data.single.content, 'first');
    expect(
        (await first.sendChapterCommentFunc!('comic', 'chapter', 'text', null))
            .success,
        isTrue);
    expect(JsEngine().runCode('calls'), ['first']);
  });

  for (final replace in [false, true]) {
    test('source removal or replacement discards a late result ($replace)',
        () async {
      final source = await install('''
        loadChapterComments: async () => new Promise(resolve => {
          calls.push("load");
          globalThis.finishChapter = resolve;
        })
      ''');
      final pending =
          source.chapterCommentsLoader!('comic', 'chapter', 1, null);
      expect(JsEngine().runCode('typeof finishChapter'), 'function');
      ComicSource.sources = replace
          ? [
              ComicSource.named(
                  name: 'Replacement', key: source.key, filePath: 'other.js')
            ]
          : [];
      JsEngine().runCode('finishChapter({comments: [{content: "stale"}]})');
      expect((await pending).errorMessage, 'Comic Source Not Found');
      expect(
          (await source.chapterCommentsLoader!('comic', 'chapter', 1, null)
                  .timeout(const Duration(seconds: 2)))
              .errorMessage,
          'Comic Source Not Found');
      expect(JsEngine().runCode('calls'), ['load']);
    });

    test('source removal or replacement discards a late send ($replace)',
        () async {
      final source = await install('''
        sendChapterComment: async () => new Promise(resolve => {
          calls.push("send");
          globalThis.finishSend = resolve;
        })
      ''');
      final pending =
          source.sendChapterCommentFunc!('comic', 'chapter', 'text', null);
      expect(JsEngine().runCode('typeof finishSend'), 'function');
      ComicSource.sources = replace
          ? [
              ComicSource.named(
                  name: 'Replacement', key: source.key, filePath: 'other.js')
            ]
          : [];
      JsEngine().runCode('finishSend(true)');
      expect((await pending).errorMessage, 'Comic Source Not Found');
      expect(
          (await source.sendChapterCommentFunc!
                      ('comic', 'chapter', 'text', null)
                  .timeout(const Duration(seconds: 2)))
              .errorMessage,
          'Comic Source Not Found');
      expect(JsEngine().runCode('calls'), ['send']);
    });
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart' as custom;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comment_snapshots/capture.dart';
import 'package:pica_comic/foundation/comment_snapshots/settings.dart';
import 'package:pica_comic/foundation/comment_snapshots/store.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart' as eh;
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart' as jm;
import 'package:pica_comic/network/nhentai_network/models.dart' as nh;
import 'package:pica_comic/network/picacg_network/methods.dart' as pica;
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/ehentai/eh_comments_page.dart' as eh_page;
import 'package:pica_comic/pages/jm/jm_comments_page.dart' as jm_page;
import 'package:pica_comic/pages/nhentai/comments.dart' as nh_page;
import 'package:pica_comic/pages/picacg/comments_page.dart' as pica_page;
import 'package:pica_comic/pages/settings/comment_snapshot_setting.dart';
import 'package:pica_comic/tools/translations.dart';

pica.Comment _picaComment(String text) => pica.Comment('User', '', '', 1, text,
    2, 'thread', false, 0, null, null, '2026-12-04T00:00:00Z');

class _Pica extends pica.PicacgNetwork {
  _Pica() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);
  int calls = 0;
  @override
  Future<pica.Comments> getCommends(String id, {String type = 'comics'}) async {
    calls++;
    return pica.Comments([_picaComment('first')], id, 2, 1);
  }

  @override
  Future<Res<bool>> loadMoreCommends(pica.Comments comments,
      {String type = 'comics'}) async {
    calls++;
    comments.comments.add(_picaComment('second'));
    comments.loaded++;
    return const Res(true);
  }

  @override
  Future<pica.Reply> getReply(String id) async {
    calls++;
    return pica.Reply(id, 1, 1, [_picaComment('reply')]);
  }
}

class _SessionCookies extends Fake implements SingleInstanceCookieJar {
  List<Cookie> cookies = [];
  @override
  List<Cookie> loadForRequest(Uri uri) => cookies;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  void testCaptureWidgets(
      String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      // Keep the shared persistence queue outside individual FakeAsync scopes.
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

  late Directory root;
  late CommentSnapshotStore store;
  late List<custom.ComicSource> sources;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('comment-capture-');
    App.dataPath = App.cachePath = root.path;
    store = CommentSnapshotStore.instance;
    AppTranslation.translations = const {};
  });
  setUp(() async {
    sources = custom.ComicSource.sources;
    custom.ComicSource.sources = [];
    appdata.settings[CommentSnapshotSettings.index] = '0';
    await store.clearAll();
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    custom.ComicSource.sources = sources;
    appdata.settings[CommentSnapshotSettings.index] = '0';
  });
  tearDownAll(() async {
    store.closeForRestore();
    await root.delete(recursive: true);
  });

  final scope = CommentSnapshotScope.comic('fixture', 'comic');
  Future<void> save(CommentSnapshotCapture capture, Object run,
          {int page = 1}) =>
      capture.save(run, page, ['text'], (text) => SavedComment(content: text),
          maxPage: 2);

  test('default disabled capture never creates a snapshot', () async {
    final capture = CommentSnapshotCapture();
    await save(capture, capture.start(scope, isCurrent: () => true));
    expect(store.snapshot(scope), isNull);
    expect(CommentSnapshotSettings.enabled, isFalse);
  });

  test(
      'settings preserve old defaults, reject malformed values and roll back writes',
      () async {
    final defaults = Appdata().settings;
    expect(SettingsSchema.decode(defaults.sublist(0, 101), defaults)[101], '0');
    final malformed = List<String>.of(defaults)..[101] = 'true';
    expect(() => SettingsSchema.decode(malformed, defaults, strict: true),
        throwsFormatException);
    await CommentSnapshotSettings.save(true);
    expect(CommentSnapshotSettings.enabled, isTrue);
    await Directory('${root.path}/settings.tmp').create();
    try {
      await expectLater(CommentSnapshotSettings.save(false),
          throwsA(isA<FileSystemException>()));
      expect(CommentSnapshotSettings.enabled, isTrue);
    } finally {
      await Directory('${root.path}/settings.tmp').delete();
    }
    await CommentSnapshotSettings.save(false);
    expect(CommentSnapshotSettings.enabled, isFalse);
  });

  test('disable and reenable invalidate results started under previous setting',
      () async {
    await CommentSnapshotSettings.save(true);
    final capture = CommentSnapshotCapture();
    final run = capture.start(scope, isCurrent: () => true);
    await CommentSnapshotSettings.save(false);
    await CommentSnapshotSettings.save(true);
    await save(capture, run);
    expect(store.snapshot(scope), isNull);
  });

  test(
      'restoring the settings owner invalidates an old capture even with the same value',
      () async {
    appdata.settings[101] = '1';
    final capture = CommentSnapshotCapture();
    final run = capture.start(scope, isCurrent: () => true);
    appdata.settings = List.of(appdata.settings);
    await save(capture, run);
    expect(store.snapshot(scope), isNull);
  });

  for (final change in ['account', 'replacement', 'removal']) {
    test('capture rejects $change while a response is in flight', () async {
      appdata.settings[101] = '1';
      final source = custom.ComicSource.named(
          name: 'Fixture', key: 'fixture', filePath: '')
        ..data['account'] = ['old', 'synthetic-password'];
      custom.ComicSource.sources = [source];
      final capture = CommentSnapshotCapture();
      final run = capture.start(scope, isCurrent: () => true);
      if (change == 'account') source.data['account'] = ['new', 'different'];
      if (change == 'replacement')
        custom.ComicSource.sources = [
          custom.ComicSource.named(name: 'New', key: 'fixture', filePath: '')
        ];
      if (change == 'removal') custom.ComicSource.sources = [];
      await save(capture, run);
      expect(store.snapshot(scope), isNull);
    });
  }

  test(
      'cancel or restore rejects queued persistence without replacing saved data',
      () async {
    appdata.settings[101] = '1';
    final capture = CommentSnapshotCapture();
    var run = capture.start(scope, isCurrent: () => true);
    await save(capture, run);
    final release = Completer<void>();
    final maintenance = DataMaintenance.run(() => release.future);
    final pending = save(capture, run, page: 2);
    capture.cancel();
    release.complete();
    await maintenance;
    await pending;
    expect(store.readPage(scope, 2), isNull);
    run = capture.start(scope, isCurrent: () => true);
    store.closeForRestore();
    store.reopenForRestore();
    await save(capture, run);
    expect(store.snapshot(scope)!.savedPageCount, 1);
  });

  for (final name in ['access_token', 'api_key', 'authorization', 'igneous']) {
    test(
        'capture rejects a changed $name session without persisting credentials',
        () async {
      final previous = SingleInstanceCookieJar.instance;
      final jar = _SessionCookies()..cookies = [Cookie(name, 'old-secret')];
      SingleInstanceCookieJar.instance = jar;
      addTearDown(() => SingleInstanceCookieJar.instance = previous);
      final source = name == 'igneous' ? 'ehentai' : 'nhentai';
      final target = CommentSnapshotScope.comic(source, 'book');
      appdata.settings[101] = '1';
      final capture = CommentSnapshotCapture();
      var run = capture.start(target, isCurrent: () => true);
      await save(capture, run);
      final version = store.snapshot(target)!.version;
      run = capture.start(target, isCurrent: () => true);
      jar.cookies = [Cookie(name, 'new-secret')];
      await save(capture, run);
      expect(store.snapshot(target)!.version, version);
      expect(store.readPage(target, 1)!.encode(), isNot(contains('secret')));
    });
  }

  test('capture rejects a JM response after the session logs out', () async {
    final previousNetwork = JmNetwork.cache;
    final network = JmNetwork();
    addTearDown(() => JmNetwork.cache = previousNetwork);
    custom.ComicSource.sources = [
      custom.ComicSource.named(name: 'JM', key: 'jm', filePath: 'built-in')
    ];
    appdata.settings[101] = '1';
    final target = CommentSnapshotScope.comic('jm', 'book');
    final capture = CommentSnapshotCapture();
    final run = capture.start(target, isCurrent: () => true);
    await network.logout();
    await save(capture, run);
    expect(store.snapshot(target), isNull);
  });

  test('nh successful empty page saves and a failed refresh leaves it intact',
      () async {
    appdata.settings[101] = '1';
    var fail = false;
    var calls = 0;
    final logic = nh_page.NhentaiCommentsPageLogic('nh-id', loader: (_) async {
      calls++;
      return fail ? const Res.error('fixture error') : const Res([]);
    });
    addTearDown(logic.dispose);
    await logic.get();
    await DataMaintenance.waitForIdle();
    final nhScope = CommentSnapshotScope.comic('nhentai', 'nh-id');
    expect(store.snapshot(nhScope)!.isComplete, isTrue);
    expect(store.readPage(nhScope, 1)!.comments, isEmpty);
    final version = store.snapshot(nhScope)!.version;
    fail = true;
    logic.retry();
    await logic.get();
    await DataMaintenance.waitForIdle();
    expect(store.snapshot(nhScope)!.version, version);
    expect(calls, 2);
  });

  test('nh disposal prevents a late successful response from being saved',
      () async {
    appdata.settings[101] = '1';
    final result = Completer<Res<List<nh.NhentaiComment>>>();
    final logic =
        nh_page.NhentaiCommentsPageLogic('late', loader: (_) => result.future);
    final load = logic.get();
    logic.dispose();
    result.complete(Res([nh.NhentaiComment('Author', '', 'late', 0)]));
    await load;
    await DataMaintenance.waitForIdle();
    expect(
        store.snapshot(CommentSnapshotScope.comic('nhentai', 'late')), isNull);
  });

  test('eh keeps the actual gallery link and no authentication payload',
      () async {
    appdata.settings[101] = '1';
    const link = 'https://e-hentai.org/g/123/gallery-token/';
    final logic = eh_page.CommentsPageLogic(loader: (url) async {
      expect(url, link);
      return Res([eh.Comment('id', 'User', 'text', 'date', 2, null)]);
    });
    addTearDown(logic.dispose);
    await logic.get(link);
    await DataMaintenance.waitForIdle();
    final saved =
        store.readPage(CommentSnapshotScope.comic('ehentai', link), 1)!;
    expect(saved.comments.single.score, 2);
    expect(saved.toJson(), isNot(contains('auth')));
    expect(
        store.snapshot(CommentSnapshotScope.comic('ehentai', '123')), isNull);
  });

  test(
      'jm chapter uses its parent book and real chapter IDs and saves loaded replies',
      () async {
    appdata.settings[101] = '1';
    final chapter = CommentSnapshotScope.chapter('jm', 'book', 'chapter');
    var calls = 0;
    final logic = jm_page.JmCommentsPageLogic(2, snapshotScope: chapter,
        loader: (id, page, mode) async {
      expect(id, 'chapter');
      expect(mode, 'all');
      calls++;
      return Res([
        jm.Comment('$page', '', 'User', 'date', '$page',
            [jm.Comment('reply-$page', '', 'Reply', 'date', 'reply', [])])
      ], subData: 2);
    });
    addTearDown(logic.dispose);
    await logic.get('chapter');
    await DataMaintenance.waitForIdle();
    expect(store.snapshot(chapter)!.isComplete, isFalse);
    await logic.loadMore('chapter');
    await DataMaintenance.waitForIdle();
    expect(store.snapshot(chapter)!.isComplete, isTrue);
    expect(store.readPage(chapter, 2)!.comments.single.replies.single.id,
        'reply-2');
    expect(store.snapshot(CommentSnapshotScope.comic('jm', 'chapter')), isNull);
    expect(calls, 2);
  });

  test('pica root and reply capture only newly loaded pages in separate scopes',
      () async {
    appdata.settings[101] = '1';
    final old = pica.PicacgNetwork.cache;
    final network = _Pica();
    pica.PicacgNetwork.cache = network;
    addTearDown(() => pica.PicacgNetwork.cache = old);
    final rootScope = CommentSnapshotScope.comic('picacg', 'book');
    final logic = pica_page.CommentsPageLogic();
    final reply =
        pica_page.ReplyPageLogic(snapshotScope: rootScope.reply('thread'));
    addTearDown(logic.dispose);
    addTearDown(reply.dispose);
    await logic.loadInitial('book', 'comics');
    await DataMaintenance.waitForIdle();
    await logic.loadMore('comics');
    await reply.loadInitial('thread');
    await DataMaintenance.waitForIdle();
    expect(store.readPage(rootScope, 1)!.comments.single.content, 'first');
    expect(store.readPage(rootScope, 2)!.comments.single.content, 'second');
    expect(store.snapshot(rootScope)!.isComplete, isTrue);
    expect(
        store.readPage(rootScope.reply('thread'), 1)!.comments.single.content,
        'reply');
    expect(network.calls, 3);
  });

  test('custom capture saves comments in the actual subId scope', () async {
    appdata.settings[101] = '1';
    final source = custom.ComicSource.named(
        name: 'Fixture',
        key: 'fixture',
        filePath: '',
        commentsLoader: (id, subId, page, reply) async => const Res(
            [custom.Comment('User', null, 'saved text', null, null, null)],
            subData: 1));
    custom.ComicSource.sources = [source];
    final capture = CommentSnapshotCapture();
    final scope =
        CommentSnapshotScope.comic('fixture', 'comic', subId: 'stable-sub');
    final run = capture.start(scope, isCurrent: () => true);
    final result = await source.commentsLoader!('comic', 'stable-sub', 1, null);
    await capture.save(
        run,
        1,
        result.data,
        (comment) =>
            SavedComment(content: comment.content, userName: comment.userName),
        maxPage: result.subData);
    await DataMaintenance.waitForIdle();
    expect(store.readPage(scope, 1)!.comments.single.content, 'saved text');
    capture.cancel();
  });

  testCaptureWidgets(
      'custom online result saves real subId without extra page requests',
      (tester) async {
    var calls = 0;
    final source = custom.ComicSource.named(
        name: 'Fixture',
        key: 'fixture',
        filePath: '',
        commentsLoader: (id, subId, page, reply) async {
          expect(id, 'comic');
          expect(subId, 'stable-sub');
          expect(page, 1);
          calls++;
          return const Res(
              [custom.Comment('User', null, 'saved text', null, null, null)],
              subData: 1);
        });
    custom.ComicSource.sources = [source];
    appdata.settings[101] = '1';
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: SourceCommentsPage(
                comicId: 'comic', source: source, subId: 'stable-sub'))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text('saved text'), findsOneWidget);
    await DataMaintenance.waitForIdle();
    final savedScope =
        CommentSnapshotScope.comic('fixture', 'comic', subId: 'stable-sub');
    expect(
        store.readPage(savedScope, 1)!.comments.single.content, 'saved text');
    expect(store.snapshot(scope), isNull);
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testCaptureWidgets(
      'setting uses a default-off switch and persists a user change',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(body: CommentSnapshotSetting())));
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNotNull);
    await tester.tap(find.byType(SwitchListTile));
    await DataMaintenance.waitForIdle();
    await tester.pump(const Duration(milliseconds: 350));
    expect(CommentSnapshotSettings.enabled, isTrue);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in ['account', 'replacement', 'removal', 'pop']) {
    testCaptureWidgets('custom late $change response keeps the saved version',
        (tester) async {
      appdata.settings[101] = '1';
      final result = Completer<Res<List<custom.Comment>>>();
      final source = custom.ComicSource.named(
          name: 'Fixture',
          key: 'fixture',
          filePath: '',
          commentsLoader: (_, __, ___, ____) => result.future)
        ..data['account'] = ['old', 'synthetic'];
      custom.ComicSource.sources = [source];
      await store.savePage(store.begin(scope),
          CommentSnapshotPage(1, [SavedComment(content: 'existing')]));
      final version = store.snapshot(scope)!.version;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
          navigatorKey: navigator,
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: const Scaffold()));
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => Scaffold(
              body: SourceCommentsPage(source: source, comicId: 'comic')))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      switch (change) {
        case 'account':
          source.data['account'] = ['new', 'synthetic'];
        case 'replacement':
          custom.ComicSource.sources = [
            custom.ComicSource.named(
                name: 'Replacement', key: 'fixture', filePath: '')
          ];
        case 'removal':
          custom.ComicSource.sources = [];
        case 'pop':
          navigator.currentState!.pop();
          await tester.pump();
      }
      result.complete(const Res(
          [custom.Comment('User', null, 'late', null, null, null)],
          subData: 1));
      await tester.pump();
      await DataMaintenance.waitForIdle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(store.snapshot(scope)!.version, version);
      expect(store.readPage(scope, 1)!.comments.single.content, 'existing');
    });
  }
}

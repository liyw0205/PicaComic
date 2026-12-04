import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/picacg/my_comments_page.dart';
import 'package:pica_comic/tools/translations.dart';

Map<String, dynamic> _userComment(String id,
        {String comicId = 'comic-1', String title = 'Comic title'}) =>
    {
      '_id': id,
      'content': 'Comment $id',
      'created_at': '2026-12-04T00:00:00Z',
      'likesCount': 4,
      'commentsCount': 2,
      'isLiked': true,
      '_comic': {'_id': comicId, 'title': title},
    };

Map<String, dynamic> _response({
  required int page,
  required int pages,
  List<Map<String, dynamic>> docs = const [],
}) =>
    {
      'data': {
        'comments': {
          'page': page,
          'pages': pages,
          'docs': docs,
        },
      },
    };

PicacgUserComments _comments(int page, String id, {int pages = 3}) =>
    PicacgUserComments(
      page: page,
      pages: pages,
      items: [
        PicacgUserComment(
          id: id,
          content: 'Comment $id',
          comicId: 'comic-$id',
          comicTitle: 'Comic $id',
          time: '2026-12-04T00:00:00Z',
          likes: 1,
          replies: 2,
          isLiked: false,
        ),
      ],
    );

class _ApiFixture extends PicacgNetwork {
  _ApiFixture() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);

  final urls = <String>[];
  Map<String, dynamic> body = _response(page: 1, pages: 0);

  @override
  Future<Res<Map<String, dynamic>>> get(String url,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool log = true}) async {
    urls.add(url);
    return Res(body);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};

  group('Picacg my comments API', () {
    test('loads the authenticated user comments page', () async {
      final api = _ApiFixture()
        ..body = _response(
          page: 2,
          pages: 4,
          docs: [_userComment('one', comicId: 'comic-42', title: 'Work 42')],
        );

      final result = await api.getMyComments(2);

      expect(api.urls, [
        'https://picaapi.picacomic.com/users/my-comments?page=2',
      ]);
      expect(result.success, isTrue);
      expect(result.data.page, 2);
      expect(result.data.pages, 4);
      expect(result.data.items.single.comicId, 'comic-42');
      expect(result.data.items.single.comicTitle, 'Work 42');
      expect(result.data.items.single.toComment(null).id, 'one');
    });

    test('valid empty page differs from malformed data', () async {
      final api = _ApiFixture();
      final empty = await api.getMyComments(1);
      expect(empty.success, isTrue);
      expect(empty.data.items, isEmpty);

      api.body = {
        'data': {'comments': <String, dynamic>{}}
      };
      final malformed = await api.getMyComments(1);
      expect(malformed.error, isTrue);
      expect(malformed.dataOrNull, isNull);
    });

    test('rejects invalid requested page before making a request', () async {
      final api = _ApiFixture();

      expect((await api.getMyComments(0)).error, isTrue);
      expect(api.urls, isEmpty);
    });
  });

  group('PicacgMyCommentsLogic', () {
    test('refresh failure preserves comments and retry replaces the page',
        () async {
      var failRefresh = false;
      final calls = <int>[];
      final logic = PicacgMyCommentsLogic(
        monitorSession: false,
        sessionReader: () => 'account-a',
        loader: (page) async {
          calls.add(page);
          if (page == 1 && failRefresh) {
            return const Res.error('refresh failed');
          }
          return Res(_comments(page, 'item-$page'));
        },
      );
      addTearDown(logic.dispose);

      await logic.loadInitial();
      await logic.loadNextPage();
      failRefresh = true;
      await logic.refreshPage();
      expect(logic.page, 2);
      expect(logic.items.map((item) => item.id), ['item-1', 'item-2']);
      expect(logic.errorMessage, 'refresh failed');

      failRefresh = false;
      await logic.retry();
      expect(calls, [1, 2, 1, 1]);
      expect(logic.page, 1);
      expect(logic.items.map((item) => item.id), ['item-1']);
      expect(logic.errorMessage, isNull);
    });

    test('failed next page retains loaded items and retries that page',
        () async {
      var failPageTwo = true;
      final calls = <int>[];
      final logic = PicacgMyCommentsLogic(
        monitorSession: false,
        sessionReader: () => 'account-a',
        loader: (page) async {
          calls.add(page);
          if (page == 2 && failPageTwo) {
            return const Res.error('page failed');
          }
          return Res(_comments(page, 'item-$page'));
        },
      );
      addTearDown(logic.dispose);

      await logic.loadInitial();
      await logic.loadNextPage();
      expect(logic.page, 1);
      expect(logic.items.single.id, 'item-1');
      expect(logic.errorMessage, 'page failed');

      failPageTwo = false;
      await logic.retry();
      expect(calls, [1, 2, 2]);
      expect(logic.page, 2);
      expect(logic.items.map((item) => item.id), ['item-1', 'item-2']);
    });

    test('pagination ignores duplicate comment IDs', () async {
      final logic = PicacgMyCommentsLogic(
        monitorSession: false,
        sessionReader: () => 'account-a',
        loader: (page) async => Res(PicacgUserComments(
          page: page,
          pages: 2,
          items: page == 1
              ? [_comments(1, 'same').items.single]
              : [
                  _comments(2, 'same').items.single,
                  _comments(2, 'new').items.single,
                ],
        )),
      );
      addTearDown(logic.dispose);

      await logic.loadInitial();
      await logic.loadNextPage();

      expect(logic.items.map((item) => item.id), ['same', 'new']);
    });

    test('account switch clears old private comments and reloads', () async {
      var session = 'account-a';
      final calls = <int>[];
      final logic = PicacgMyCommentsLogic(
        monitorSession: false,
        sessionReader: () => session,
        loader: (page) async {
          calls.add(page);
          return Res(_comments(page, session));
        },
      );
      addTearDown(logic.dispose);
      await logic.loadInitial();
      expect(logic.items.single.id, 'account-a');

      session = 'account-b';
      logic.checkSession();
      await Future<void>.delayed(Duration.zero);

      expect(calls, [1, 1]);
      expect(logic.items.single.id, 'account-b');
      expect(logic.errorMessage, isNull);
    });

    test('late old-account response is discarded after account switch',
        () async {
      var session = 'account-a';
      final oldResult = Completer<Res<PicacgUserComments>>();
      final logic = PicacgMyCommentsLogic(
        monitorSession: false,
        sessionReader: () => session,
        loader: (page) => session == 'account-a'
            ? oldResult.future
            : Future.value(Res(_comments(page, 'account-b'))),
      );
      addTearDown(logic.dispose);

      final oldLoad = logic.loadInitial();
      session = 'account-b';
      logic.checkSession();
      oldResult.complete(Res(_comments(1, 'account-a')));
      await oldLoad;
      await Future<void>.delayed(Duration.zero);

      expect(logic.items.single.id, 'account-b');
    });

    test('dispose invalidates pending response and stops session timer',
        () async {
      final pending = Completer<Res<PicacgUserComments>>();
      final logic = PicacgMyCommentsLogic(
        sessionReader: () => 'account-a',
        loader: (_) => pending.future,
      );
      final load = logic.loadInitial();
      logic.dispose();
      pending.complete(Res(_comments(1, 'late')));
      await load;

      expect(logic.items, isEmpty);
      expect(logic.isDisposed, isTrue);
    });
  });

  testWidgets('page shows comments and explicit empty state', (tester) async {
    var empty = false;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: PicacgMyCommentsPage(
        monitorSession: false,
        sessionReader: () => 'account-a',
        loader: (_) async => Res(empty
            ? const PicacgUserComments(page: 1, pages: 0, items: [])
            : _comments(1, 'one', pages: 1)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Comment one'), findsOneWidget);
    expect(find.text('Comic one'), findsOneWidget);

    empty = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('暂无评论'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

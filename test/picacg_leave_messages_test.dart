import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/picacg_network/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/picacg/leave_messages_page.dart';
import 'package:pica_comic/tools/translations.dart';

Map<String, dynamic> _comment(String id, {String content = 'Message'}) => {
      '_id': id,
      'content': content,
      'created_at': '2026-12-04T00:00:00Z',
      'commentsCount': 2,
      'likesCount': 3,
      'isLiked': false,
      '_user': {
        '_id': 'user-$id',
        'name': 'User $id',
        'level': 4,
        'slogan': 'hello',
        'character': 'https://example.test/frame.png',
        'avatar': {'fileServer': 'https://example.test', 'path': 'avatar.png'},
      },
    };

Map<String, dynamic> _response({
  required int pages,
  required int total,
  int limit = 20,
  List<Map<String, dynamic>> docs = const [],
  List<Map<String, dynamic>> topComments = const [],
}) =>
    {
      'data': {
        'comments': {
          'pages': pages,
          'total': total,
          'limit': limit,
          'docs': docs,
        },
        'topComments': topComments,
      },
    };

LeaveMessages _page(int page, String id, {int pages = 3}) => LeaveMessages(
      page: page,
      pages: pages,
      total: 45,
      limit: 20,
      items: [
        LeaveMessageItem(
          Comment('User $id', '', 'user-$id', 1, id, 0, id, false, 0, null,
              null, '2026-12-04T00:00:00Z'),
          45 - ((page - 1) * 20),
        ),
      ],
    );

class _ApiFixture extends PicacgNetwork {
  _ApiFixture() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);

  final urls = <String>[];
  Map<String, dynamic> body = _response(pages: 1, total: 0);
  List<String> sent = [];

  @override
  Future<Res<Map<String, dynamic>>> get(String url,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool log = true}) async {
    urls.add(url);
    return Res(body);
  }

  @override
  Future<bool> comment(String id, String text, bool isReply,
      {String type = 'comics'}) async {
    sent.add('$id:$text:$isReply:$type');
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};

  group('Picacg leave message API', () {
    test('requests the fixed board and parses pinned comments and floors',
        () async {
      final api = _ApiFixture()
        ..body = _response(
          pages: 3,
          total: 42,
          topComments: [_comment('pinned'), _comment('duplicate')],
          docs: [
            _comment('duplicate'),
            _comment('floor-41'),
            _comment('floor-40'),
          ],
        );

      final result = await api.getLeaveMessages(1);

      expect(result.success, isTrue);
      expect(api.urls, [
        'https://picaapi.picacomic.com/comics/5822a6e3ad7ede654696e482/comments?page=1',
      ]);
      expect(result.data.items.map((item) => item.comment.id), [
        'pinned',
        'duplicate',
        'floor-41',
        'floor-40',
      ]);
      expect(result.data.items.map((item) => item.floor), [null, null, 41, 40]);
      expect(result.data.items.first.comment.avatarUrl,
          'https://example.test/static/avatar.png');
      expect(result.data.items.first.comment.frame,
          'https://example.test/frame.png');
      expect(result.data.page, 1);
      expect(result.data.pages, 3);

      final secondPage = await api.getLeaveMessages(2);
      expect(api.urls.last, endsWith('/comments?page=2'));
      expect(secondPage.data.items.map((item) => item.comment.id), [
        'duplicate',
        'floor-41',
        'floor-40',
      ]);
      expect(secondPage.data.items.every((item) => item.floor != null), isTrue);
    });

    test('malformed response is an error, not a successful empty page',
        () async {
      final api = _ApiFixture()
        ..body = {
          'data': {'comments': <String, dynamic>{}}
        };

      final result = await api.getLeaveMessages(1);

      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    });

    test('posting uses the fixed comic endpoint without reply mode', () async {
      final api = _ApiFixture();

      expect(await api.sendLeaveMessage('hello'), isTrue);
      expect(api.sent, ['5822a6e3ad7ede654696e482:hello:false:comics']);
    });
  });

  group('PicacgLeaveMessagesLogic', () {
    test('page failure keeps visible data and retries the failed page',
        () async {
      final calls = <int>[];
      var failPageTwo = true;
      final logic = PicacgLeaveMessagesLogic(loader: (page) async {
        calls.add(page);
        if (page == 2 && failPageTwo) {
          return const Res.error('page failed');
        }
        return Res(_page(page, 'item-$page'));
      });
      addTearDown(logic.dispose);

      await logic.loadPage(1);
      await logic.loadPage(2);
      expect(logic.page, 1);
      expect(logic.items.single.comment.id, 'item-1');
      expect(logic.errorMessage, 'page failed');

      failPageTwo = false;
      await logic.retry();
      expect(calls, [1, 2, 2]);
      expect(logic.page, 2);
      expect(logic.items.single.comment.id, 'item-2');
      expect(logic.errorMessage, isNull);
    });

    test('refresh failure preserves the current page and its comments',
        () async {
      var pageReady = false;
      final logic = PicacgLeaveMessagesLogic(loader: (page) async {
        if (page == 1 && pageReady) {
          return const Res.error('refresh failed');
        }
        return Res(_page(page, 'item-$page'));
      });
      addTearDown(logic.dispose);

      await logic.loadPage(1);
      await logic.loadPage(2);
      pageReady = true;
      await logic.refreshPage();

      expect(logic.page, 2);
      expect(logic.items.single.comment.id, 'item-2');
      expect(logic.errorMessage, 'refresh failed');
    });

    test('successful send prevents duplicates and returns to page one',
        () async {
      final sendResult = Completer<bool>();
      var sends = 0;
      final loads = <int>[];
      final logic = PicacgLeaveMessagesLogic(
        loader: (page) async {
          loads.add(page);
          return Res(_page(page, 'item-$page'));
        },
        sender: (_) {
          sends++;
          return sendResult.future;
        },
      );
      addTearDown(logic.dispose);
      await logic.loadPage(1);
      await logic.loadPage(3);
      logic.controller.text = 'new message';

      final first = logic.send();
      await logic.send();
      expect(sends, 1);

      sendResult.complete(true);
      await first;
      expect(loads, [1, 3, 1]);
      expect(logic.page, 1);
      expect(logic.controller.text, isEmpty);
      expect(logic.sending, isFalse);
    });

    test('result after disposal is ignored', () async {
      final pending = Completer<Res<LeaveMessages>>();
      final logic = PicacgLeaveMessagesLogic(loader: (_) => pending.future);
      final loading = logic.loadPage(1);
      logic.dispose();
      pending.complete(Res(_page(1, 'late')));
      await loading;
      expect(logic.items, isEmpty);
      expect(logic.isDisposed, isTrue);
    });
  });

  testWidgets('page shows pinned and numbered comments with page controls',
      (tester) async {
    var loads = 0;
    Map<String, dynamic> localAvatarComment(String id, String content) => {
          ..._comment(id, content: content),
          '_user': {
            '_id': 'user-$id',
            'name': 'User $id',
            'level': 1,
            'avatar': null,
            'character': null,
          },
        };
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: PicacgLeaveMessagesPage(loader: (page) async {
        loads++;
        return Res(LeaveMessages.fromJson(
          _response(
            pages: 2,
            total: 21,
            topComments: [localAvatarComment('pinned', 'Pinned note')],
            docs: [localAvatarComment('normal', 'Floor note')],
          ),
          page,
        ));
      }),
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));

    expect(loads, 1);
    expect(find.text('Pinned note'), findsOneWidget);
    expect(find.text('Floor note'), findsOneWidget);
    expect(find.textContaining('1 / 2'), findsOneWidget);
    expect(find.textContaining('置顶'), findsOneWidget);
    expect(find.textContaining('21楼'), findsOneWidget);

    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(find.textContaining('2 / 2'), findsOneWidget);

    await tester.tap(find.text('2 / 2'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '1');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(loads, 3);
    expect(find.textContaining('1 / 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

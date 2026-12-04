import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/comment_snapshots/download_identity.dart';
import 'package:pica_comic/foundation/comment_snapshots/online.dart';
import 'package:pica_comic/foundation/comment_snapshots/models.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/eh_network/eh_download_model.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart' as eh;
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart' as jm;
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/network/res.dart';

class _Pica extends Fake implements PicacgNetwork {
  final calls = <List<String>>[];
  @override
  Future<Comments> getCommends(String id, {String type = 'comics'}) async {
    calls.add([id, type]);
    return Comments([], id, 4, 1);
  }

  @override
  Future<Reply> getReply(String id) async {
    calls.add([id, 'reply']);
    return Reply(id, 1, 2, []);
  }
}

class _Jm extends Fake implements JmNetwork {
  final calls = <List<Object>>[];
  @override
  Future<Res<List<jm.Comment>>> getComment(String id, int page,
      [String mode = 'comments']) async {
    calls.add([id, page, mode]);
    return Res([jm.Comment('thread', '', 'User', 'date', 'text', [])],
        subData: 20);
  }
}

class _Eh extends Fake implements EhNetwork {
  final calls = <String>[];
  @override
  Future<Res<List<eh.Comment>>> getComments(String url) async {
    calls.add(url);
    return Res([eh.Comment('thread', 'User', 'text', 'date', 2, null)]);
  }
}

class _Cookies extends Fake implements SingleInstanceCookieJar {
  @override
  List<Cookie> loadForRequest(Uri uri) => [];
  @override
  String loadForRequestCookieHeader(Uri uri) => '';
  @override
  bool Function() responseCookieGuard(Uri uri) => () => true;
  @override
  void saveFromResponseCookieHeader(Uri uri, List<String> headers) {}
}

class _Adapter implements HttpClientAdapter {
  final paths = <String>[];
  int status = 200;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    paths.add(options.uri.path);
    return ResponseBody.fromString(
        jsonEncode([
          {
            'poster': {'username': 'User', 'avatar_url': 'avatar.png'},
            'body': 'NH text',
            'post_date': 1700000000,
          }
        ]),
        status,
        headers: {
          'content-type': ['application/json']
        });
  }

  @override
  void close({bool force = false}) {}
}

class _Comic extends Fake implements ComicItem {
  @override
  String get id => 'pica-book';
}

class _JmComic extends Fake implements jm.JmComicInfo {
  @override
  String get id => 'jm-book';
}

class _Gallery extends Fake implements eh.Gallery {
  @override
  String get link => 'https://e-hentai.org/g/123/token/';
}

class _UnsupportedDownload extends Fake implements DownloadedItem {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<ComicSource> oldSources;
  late PicacgNetwork? oldPica;
  late JmNetwork? oldJm;
  late EhNetwork? oldEh;
  late _Pica pica;
  late _Jm jmNetwork;
  late _Eh ehNetwork;

  setUp(() {
    oldSources = ComicSource.sources;
    oldPica = PicacgNetwork.cache;
    oldJm = JmNetwork.cache;
    oldEh = EhNetwork.cache;
    PicacgNetwork.cache = pica = _Pica();
    JmNetwork.cache = jmNetwork = _Jm();
    EhNetwork.cache = ehNetwork = _Eh();
    ComicSource.sources = [
      for (final key in ['picacg', 'jm', 'ehentai', 'nhentai'])
        ComicSource.named(name: key, key: key, filePath: 'built-in')
    ];
  });
  tearDown(() {
    ComicSource.sources = oldSources;
    PicacgNetwork.cache = oldPica;
    JmNetwork.cache = oldJm;
    EhNetwork.cache = oldEh;
  });

  test('creating built-in refresh actions does not request comments', () {
    for (final key in ['picacg', 'jm', 'nhentai']) {
      expect(commentSnapshotRefresher(CommentSnapshotScope.comic(key, 'book')),
          isNotNull);
    }
    expect(pica.calls, isEmpty);
    expect(jmNetwork.calls, isEmpty);
    expect(ehNetwork.calls, isEmpty);
  });

  test('pica root, type and replies use actual IDs and page metadata',
      () async {
    final root = CommentSnapshotScope.comic('picacg', 'book');
    final page = (await commentSnapshotRefresher(root)!()).data;
    expect((page.page, page.maxPage), (1, 4));
    await commentSnapshotRefresher(
        CommentSnapshotScope.comic('picacg', 'book', subId: 'fixture-type'))!();
    final reply =
        (await commentSnapshotRefresher(root.reply('thread'))!()).data;
    expect(reply.maxPage, 2);
    expect(pica.calls, [
      ['book', 'comics'],
      ['book', 'fixture-type'],
      ['thread', 'reply']
    ]);
  });

  test('jm book and chapter refresh never pass the download prefix', () async {
    final book = CommentSnapshotScope.comic('jm', 'book');
    final first = (await commentSnapshotRefresher(book)!()).data;
    final chapter = CommentSnapshotScope.chapter('jm', 'book', 'chapter');
    await commentSnapshotRefresher(chapter)!();
    expect(jmNetwork.calls, [
      ['book', 1, 'manhua'],
      ['chapter', 1, 'all']
    ]);
    expect(first.endReached, isFalse);
    expect(first.comments.single.content, 'text');
  });

  test('eh refresh preserves the gallery token and domain', () async {
    for (final domain in ['e-hentai.org', 'exhentai.org']) {
      final link = 'https://$domain/g/123/token/';
      final page = (await commentSnapshotRefresher(
              CommentSnapshotScope.comic('ehentai', link))!())
          .data;
      expect((page.maxPage, page.comments.single.score), (1, 2));
      expect(ehNetwork.calls.last, link);
    }
  });

  test('unsupported built-in ranges never invent an online request', () {
    final scopes = [
      for (final key in ['picacg', 'ehentai', 'nhentai'])
        CommentSnapshotScope.chapter(key, 'book', 'chapter'),
      CommentSnapshotScope.comic('jm', 'book', subId: 'scope'),
      CommentSnapshotScope.comic('jm', 'book', replyId: 'reply'),
      CommentSnapshotScope.comic('nhentai', 'book', replyId: 'reply'),
      for (final link in [
        '123',
        'http://e-hentai.org/g/123/token/',
        'https://invalid.test/g/123/token/',
        'https://e-hentai.org/g/123/'
      ])
        CommentSnapshotScope.comic('ehentai', link),
    ];
    for (final scope in scopes) {
      expect(commentSnapshotRefresher(scope), isNull);
    }
    expect(pica.calls, isEmpty);
    expect(jmNetwork.calls, isEmpty);
    expect(ehNetwork.calls, isEmpty);
  });

  test('a removed or replaced built-in source rejects the old refresh action',
      () async {
    final scope = CommentSnapshotScope.comic('picacg', 'book');
    final refresh = commentSnapshotRefresher(scope)!;
    ComicSource.sources = [];
    expect((await refresh()).error, isTrue);
    expect(commentSnapshotRefresher(scope), isNull);
    ComicSource.sources = [
      ComicSource.named(name: 'new', key: 'picacg', filePath: 'built-in')
    ];
    expect((await refresh()).error, isTrue);
    expect(pica.calls, isEmpty);
  });

  test('nh refresh uses the existing endpoint and does not invent reply IDs',
      () async {
    final oldCookies = SingleInstanceCookieJar.instance;
    final oldOverrides = HttpOverrides.current;
    final oldProxy = proxyHttpOverrides;
    final network = NhentaiNetwork();
    SingleInstanceCookieJar.instance = _Cookies();
    await network.init();
    final adapter = _Adapter();
    network.dio.httpClientAdapter = adapter;
    try {
      final refresh = commentSnapshotRefresher(
          CommentSnapshotScope.comic('nhentai', '674565'))!;
      final page = (await refresh()).data;
      expect(page.maxPage, 1);
      expect(page.comments.single.content, 'NH text');
      expect(page.comments.single.id, isNull);
      expect(page.comments.single.time, '2023-11-14T22:13:20.000Z');
      adapter.status = 500;
      expect((await refresh()).error, isTrue);
      expect(adapter.paths,
          ['/api/gallery/674565/comments', '/api/gallery/674565/comments']);
    } finally {
      network.dio.close(force: true);
      network.cookieJar = null;
      SingleInstanceCookieJar.instance = oldCookies;
      HttpOverrides.global = oldOverrides;
      proxyHttpOverrides = oldProxy;
    }
  });

  test('download identities come from actual source models, not display IDs',
      () {
    expect(downloadedCommentIdentity(DownloadedComic(_Comic(), [], null, [])),
        ('picacg', 'pica-book'));
    expect(downloadedCommentIdentity(DownloadedJmComic(_JmComic(), null, [])),
        ('jm', 'jm-book'));
    expect(downloadedCommentIdentity(DownloadedGallery(_Gallery(), null)),
        ('ehentai', 'https://e-hentai.org/g/123/token/'));
    for (final id in ['nhentai674565', '674565']) {
      expect(
          downloadedCommentIdentity(
              NhentaiDownloadedComic(id, '', null, '', [])),
          ('nhentai', '674565'));
    }
    expect(
        downloadedCommentIdentity(CustomDownloadedItem(
            0, [], null, 'download-id', '', '', [], 'custom', '', '', 'book')),
        ('custom', 'book'));
    expect(downloadedCommentIdentity(_UnsupportedDownload()), isNull);
  });
}

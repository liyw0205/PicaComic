import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/follow_updates/source_loader.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';

class _PicaNetwork extends PicacgNetwork {
  _PicaNetwork() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);

  final requests = <Uri>[];
  final cachePolicies = <CacheExpiredTime>[];
  final detail = <String, dynamic>{
    '_id': 'book',
    'title': 'Book',
    'epsCount': 3,
    'updated_at': '2026-12-03T00:00:00Z',
  };
  final pages = <Map<String, dynamic>>[
    {
      'pages': 2,
      'page': 1,
      'total': 3,
      'docs': [
        {'_id': 'chapter-three', 'title': 'Three', 'order': 3},
        {'_id': 'chapter-two', 'title': 'Two', 'order': 2},
      ],
    },
    {
      'pages': 2,
      'page': 2,
      'total': 3,
      'docs': [
        {'_id': 'chapter-one', 'title': 'One', 'order': 1},
      ],
    },
  ];
  int? failingPage;

  @override
  Future<Res<Map<String, dynamic>>> get(String url,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool log = true}) async {
    final uri = Uri.parse(url);
    requests.add(uri);
    cachePolicies.add(expiredTime);
    if (!uri.path.endsWith('/eps')) {
      return Res({
        'data': {'comic': detail}
      });
    }
    final page = int.parse(uri.queryParameters['page']!);
    if (page == failingPage) return const Res.error('fixture unavailable');
    return Res({
      'data': {'eps': pages[page - 1]}
    });
  }
}

JmComicInfo _jm({String id = 'book', Map<int, String>? series}) =>
    JmComicInfo.fromMap({
      'id': id,
      'name': 'Book',
      'author': <String>[],
      'description': '',
      'series': JmComicInfo.seriesToJsonMap(series ?? {1: 'chapter-id'}),
      'tags': <String>[],
      'works': <String>[],
      'actors': <String>[],
      'epNames': ['Chapter'],
    });

HtComicInfo _ht(Map<String, String>? chapters) =>
    HtComicInfo('book', '', 'Book', '', 1, const {}, '', '', '', 0, const [],
        chapters: chapters);

ComicSource _custom(
        {String source = 'fixture',
        String id = 'book',
        Map<String, String>? chapters,
        Map<String, List<String>> tags = const {},
        String? updatedAt,
        bool complete = true}) =>
    ComicSource.named(
        name: 'Fixture',
        key: 'fixture',
        filePath: 'fixture',
        loadComicInfo: (_) async => Res(ComicInfoData(
            'Book', '', '', '', tags, chapters, null, null, 0, null, source, id,
            updatedAt: updatedAt, chaptersComplete: complete)));

void main() {
  test('Pica retains API IDs and reader order across all episode pages',
      () async {
    final network = _PicaNetwork();
    final result =
        await FollowUpdateSourceLoader(picacg: network).load('picacg', 'book');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data.chapters!.map((chapter) => chapter.id),
        ['chapter-one', 'chapter-two', 'chapter-three']);
    expect(result.data.chapters!.map((chapter) => chapter.readerEpisode),
        [1, 2, 3]);
    expect(result.data.updatedAt, DateTime.utc(2026, 12, 3));
    expect(network.requests.map((uri) => uri.path),
        ['/comics/book', '/comics/book/eps', '/comics/book/eps']);
    expect(network.requests.skip(1).map((uri) => uri.queryParameters['page']),
        ['1', '2']);
    expect(network.cachePolicies.every((value) => value == CacheExpiredTime.no),
        isTrue);
  });

  test('legacy Pica chapter titles keep their existing reader order', () async {
    final network = _PicaNetwork();
    final result = await network.getEps('book');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data, ['One', 'Two', 'Three']);
    expect(network.requests.length, 2);
  });

  test('legacy reading does not require new stable identity metadata',
      () async {
    final network = _PicaNetwork();
    for (final page in network.pages) {
      for (final doc in page['docs'] as List) {
        (doc as Map).remove('_id');
        doc.remove('order');
      }
    }
    expect((await network.getEps('book')).data, ['One', 'Two', 'Three']);
    final update =
        await FollowUpdateSourceLoader(picacg: network).load('picacg', 'book');
    expect(update.error, isTrue);
    expect(update.dataOrNull, isNull);
    expect(update.errorMessage, contains('章节数据不完整'));
  });

  test('Pica checks reject wrong identities counts and inconsistent navigation',
      () async {
    for (final mutate in <void Function(_PicaNetwork)>[
      (network) => network.detail['_id'] = 'other-book',
      (network) => network.detail['epsCount'] = 4,
      (network) => (network.pages[1]['docs'] as List).single['order'] = 8,
    ]) {
      final network = _PicaNetwork();
      mutate(network);
      final result = await FollowUpdateSourceLoader(picacg: network)
          .load('picacg', 'book');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
      if (network.detail['_id'] != 'book') {
        expect(network.requests.length, 1);
      }
    }
  });

  test('Pica pagination never returns a partial or changing chapter baseline',
      () async {
    for (final mutate in <void Function(_PicaNetwork)>[
      (network) => network.pages[0]['pages'] = 0,
      (network) => network.pages[0]['pages'] = 1001,
      (network) => network.pages[1]['pages'] = 3,
      (network) => network.pages[1]['total'] = 4,
      (network) => network.pages[0]['total'] = 4,
      (network) => network.pages[1]['page'] = 1,
      (network) => network.pages[0]['docs'] = [],
      (network) =>
          (network.pages[1]['docs'] as List).single['_id'] = 'chapter-two',
    ]) {
      final network = _PicaNetwork();
      mutate(network);
      final result = await network.getEpisodes('book');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
      expect(network.requests.length, lessThanOrEqualTo(2));
    }
  });

  test('Pica network failure returns no partial chapters or implicit retry',
      () async {
    final network = _PicaNetwork()..failingPage = 2;
    final result =
        await FollowUpdateSourceLoader(picacg: network).load('picacg', 'book');
    expect(result.errorMessage, 'fixture unavailable');
    expect(result.dataOrNull, isNull);
    expect(network.requests.length, 3);
  });

  test(
      'JM chapter identity uses series values and navigation follows the reader',
      () async {
    var info = _jm(series: {9: 'chapter-a', 4: 'chapter-b'});
    final loader = FollowUpdateSourceLoader(loadJm: (_) async => Res(info));
    final old = (await loader.load('jm', 'book')).data;
    expect(
        old.chapters!.map((chapter) => chapter.id), ['chapter-a', 'chapter-b']);
    expect(old.chapters!.map((chapter) => chapter.readerEpisode), [1, 2]);
    info = _jm(series: {1: 'chapter-b', 2: 'chapter-a'});
    final change = (await loader.load('jm', 'book')).data.compareWith(old);
    expect(change.change, FollowUpdateChange.informationChanged);
    expect(change.added, isEmpty);
    expect(change.reordered, isTrue);
  });

  test('JM rejects wrong comic identity and duplicate chapter IDs', () async {
    for (final info in [
      _jm(id: 'other'),
      _jm(series: {1: 'duplicate', 2: 'duplicate'}),
    ]) {
      final result =
          await FollowUpdateSourceLoader(loadJm: (_) async => Res(info))
              .load('jm', 'book');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    }
  });

  test('HT preserves real chapter keys and leaves single albums unavailable',
      () async {
    var info = _ht({'real-id': 'Chapter'});
    final loader = FollowUpdateSourceLoader(loadHt: (_) async => Res(info));
    final result = await loader.load('htmanga', 'book');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data.chapters!.single.id, 'real-id');
    expect(result.data.chapters!.single.readerEpisode, 1);
    info = _ht(null);
    final single = await loader.load('htmanga', 'book');
    expect(single.error, isFalse);
    expect(single.data.canCheck, isFalse);
    expect(single.data.chapters, isNull);
  });

  test(
      'EH Hitomi and NH report unavailable without fabricated time or chapters',
      () async {
    var customLoads = 0;
    final loader = FollowUpdateSourceLoader(findSource: (_) {
      customLoads++;
      throw StateError('Built-in sources cannot use the custom loader');
    });
    for (final source in ['ehentai', 'hitomi', 'nhentai']) {
      final result = await loader.load(source, 'same-id');
      expect(result.error, isFalse, reason: result.errorMessage);
      expect(result.data.key, (source: source, id: 'same-id'));
      expect(result.data.canCheck, isFalse);
      expect(result.data.updatedAt, isNull);
      expect(result.data.chapters, isNull);
      expect(result.data.unavailableReason, isNotEmpty);
    }
    expect(customLoads, 0);
  });

  test('custom source requires matching identity and a complete chapter list',
      () async {
    for (final source in [
      _custom(source: 'other'),
      _custom(id: 'other'),
      _custom(chapters: {'chapter': 'Chapter'}, complete: false),
    ]) {
      final result = await FollowUpdateSourceLoader(findSource: (_) => source)
          .load('fixture', 'book');
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
    }
    final result = await FollowUpdateSourceLoader(
            findSource: (_) => _custom(chapters: {'chapter': 'Chapter'}))
        .load('fixture', 'book');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data.chapters!.single.id, 'chapter');
  });

  test(
      'custom timestamps use the explicit field instead of arbitrary tag dates',
      () async {
    var source = _custom(tags: {
      'time': ['2026-12-03T00:00:00Z'],
      'uploaded': ['2026-12-03T00:00:00Z'],
      'updated': ['2026-12-03T00:00:00Z'],
    });
    final loader = FollowUpdateSourceLoader(findSource: (_) => source);
    expect((await loader.load('fixture', 'book')).data.canCheck, isFalse);
    source = _custom(updatedAt: '2026-12-03T08:00:00+08:00');
    final result = await loader.load('fixture', 'book');
    expect(result.data.canCheck, isTrue);
    expect(result.data.updatedAt, DateTime.utc(2026, 12, 3));
    expect(result.data.chapters, isNull);
    source = _custom(updatedAt: '2026-02-30T00:00:00Z');
    expect((await loader.load('fixture', 'book')).data.canCheck, isFalse);
  });

  test('missing sources thrown failures and login errors return no baseline',
      () async {
    final missing = await FollowUpdateSourceLoader(findSource: (_) => null)
        .load('missing', 'book');
    expect(missing.error, isTrue);
    var calls = 0;
    final loader = FollowUpdateSourceLoader(loadJm: (_) async {
      calls++;
      if (calls == 1) throw StateError('fixture failed');
      return const Res.error('login expired');
    });
    expect((await loader.load('jm', 'book')).error, isTrue);
    expect((await loader.load('jm', 'book')).errorMessage, 'login expired');
    expect(calls, 2);
  });
}

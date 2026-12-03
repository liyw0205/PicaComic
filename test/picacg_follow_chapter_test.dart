import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';

class _Network extends PicacgNetwork {
  _Network() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);

  final requests = <Uri>[];
  final episodes = <Map<String, dynamic>>[
    {'_id': 'one', 'title': 'Same', 'order': 1},
    {'_id': 'two', 'title': 'Same', 'order': 2},
  ];
  final pages = <Map<String, dynamic>>[
    {
      'pages': 2,
      'page': 1,
      'total': 2,
      'docs': [
        {
          'media': {'fileServer': 'https://fixture', 'path': 'one.jpg'}
        }
      ]
    },
    {
      'pages': 2,
      'page': 2,
      'total': 2,
      'docs': [
        {
          'media': {'fileServer': 'https://fixture', 'path': 'two.jpg'}
        }
      ]
    },
  ];
  String? returnedChapter = 'two';
  String? failingPath;
  void Function(int)? beforePages;
  void Function()? afterPages;
  int epsRequests = 0;

  @override
  Future<Res<Map<String, dynamic>>> get(String url,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool log = true}) async {
    final uri = Uri.parse(url);
    requests.add(uri);
    expect(expiredTime, CacheExpiredTime.no);
    if (uri.path == failingPath) return const Res.error('fixture failure');
    if (uri.path.endsWith('/eps')) {
      epsRequests++;
      if (epsRequests > 1) afterPages?.call();
      return Res({
        'data': {
          'eps': {
            'pages': 1,
            'page': 1,
            'total': episodes.length,
            'docs': episodes.reversed.map(Map<String, dynamic>.of).toList(),
          }
        }
      });
    }
    final page = int.parse(uri.queryParameters['page']!);
    beforePages?.call(page);
    return Res({
      'data': {
        if (returnedChapter != null) 'ep': {'_id': returnedChapter},
        'pages': pages[page - 1],
      }
    });
  }
}

void main() {
  test('stable Pica chapter validates both sides of all page requests',
      () async {
    final network = _Network();
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data,
        ['https://fixture/static/one.jpg', 'https://fixture/static/two.jpg']);
    expect(network.requests.map((uri) => uri.path), [
      '/comics/book/eps',
      '/comics/book/order/2/pages',
      '/comics/book/order/2/pages',
      '/comics/book/eps',
    ]);
  });

  test('mapping change before load rejects without downloading any pages',
      () async {
    final network = _Network();
    network.episodes[1]['_id'] = 'replacement';
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isTrue);
    expect(network.requests.length, 1);
  });

  test('mapping change during load discards fetched pages', () async {
    final network = _Network();
    network.afterPages = () => network.episodes[1]['_id'] = 'replacement';
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isTrue);
    expect(result.dataOrNull, isNull);
    expect(network.epsRequests, 2);
  });

  test('response chapter mismatch rejects even when chapter list is unchanged',
      () async {
    final network = _Network()..returnedChapter = 'wrong';
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isTrue);
    expect(network.requests.length, 2);
  });

  test(
      'missing optional response identity still checks current chapter mapping',
      () async {
    final network = _Network()..returnedChapter = null;
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isFalse);
    expect(network.epsRequests, 2);
  });

  for (final failure in ['page', 'count', 'total', 'missing', 'unbounded']) {
    test('invalid $failure pagination cannot produce a successful chapter',
        () async {
      final network = _Network();
      switch (failure) {
        case 'page':
          network.pages[1]['page'] = 1;
        case 'count':
          network.pages[1]['pages'] = 3;
        case 'total':
          network.pages[1]['total'] = 4;
        case 'missing':
          network.pages[1]['docs'] = [];
        case 'unbounded':
          network.pages[0]['pages'] = 10001;
      }
      final result = await network.getComicContentForChapter('book', 'two', 2);
      expect(result.error, isTrue);
      expect(result.dataOrNull, isNull);
      expect(network.epsRequests, 1);
    });
  }

  test('request failure never returns partial page results', () async {
    final network = _Network();
    network.beforePages = (page) {
      if (page == 1) network.failingPath = '/comics/book/order/2/pages';
    };
    final result = await network.getComicContentForChapter('book', 'two', 2);
    expect(result.error, isTrue);
    expect(result.dataOrNull, isNull);
    expect(network.epsRequests, 1);
  });

  test('ordinary reader keeps its legacy content path without extra checks',
      () async {
    final network = _Network()..returnedChapter = 'anything';
    final result = await network.getComicContent('book', 2);
    expect(result.error, isFalse);
    expect(result.data.length, 2);
    expect(network.epsRequests, 0);
  });
}

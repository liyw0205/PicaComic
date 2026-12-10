import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:image/image.dart' as img;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/source_network_policy.dart';

class _RuleFixture {
  const _RuleFixture({
    required this.file,
    required this.key,
    required this.version,
    required this.comicId,
    required this.episode,
    required this.requiredRequests,
  });

  final String file;
  final String key;
  final String version;
  final String comicId;
  final String episode;
  final List<String> requiredRequests;
}

const _rules = <_RuleFixture>[
  _RuleFixture(
    file: 'copy_manga.js',
    key: 'copy_manga',
    version: '1.1.4',
    comicId: 'fixture-comic',
    episode: 'fixture-episode',
    requiredRequests: <String>[
      'GET api.copymanga.tv/api/v3/search/comic',
      'GET api.copymanga.tv/api/v3/comic2/fixture-comic',
      'GET api.copymanga.tv/api/v3/comic/fixture-comic/chapter2/fixture-episode',
      'GET api.copymanga.tv/api/v3/h5/homeIndex',
      'GET api.copymanga.tv/api/v3/member/collect/comics',
    ],
  ),
  _RuleFixture(
    file: 'baozi.js',
    key: 'baozi',
    version: '1.0.2',
    comicId: 'fixture-comic',
    episode: '0',
    requiredRequests: <String>[
      'GET www.twmanga.com/search',
      'GET www.twmanga.com/comic/fixture-comic',
      'GET www.twmanga.com/comic/chapter/fixture-comic/0_0.html',
      'GET www.twmanga.com',
      'GET www.twmanga.com/user/my_bookshelf',
    ],
  ),
  _RuleFixture(
    file: 'komiic.js',
    key: 'Komiic',
    version: '1.0.5',
    comicId: 'fixture-comic',
    episode: 'fixture-episode',
    requiredRequests: <String>[
      'POST komiic.com/api/query#searchComicAndAuthorQuery',
      'POST komiic.com/api/query#recentUpdate',
      'POST komiic.com/api/query#chapterByComicId',
      'POST komiic.com/api/query#imagesByChapterId',
      'POST komiic.com/api/query#folderComicIds',
      'POST komiic.com/api/query#getImageTicket',
    ],
  ),
  _RuleFixture(
    file: 'ikmmh.js',
    key: 'ikmmh',
    version: '1.1.3',
    comicId: 'https://ymcdnyfqdapp.ikmmh.com/book/fixture-comic/',
    episode: 'fixture-episode',
    requiredRequests: <String>[
      'GET ymcdnyfqdapp.ikmmh.com/search',
      'GET ymcdnyfqdapp.ikmmh.com/book/fixture-comic/',
      'GET ymcdnyfqdapp.ikmmh.com/chapter/fixture-comic/fixture-episode.html',
      'GET ymcdnyfqdapp.ikmmh.com/',
      'POST ymcdnyfqdapp.ikmmh.com/api/user/bookcase/ajax',
      'POST ymcdnyfqdapp.ikmmh.com/api/user/bookcase/add',
      'POST ymcdnyfqdapp.ikmmh.com/api/user/bookcase/del',
    ],
  ),
];

class _FixtureAdapter implements HttpClientAdapter {
  final requests = <String>[];
  final unmatched = <String>[];
  String baoziMode = 'normal';
  String newMode = 'normal';

  void reset() {
    requests.clear();
    unmatched.clear();
    baoziMode = 'normal';
    newMode = 'normal';
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final operation = _operation(options.data);
    final label = '${options.method} ${options.uri.host}${options.uri.path}'
        '${operation == null ? '' : '#$operation'}';
    requests.add(label);

    final body = switch (options.uri.host) {
      'api.copymanga.tv' => _copyManga(options),
      'www.twmanga.com' => _baozi(options),
      'komiic.com' => _komiic(operation),
      'ymcdnyfqdapp.ikmmh.com' => _ikmmh(options),
      'v4api.zaimanhua.com' => _zai(options),
      'comic.mkzcdn.com' => _mkz(options),
      'www.kaobei.org' => _kaobei(options),
      'www.dongmanmanhua.cn' => _dongman(options),
      'xapi.xinmanhua.net' => _xin(options),
      _ => null,
    };
    if (body == null) {
      unmatched.add(label);
      throw StateError('Unexpected fixture request: $label');
    }

    return ResponseBody.fromString(
      body,
      200,
      headers: <String, List<String>>{
        'content-type': [
          body.startsWith('<') ? 'text/html' : 'application/json'
        ],
      },
    );
  }

  String? _operation(Object? data) {
    try {
      final decoded = data is String ? jsonDecode(data) : data;
      if (decoded is Map) return decoded['operationName'] as String?;
    } catch (_) {
      return null;
    }
    return null;
  }

  String _json(Object value) => jsonEncode(value);

  Map<String, dynamic> _copyComic() => <String, dynamic>{
        'path_word': 'fixture-comic',
        'uuid': 'fixture-uuid',
        'name': 'Fixture comic',
        'cover': 'https://fixture.test/copy-cover.jpg',
        'brief': 'Fixture description',
        'author': <Map<String, String>>[
          <String, String>{'name': 'Fixture author'},
        ],
        'theme': <Map<String, String>>[
          <String, String>{'name': 'fixture'},
        ],
        'datetime_updated': '2026-01-01',
      };

  String? _copyManga(RequestOptions options) {
    final path = options.uri.path;
    if (path.endsWith('/search/comic')) {
      return _json({
        'results': {
          'total': 1,
          'list': [_copyComic()]
        },
      });
    }
    if (path.endsWith('/h5/homeIndex')) {
      final comic = _copyComic();
      return _json({
        'results': {
          'recComics': {
            'list': [comic]
          },
          'hotComics': [comic],
          'newComics': [comic],
          'finishComics': {
            'list': [comic]
          },
          'rankDayComics': {
            'list': [comic]
          },
          'rankWeekComics': {
            'list': [comic]
          },
          'rankMonthComics': {
            'list': [comic]
          },
        },
      });
    }
    if (path.endsWith('/member/collect/comics')) {
      return _json({
        'results': {
          'total': 1,
          'list': [_copyComic()]
        },
      });
    }
    if (path.endsWith('/member/collect/comic')) return _json({'results': {}});
    if (path.endsWith('/comic2/fixture-comic/query')) {
      return _json({
        'results': {'collect': null},
      });
    }
    if (path.endsWith('/comic2/fixture-comic')) {
      return _json({
        'results': {'comic': _copyComic()},
      });
    }
    if (path.endsWith('/group/default/chapters')) {
      return _json({
        'results': {
          'total': 1,
          'list': [
            {'uuid': 'fixture-episode', 'name': 'Chapter 1'},
          ],
        },
      });
    }
    if (path.endsWith('/chapter2/fixture-episode')) {
      return _json({
        'results': {
          'chapter': {
            'contents': [
              {'url': 'https://fixture.test/copy-1.jpg'},
              {'url': 'https://fixture.test/copy-2.jpg'},
            ],
            'words': [1, 0],
          },
        },
      });
    }
    return null;
  }

  String _baoziCard() => '''
<div class="comics-card">
  <a href="/comic/fixture-comic"><amp-img src="https://fixture.test/baozi-cover.jpg"></amp-img></a>
  <h3>Fixture comic</h3>
  <div class="tabs"><span>fixture</span></div>
  <small>Updated</small>
</div>
''';

  String _baoziDetail() => '''
<h1 class="comics-detail__title">Fixture comic</h1>
<div class="l-content"><div><div><amp-img src="https://fixture.test/baozi-cover.jpg"></amp-img></div></div></div>
<div class="comics-detail__author">Fixture author</div>
<div class="tag-list"><span>fixture</span></div>
<div class="supporting-text"><div><span><em>(2026-01-01)</em></span></div></div>
<p class="comics-detail__desc">Fixture description</p>
<div id="chapter-items"><div class="comics-chapters"><a href="/user/page_direct?comic_id=fixture-comic&amp;section_slot=0&amp;chapter_slot=0"><div><span>Chapter 1</span></div></a></div></div>
'''
      .replaceAll(
        'section_slot=0&amp;chapter_slot=0',
        baoziMode == 'section'
            ? 'chapter_slot=7&amp;section_slot=2'
            : 'section_slot=0&amp;chapter_slot=0',
      )
      .replaceAll(
        'comic_id=fixture-comic&amp;',
        baoziMode == 'wrong-comic'
            ? 'comic_id=other-comic&amp;'
            : 'comic_id=fixture-comic&amp;',
      );

  String _baoziFavorite() => '''
<div class="bookshelf-items">
  <h4><a href="/comic/fixture-comic">Fixture comic</a></h4>
  <amp-img src="https://fixture.test/baozi-cover.jpg"></amp-img>
  <div class="info"><ul>
    <li>Type</li><li>Author：Fixture author</li><li>State</li><li>Update</li>
    <li><a>Chapter 1</a></li>
  </ul></div>
</div>
''';

  String? _baozi(RequestOptions options) {
    final path = options.uri.path;
    if (path == '/search') return _baoziCard();
    if (path.isEmpty || path == '/') {
      return '<div class="index-recommend-items">'
          '${baoziMode == 'missing-title' ? '' : '<h2 class="catalog-title">Featured</h2>'}${_baoziCard()}</div>';
    }
    if (path == '/comic/fixture-comic') return _baoziDetail();
    if (path == '/comic/chapter/fixture-comic/2_7.html') {
      return _baoziImages(1, 1);
    }
    if (path == '/comic/chapter/fixture-comic/0_0.html') {
      if (baoziMode != 'normal') {
        final next = switch (baoziMode) {
          'cross' => '/comic/chapter/fixture-comic/0_1_2.html',
          'external' =>
            'https://other.test/comic/chapter/fixture-comic/0_0_2.html',
          _ => '/comic/chapter/fixture-comic/0_0_2.html',
        };
        return '${_baoziImages(1, 50)}<a href="$next">下一頁</a>';
      }
      return '<amp-img class="comic-contain__item" src="https://fixture.test/baozi-1.jpg"></amp-img>';
    }
    if (path == '/comic/chapter/fixture-comic/0_0_2.html') {
      if (baoziMode == 'failure') throw StateError('Fixture page failure');
      if (baoziMode == 'missing') return '<html>No images</html>';
      return '${_baoziImages(47, 54)}${baoziMode == 'loop' ? '<a href="/comic/chapter/fixture-comic/0_0.html">下一頁</a>' : ''}';
    }
    if (path == '/user/my_bookshelf') return _baoziFavorite();
    if (path == '/user/operation_v2') return _json({'ok': true});
    return null;
  }

  String _baoziImages(int first, int last) => [
        for (var i = first; i <= last; i++)
          '<amp-img class="comic-contain__item" data-src="https://fixture.test/baozi-$i.jpg"></amp-img>',
      ].join();

  String _zai(RequestOptions options) {
    if (newMode == 'bad') return '{broken';
    final comic = {
      'id': 101,
      'comic_py': 'fixture-comic',
      'title': 'Fixture comic',
      'cover': 'https://fixture.test/zai.jpg',
    };
    Object data;
    if (options.uri.path.endsWith('/comic/detail')) {
      data = {
        'comicInfo': {
          ...comic,
          'canRead': newMode != 'unavailable',
          'chapterList': [
            {
              'data': [
                {
                  'chapter_id': 12,
                  'chapter_title': 'Paid',
                  'chapter_order': 2,
                  'is_fee': true
                },
                {
                  'chapter_id': 11,
                  'chapter_title': 'Chapter 1',
                  'chapter_order': 1,
                  'is_fee': '0'
                },
              ],
            },
          ],
        },
      };
    } else if (options.uri.path.endsWith('/chapter/detail')) {
      data = {
        'chapterInfo': {
          'comic_id': newMode == 'mismatch' ? 999 : 101,
          'chapter_id': 11,
          'page_url':
              newMode == 'missing' ? [] : ['https://fixture.test/zai-1.jpg'],
        },
      };
    } else if (options.uri.path.contains('/rank/')) {
      data = [comic];
    } else {
      data = {
        'list': options.uri.queryParameters['page'] == '2' ? [] : [comic],
        'total': 1
      };
    }
    return _json({'errno': newMode == 'business' ? 1 : 0, 'data': data});
  }

  String _mkz(RequestOptions options) {
    if (newMode == 'bad') return '{broken';
    final comic = {
      'comic_id': '101',
      'title': 'Fixture comic',
      'cover': 'http://oss.mkzcdn.com/cover.jpg'
    };
    Object data;
    if (options.uri.path == '/comic/info/') {
      data = {...comic, 'comic_id': newMode == 'mismatch' ? '999' : '101'};
    } else if (options.uri.path == '/chapter/v1/') {
      data = [
        {
          'chapter_id': '11',
          'title': 'Chapter 1',
          'sort': '1',
          'is_vip': '0',
          'is_video': '0',
          'price': '0'
        },
        {
          'chapter_id': '12',
          'title': 'Chapter 1 lower',
          'sort': '1',
          'is_vip': '1',
          'is_video': '0',
          'price': '1'
        },
        {'chapter_id': '13', 'title': 'Video', 'is_vip': '0', 'is_video': '1'},
      ];
    } else if (options.uri.path == '/chapter/content/') {
      data = newMode == 'missing'
          ? []
          : [
              {'image': 'http://oss.mkzcdn.com/page.jpg'}
            ];
    } else {
      data = {
        'list': options.uri.queryParameters['page_num'] == '2' ? [] : [comic],
        'count': 1
      };
    }
    return _json({
      'code': newMode == 'business'
          ? '500'
          : newMode == 'empty'
              ? '199'
              : '200',
      'data': data
    });
  }

  String _kaobei(RequestOptions options) {
    if (newMode == 'bad') return '<html>Unexpected structure</html>';
    final path = options.uri.path;
    if (path.endsWith('/11.html')) {
      if (newMode == 'missing') return '<html>Missing data</html>';
      final data = base64Encode(utf8.encode(
          'http://tukaobei.haotu90.top/1.jpg\$qingtiandy\$https://fixture.test/2.webp'));
      return '<script>var qTcms_S_m_murl_e="$data";</script>';
    }
    if (path == '/gushi/fixture-comic/') {
      return '<div class="info"><p class="title">Fixture comic <span>8.4分</span></p></div>'
          '<div class="cover"><img src="https://fixture.test/cover.jpg"></div>'
          '<div id="chapterlistload"><a href="/gushi/fixture-comic/11.html">Chapter 1</a></div>';
    }
    if (options.uri.queryParameters['page'] == '2') {
      return '<ul class="mh-list"></ul>';
    }
    return '<ul class="mh-list"><li><div class="mh-item-tip"><a href="/gushi/fixture-comic/" title="Fixture comic漫画">'
        '<p class="mh-cover" style="background-image:url(https://fixture.test/cover.jpg)"></p>'
        '</a></div></li></ul>';
  }

  Map<String, dynamic> _komiicComic() => <String, dynamic>{
        'id': 'fixture-comic',
        'title': 'Fixture comic',
        'status': 'ONGOING',
        'year': 2026,
        'imageUrl': 'https://fixture.test/komiic-cover.jpg',
        'authors': [
          {'id': 'fixture-author', 'name': 'Fixture author'},
        ],
        'categories': [
          {'id': 'fixture-category', 'name': 'fixture'},
        ],
        'dateUpdated': '2026-01-01T00:00:00Z',
        'monthViews': 1,
        'views': 1,
        'favoriteCount': 1,
        'lastBookUpdate': '2026-01-01',
        'lastChapterUpdate': '2026-01-01',
      };

  String? _komiic(String? operation) {
    final comic = _komiicComic();
    final data = switch (operation) {
      'searchComicAndAuthorQuery' => {
          'searchComicsAndAuthors': {
            'comics': [comic],
            'authors': <Object>[],
          },
        },
      'recentUpdate' => {
          'recentUpdate': [comic],
        },
      'recommendComicById' => {
          'recommendComicById': <Object>[],
        },
      'chapterByComicId' => {
          'chaptersByComicId': [
            {
              'id': 'fixture-episode',
              'serial': '1',
              'type': 'chapter',
              'dateCreated': '2026-01-01',
              'dateUpdated': '2026-01-01',
              'size': 2,
            },
          ],
        },
      'comicByIds' => {
          'comicByIds': [comic],
        },
      'imagesByChapterId' => {
          'imagesByChapterId': [
            {
              'id': 'fixture-image',
              'kid': 'fixture-kid',
              'height': 1,
              'width': 1
            },
          ],
        },
      'myFolder' => {
          'folders': [
            {
              'id': 'fixture-folder',
              'key': 'fixture-folder',
              'name': 'Fixture folder'
            },
          ],
        },
      'folderComicIds' => {
          'folderComicIds': {
            'comicIds': ['fixture-comic']
          },
        },
      'getImageTicket' => {
          'getImageTicket': {
            'url': 'https://fixture.test/komiic-image.jpg',
            'ticket': 'fixture-ticket',
            'kid': 'fixture-kid',
            'width': 1,
            'height': 1,
            'expiresAt': '2026-01-01T00:00:00Z',
          },
        },
      'comicInAccountFolders' => {
          'comicInAccountFolders': <String>['fixture-folder'],
        },
      'addComicToFolder' => {'addComicToFolder': true},
      'removeComicToFolder' => {'removeComicToFolder': true},
      _ => null,
    };
    return data == null ? null : _json({'data': data});
  }

  String _dongman(RequestOptions options) {
    if (newMode == 'bad') return '<html>Invalid response</html>';
    const card =
        '<a class="card_item daily_card_item" href="/episodeList?titleNo=101">'
        '<img src="https://cdn.dongmanmanhua.cn/cover.jpg">'
        '<p class="subj">Fixture comic</p></a>';
    if (options.uri.path == '/dailySchedule') {
      return '<ul class="daily_card">$card</ul>';
    }
    if (options.uri.path == '/search') {
      return '<ul class="card_lst">${options.uri.queryParameters['page'] == '2' ? '' : card}</ul>'
          '<script>createPagination({recordCount: 1, currentPage: 1});</script>';
    }
    if (options.uri.path.contains('/viewer')) {
      return newMode == 'missing'
          ? '<html>Access required</html>'
          : '<div id="_imageList"><img data-url="https://cdn.dongmanmanhua.cn/page.jpg"></div>';
    }
    final page2 = options.uri.queryParameters['page'] == '2';
    if (page2 && newMode == 'directory-failure') {
      throw StateError('Directory page failure');
    }
    final episode = page2 && newMode != 'repeat-directory' ? '11' : '12';
    final href = newMode == 'mismatch'
        ? '//other.test/LOVE/fixture/viewer?title_no=101&amp;episode_no=$episode'
        : '//www.dongmanmanhua.cn/LOVE/fixture/viewer?title_no=101&amp;episode_no=$episode';
    return '<meta property="og:url" content="http://www.dongmanmanhua.cn/LOVE/fixture/list?title_no=101">'
        '<meta property="og:image" content="http://cdn-sns.dongmanmanhua.cn/cover.jpg">'
        '<h1 class="subj">Fixture comic</h1><p class="summary">Description</p>'
        '<ul id="_listUl"><li data-episode-no="$episode"><a href="$href"><span class="subj">Chapter $episode</span></a></li></ul>'
        '${page2 ? '' : '<div class="paginate"><a href="/LOVE/fixture/list?title_no=101&amp;page=2">2</a></div>'}';
  }

  String _xin(RequestOptions options) {
    if (newMode == 'bad') return '{broken';
    final attributes = {
      'wid': '101',
      'title': 'Fixture comic',
      'logo_detail': 'http://works.xinmanhua.net/cover.jpg',
      'chapter_count': 2,
      'isonline': 1,
    };
    final comic = {
      'type': 'worksinfos',
      'id': 'different-database-id',
      'attributes': attributes
    };
    if (options.uri.path.startsWith('/worksinfos/')) {
      return _json({
        'data': {
          ...comic,
          'relationships': {
            'chapters': {
              'data': [
                {'type': 'chapters', 'id': '11'},
                {'type': 'chapters', 'id': '12'}
              ]
            }
          }
        },
        'included': [
          {
            'type': 'digests',
            'id': '11',
            'attributes': {'title': 'Not a chapter'}
          },
          for (final ep in ['11', '12'])
            {
              'type': 'chapters',
              'id': ep,
              'attributes': {
                'wid': newMode == 'mismatch' ? '999' : '101',
                'title': 'Chapter $ep',
                'pages': newMode.startsWith('image-pages') ? 2 : 1,
                'ischarge': ep == '12' ? 1 : 0,
              }
            }
        ]
      });
    }
    if (options.uri.path.contains('/qualitywebs')) {
      final page = int.parse(options.uri.queryParameters['page'] ?? '1');
      if (page == 2 && newMode == 'image-pages-failure') {
        throw StateError('Image page failure');
      }
      return _json({
        'data': newMode == 'missing'
            ? []
            : [
                {
                  'type': 'qualitywebs',
                  'id': '1',
                  'attributes': {
                    'wid': newMode == 'image-mismatch' ? '999' : '101',
                    'chapid': 11,
                    'pageid': page,
                    'url': 'http://works.xinmanhua.net/101/1/w/$page.jpg'
                  }
                }
              ],
        'meta': {
          'pagination': {
            'total_pages': newMode.startsWith('image-pages') ? 2 : 1,
            'current_page': page
          }
        }
      });
    }
    return _json({
      'data': options.uri.queryParameters['page'] == '2' ? [] : [comic],
      'meta': {
        'pagination': {'total_pages': 1}
      }
    });
  }

  String _ikmmhHomeCard() => '''
<li>
  <a href="/book/fixture-comic/"><h4>Fixture comic</h4><img data-src="https://fixture.test/ikmmh-cover.jpg"></a>
  <div class="tag-wrap"><p>fixture</p></div>
</li>
''';

  String _ikmmhSearchCard() => '''
<div class="classification">
  <a href="/book/fixture-comic/">Fixture comic<img data-src="https://fixture.test/ikmmh-cover.jpg"></a>
  <p class="describe"><a>Updated</a></p>
</div>
''';

  String _ikmmhDetail() => '''
<h1 class="detail-title">Fixture comic</h1>
<div class="banner-img"><img data-src="https://fixture.test/ikmmh-cover.jpg"></div>
<p class="author">Fixture author</p>
<p class="ui-tag"><a>fixture</a></p>
<div class="detail-desc">Fixture description</div>
<div class="detail-info"><div><span><b>2026-01-01</b></span></div></div>
<ol class="chapter-list"><li data-chapter="fixture-episode"><a title="Chapter 1"></a></li></ol>
''';

  String? _ikmmh(RequestOptions options) {
    final path = options.uri.path;
    if (path == '/') {
      return '<ul class="panel-comic-r">${_ikmmhHomeCard()}</ul>';
    }
    if (path.startsWith('/search')) return _ikmmhSearchCard();
    if (path == '/book/fixture-comic/') return _ikmmhDetail();
    if (path == '/chapter/fixture-comic/fixture-episode.html') {
      return '<img class="lazy" data-src="https://fixture.test/ikmmh-1.jpg">';
    }
    if (path == '/api/user/bookcase/ajax') {
      return _json({
        'code': 0,
        'end': 1,
        'data': [
          {
            'name': 'Fixture comic',
            'author': 'Fixture author',
            'cover': 'https://fixture.test/ikmmh-cover.jpg',
            'info_url': '/book/fixture-comic/',
          },
        ],
      });
    }
    if (path == '/api/user/bookcase/add' || path == '/api/user/bookcase/del') {
      return _json({'code': 0});
    }
    return null;
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Dio dio;
  late _FixtureAdapter adapter;
  late SingleInstanceCookieJar cookieJar;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-remote-rules-');
    App.dataPath = '${root.path}/data';
    await Directory('${App.dataPath}/comic_source').create(recursive: true);
    cookieJar = SingleInstanceCookieJar('${App.dataPath}/cookies.db');
    adapter = _FixtureAdapter();
    dio = Dio(BaseOptions(
      responseType: ResponseType.plain,
      validateStatus: (status) => true,
    ))
      ..httpClientAdapter = adapter;
    await JsEngine().init(throwOnError: true, dio: dio);
  });

  tearDownAll(() async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    JsEngine().dispose();
    dio.close(force: true);
    cookieJar.dispose();
    SingleInstanceCookieJar.instance = null;
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Future<ComicSource> loadRule(String file) async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    final script =
        await File('test/fixtures/remote_sources/$file').readAsString();
    final source = await ComicSourceParser().parse(script, 'fixture/$file');
    source.data.clear();
    ComicSource.sources.add(source);
    SourceNetworkPolicy.instance.configure(source.key,
        const SourceNetworkConfig(minInterval: Duration.zero, maxRetries: 0));
    return source;
  }

  test('Baozi merges same-chapter pages without losing tail images', () async {
    adapter.reset();
    adapter.baoziMode = 'pages';
    final source = await loadRule('baozi.js');
    final detail = await source.loadComicInfo!('fixture-comic');
    expect(detail.success, isTrue, reason: detail.errorMessage);
    final pages = await source.loadComicPages!('fixture-comic', '0');
    expect(pages.success, isTrue, reason: pages.errorMessage);
    expect(pages.dataOrNull,
        [for (var i = 1; i <= 54; i++) 'https://fixture.test/baozi-$i.jpg']);
    expect(
        adapter.requests.where((r) => r.contains('0_0_2.html')), hasLength(1));
  });

  test('Baozi uses directory section/chapter slots, not ordinal chapter URLs',
      () async {
    adapter.reset();
    adapter.baoziMode = 'section';
    final source = await loadRule('baozi.js');
    expect((await source.loadComicInfo!('fixture-comic')).success, isTrue);
    final pages = await source.loadComicPages!('fixture-comic', '0');
    expect(pages.success, isTrue, reason: pages.errorMessage);
    expect(adapter.requests,
        contains('GET www.twmanga.com/comic/chapter/fixture-comic/2_7.html'));
    expect(adapter.requests.any((r) => r.contains('0_0.html')), isFalse);
  });

  test('Baozi rejects missing section titles and wrong directory identity',
      () async {
    adapter.reset();
    final source = await loadRule('baozi.js');
    adapter.baoziMode = 'missing-title';
    expect((await source.explorePages.single.loadMultiPart!()).error, isTrue);
    adapter.baoziMode = 'wrong-comic';
    expect((await source.loadComicInfo!('fixture-comic')).error, isTrue);
  });

  for (final mode in ['loop', 'cross', 'external', 'failure', 'missing']) {
    test('Baozi rejects $mode pagination instead of returning partial images',
        () async {
      adapter.reset();
      adapter.baoziMode = mode;
      final source = await loadRule('baozi.js');
      final pages = await source.loadComicPages!('fixture-comic', '0');
      expect(pages.error, isTrue);
      expect(pages.dataOrNull, isNull);
      expect(
          adapter.requests
              .any((r) => r.contains('other.test') || r.contains('0_1_2')),
          isFalse);
    });
  }

  for (final entry in [
    ('zaimanhua.js', 'fixture-comic', '11'),
    ('mkzhan.js', '101', '11'),
    ('kaobei.js', 'gushi/fixture-comic', '11'),
    ('dongman.js', '101', '11'),
    ('xinmanhua.js', '101', '11'),
  ]) {
    test('${entry.$1} satisfies search/detail/reading/explore in QuickJS',
        () async {
      adapter.reset();
      final source = await loadRule(entry.$1);
      final report = await ComicSourceContract.verify(
          source: source,
          comicId: entry.$2,
          episode: entry.$3,
          searchKeyword: 'fixture',
          maxPages: 2);
      expect(report.isValid, isTrue, reason: report.violations.join('\n'));
      final explore = source.explorePages.single;
      final home = explore.loadMultiPart != null
          ? await explore.loadMultiPart!()
          : await explore.loadPage!(1);
      expect(home.success, isTrue, reason: home.errorMessage);
      expect(home.dataOrNull, isNotEmpty);
      final detail = await source.loadComicInfo!(entry.$2);
      expect(detail.data.chapters!.keys.first, '11');
      final images = await source.loadComicPages!(entry.$2, '11');
      if (entry.$1 == 'mkzhan.js') {
        expect(detail.data.chapters, hasLength(3));
        expect(images.dataOrNull, ['https://oss.mkzcdn.com/page.jpg']);
        expect((await source.loadComicPages!(entry.$2, '12')).error, isTrue);
        expect((await source.loadComicPages!(entry.$2, '13')).error, isTrue);
      }
      if (entry.$1 == 'zaimanhua.js') {
        expect((await source.loadComicPages!(entry.$2, '12')).error, isTrue);
      }
      if (entry.$1 == 'kaobei.js') {
        expect(images.dataOrNull, [
          'https://tukaobei.haotu90.top/1.jpg',
          'https://fixture.test/2.webp'
        ]);
      }
      if (entry.$1 == 'dongman.js') {
        expect(detail.data.chapters!.keys, ['11', '12']);
        expect(adapter.requests,
            contains('GET www.dongmanmanhua.cn/LOVE/fixture/list'));
      }
      if (entry.$1 == 'xinmanhua.js') {
        expect(detail.data.chapters, hasLength(2));
        expect(detail.data.chapters!['11'], 'Chapter 11');
        expect((await source.loadComicPages!(entry.$2, '12')).error, isTrue);
        expect(adapter.requests,
            contains('POST xapi.xinmanhua.net/search/selfdefine'));
      }
      expect(source.account, isNull);
      expect(adapter.unmatched, isEmpty);
    });

    test('${entry.$1} exposes malformed responses and missing images',
        () async {
      adapter.reset();
      final source = await loadRule(entry.$1);
      adapter.newMode = 'bad';
      expect((await source.loadComicInfo!(entry.$2)).error, isTrue);
      adapter.newMode = 'normal';
      expect((await source.loadComicInfo!(entry.$2)).success, isTrue);
      adapter.newMode = 'missing';
      expect((await source.loadComicPages!(entry.$2, entry.$3)).error, isTrue);
    });
  }

  test(
      'new APIs distinguish business errors, unavailable works and empty search',
      () async {
    adapter.reset();
    final zai = await loadRule('zaimanhua.js');
    adapter.newMode = 'unavailable';
    expect((await zai.loadComicInfo!('fixture-comic')).error, isTrue);
    adapter.newMode = 'business';
    expect((await zai.loadComicInfo!('fixture-comic')).error, isTrue);
    adapter.newMode = 'normal';
    await zai.loadComicInfo!('fixture-comic');
    adapter.newMode = 'mismatch';
    expect((await zai.loadComicPages!('fixture-comic', '11')).error, isTrue);
    final mkz = await loadRule('mkzhan.js');
    expect((await mkz.loadComicInfo!('101')).error, isTrue);
    adapter.newMode = 'empty';
    final search = await JsEngine()
        .runCode('ComicSource.sources.mkzhan.search.load("none", [], 1)');
    expect((search as Map)['comics'], isEmpty);
    adapter.newMode = 'business';
    expect((await mkz.loadComicInfo!('101')).error, isTrue);
  });

  test('third-batch sources reject mismatched directory and image identities',
      () async {
    for (final file in ['dongman.js', 'xinmanhua.js']) {
      adapter.reset();
      final source = await loadRule(file);
      adapter.newMode = 'mismatch';
      expect((await source.loadComicInfo!('101')).error, isTrue);
      adapter.newMode = 'normal';
      expect((await source.loadComicInfo!('101')).success, isTrue);
      if (file == 'xinmanhua.js') {
        adapter.newMode = 'image-mismatch';
        expect((await source.loadComicPages!('101', '11')).error, isTrue);
      }
      expect(adapter.unmatched, isEmpty);
    }
  });

  test('Xinmanhua removes only its verified 80-byte JPEG wrapper', () async {
    final source = await loadRule('xinmanhua.js');
    final header = ascii.encode('http://www.xinmanhua.net');
    final jpeg = img.encodeJpg(img.Image(width: 8, height: 6));
    final wrapped = [...header, ...List.filled(80 - header.length, 0), ...jpeg];
    final config = await source.getImageLoadingConfig!(
        'http://works.xinmanhua.net/1.jpg', '101', '11');
    final callback = config['onResponse'] as JSInvokable;
    addTearDown(callback.free);
    Future<Object?> transform(List<int> bytes) async =>
        callback([Uint8List.fromList(bytes)]);
    final decoded = await transform(wrapped);
    expect(decoded, isA<Uint8List>());
    expect(decoded, jpeg);
    expect(await transform(jpeg), jpeg);
    final codec = await ui.instantiateImageCodec(decoded as Uint8List);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 8);
    expect(frame.image.height, 6);
    frame.image.dispose();
    codec.dispose();
    await expectLater(transform([1, 2, 3]), throwsA(anything));
    await expectLater(
        transform([...header, ...List.filled(80, 0)]), throwsA(anything));
  });

  test('Dongman search uses raw pagination data, not JS-rendered anchors',
      () async {
    adapter.reset();
    final source = await loadRule('dongman.js');
    final page = await source.searchPageData!.loadPage!('fixture', 1, []);
    expect(page.success, isTrue, reason: page.errorMessage);
    expect(page.subData, 1);
  });

  for (final mode in ['repeat-directory', 'directory-failure']) {
    test('Dongman rejects $mode without a partial directory', () async {
      adapter.reset();
      adapter.newMode = mode;
      final source = await loadRule('dongman.js');
      expect((await source.loadComicInfo!('101')).error, isTrue);
    });
  }

  for (final mode in ['image-pages', 'image-pages-failure']) {
    test('Xinmanhua handles $mode without partial chapter images', () async {
      adapter.reset();
      adapter.newMode = mode;
      final source = await loadRule('xinmanhua.js');
      final pages = await source.loadComicPages!('101', '11');
      if (mode == 'image-pages') {
        expect(pages.success, isTrue, reason: pages.errorMessage);
        expect(pages.dataOrNull, [
          'http://works.xinmanhua.net/101/1/w/1.jpg',
          'http://works.xinmanhua.net/101/1/w/2.jpg'
        ]);
      } else {
        expect(pages.error, isTrue);
        expect(pages.dataOrNull, isNull);
      }
    });
  }

  test('custom source search flags are parsed and default to disabled',
      () async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    const configuredScript = '''
class SearchFlagsFixture extends ComicSource {
  name = "Search Flags Fixture"
  key = "search_flags_fixture"
  version = "1.0.0"
  comic = {}
  search = {
    enableLanguageFilter: true,
    enableTagsSuggestions: true,
    optionList: [],
    load: async () => ({ comics: [], maxPage: 1 })
  }
}
''';
    final configured = await ComicSourceParser()
        .parse(configuredScript, 'fixture/search-flags.js');
    expect(configured.searchPageData?.enableLanguageFilter, isTrue);
    expect(configured.searchPageData?.enableTagsSuggestions, isTrue);

    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    const defaultScript = '''
class SearchDefaultsFixture extends ComicSource {
  name = "Search Defaults Fixture"
  key = "search_defaults_fixture"
  version = "1.0.0"
  comic = {}
  search = {
    optionList: [],
    load: async () => ({ comics: [], maxPage: 1 })
  }
}
''';
    final defaults = await ComicSourceParser()
        .parse(defaultScript, 'fixture/search-defaults.js');
    expect(defaults.searchPageData?.enableLanguageFilter, isFalse);
    expect(defaults.searchPageData?.enableTagsSuggestions, isFalse);
  });

  test('custom source detail parses and persists page counts', () async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    const script = '''
class ComicPageCountFixture extends ComicSource {
  name = "Comic Page Count Fixture"
  key = "comic_page_count_fixture"
  version = "1.0.0"
  comic = {
    loadInfo: async (id) => ({
      title: "Fixture",
      cover: "https://fixture.test/cover.jpg",
      tags: {},
      pages: id === "string" ? "15" : id === "fallback" ? 0 : id === "invalid" ? "bad" : 14,
      maxPage: id === "fallback" ? "16" : id === "invalid" ? 0 : 20
    })
  }
}
''';
    final source =
        await ComicSourceParser().parse(script, 'fixture/comic-page-count.js');
    ComicSource.sources.add(source);

    for (final fixture in {
      'number': 14,
      'string': 15,
      'fallback': 16,
    }.entries) {
      final result = await source.loadComicInfo!(fixture.key);
      expect(result.error, isFalse, reason: result.errorMessage);
      expect(result.data.pages, fixture.value);
      expect(ComicInfoData.fromJson(result.data.toJson()).pages, fixture.value);
    }
    final invalid = await source.loadComicInfo!('invalid');
    expect(invalid.error, isFalse, reason: invalid.errorMessage);
    expect(invalid.data.pages, isNull);
  });

  test('custom detail preserves explicit update metadata and checks identity',
      () async {
    ComicSource.sources.clear();
    JsEngine().runCode('ComicSource.sources = {};');
    const script = '''
class ComicUpdateFixture extends ComicSource {
  name = "Comic Update Fixture"
  key = "comic_update_fixture"
  version = "1.0.0"
  comic = {
    loadInfo: async (id) => ({
      id: id === "wrong-id" ? "another-book" : id,
      comicId: id === "conflicting-id" ? "another-book" : id,
      sourceKey: id === "wrong-source" ? "another-source" : "comic_update_fixture",
      title: "Fixture",
      cover: "https://fixture.test/cover.jpg",
      chapters: {"real-chapter-id": "Chapter"},
      chaptersComplete: id !== "incomplete",
      updatedAt: "2026-12-03T00:00:00Z"
    })
  }
}
''';
    final source = await ComicSourceParser()
        .parse(script, 'fixture/comic-update-metadata.js');
    ComicSource.sources.add(source);
    final valid = await source.loadComicInfo!('book');
    expect(valid.error, isFalse, reason: valid.errorMessage);
    expect(valid.data.updatedAt, '2026-12-03T00:00:00Z');
    expect(valid.data.chapters, {'real-chapter-id': 'Chapter'});
    expect(valid.data.chaptersComplete, isTrue);
    final restored = ComicInfoData.fromJson(valid.data.toJson());
    expect(restored.updatedAt, valid.data.updatedAt);
    expect(restored.chaptersComplete, isTrue);
    final legacy = valid.data.toJson()
      ..remove('updatedAt')
      ..remove('chaptersComplete');
    expect(ComicInfoData.fromJson(legacy).updatedAt, isNull);
    expect(ComicInfoData.fromJson(legacy).chaptersComplete, isTrue);
    final incomplete = await source.loadComicInfo!('incomplete');
    expect(incomplete.error, isFalse);
    expect(incomplete.data.chaptersComplete, isFalse);
    expect(ComicInfoData.fromJson(incomplete.data.toJson()).chaptersComplete,
        isFalse);
    for (final id in ['wrong-id', 'wrong-source', 'conflicting-id']) {
      final invalid = await source.loadComicInfo!(id);
      expect(invalid.error, isTrue);
      expect(invalid.errorMessage, contains('identity mismatch'));
    }
  });

  test('pinned remote rules satisfy the offline source contract', () async {
    for (final fixture in _rules) {
      ComicSource.sources.clear();
      JsEngine().runCode('ComicSource.sources = {};');
      adapter.reset();

      final script = await File(
        'test/fixtures/remote_sources/${fixture.file}',
      ).readAsString();
      final source = await ComicSourceParser().parse(
        script,
        'fixture/${fixture.file}',
      );
      expect(source.key, fixture.key, reason: fixture.file);
      expect(source.version, fixture.version, reason: fixture.file);
      expect(
        source.url,
        'https://raw.githubusercontent.com/liyw0205/pica_configs/master/${fixture.file}',
        reason: fixture.file,
      );
      ComicSource.sources.add(source);
      SourceNetworkPolicy.instance.configure(
        source.key,
        const SourceNetworkConfig(
          minInterval: Duration.zero,
          maxRetries: 0,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final report = await ComicSourceContract.verify(
        source: source,
        comicId: fixture.comicId,
        episode: fixture.episode,
        searchKeyword: 'fixture',
        maxPages: 1,
      );
      expect(report.isValid, isTrue,
          reason: '${fixture.key}: ${report.violations.join('\n')}');
      expect(report.pagesChecked, <int>[1], reason: fixture.key);

      final explore = source.explorePages.single;
      if (explore.loadMultiPart != null) {
        final home = await explore.loadMultiPart!();
        expect(
          home.success,
          isTrue,
          reason: '${fixture.key} home: ${home.errorMessage}',
        );
        expect(
          home.dataOrNull!.expand((part) => part.comics),
          isNotEmpty,
          reason: '${fixture.key} home cards',
        );
      } else {
        final home = await explore.loadPage!(1);
        expect(
          home.success,
          isTrue,
          reason: '${fixture.key} home: ${home.errorMessage}',
        );
        expect(home.dataOrNull, isNotEmpty,
            reason: '${fixture.key} home cards');
      }

      source.data['account'] = <String>['fixture-user', 'fixture-password'];
      source.data['token'] = 'fixture-token';
      final favorites = source.favoriteData!;
      String? folder;
      if (favorites.loadFolders != null) {
        final folders = await favorites.loadFolders!();
        expect(folders.success, isTrue, reason: '${fixture.key} folders');
        expect(folders.dataOrNull, isNotEmpty,
            reason: '${fixture.key} folders');
        folder = folders.dataOrNull!.keys.first;
      }
      final saved = await favorites.loadComic(1, folder);
      expect(
        saved.success,
        isTrue,
        reason: '${fixture.key} favorites: ${saved.errorMessage}',
      );
      expect(saved.dataOrNull, isNotEmpty, reason: '${fixture.key} favorites');
      expect(
        (await favorites.addOrDelFavorite!(fixture.comicId, folder ?? '', true))
            .success,
        isTrue,
        reason: '${fixture.key} add favorite',
      );
      expect(
        (await favorites.addOrDelFavorite!(
                fixture.comicId, folder ?? '', false))
            .success,
        isTrue,
        reason: '${fixture.key} remove favorite',
      );

      if (source.key == 'Komiic') {
        final imageConfig = await source.getImageLoadingConfig!(
          'https://komiic.com/api/image/fixture-kid',
          fixture.comicId,
          fixture.episode,
        );
        expect(imageConfig['url'], 'https://fixture.test/komiic-image.jpg');
        expect((imageConfig['headers'] as Map)['X-Image-Ticket'],
            'fixture-ticket');
      }

      expect(adapter.unmatched, isEmpty, reason: fixture.key);
      for (final requiredRequest in fixture.requiredRequests) {
        expect(adapter.requests, contains(requiredRequest),
            reason: fixture.key);
      }
    }
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/parser.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';

const videoFixture = r'''
<h1 class="title_video">Fixture &amp; video</h1>
<div class="item_info"><span>today</span></div>
<div class="item_info"><span>42</span></div>
<div class="item_info"><span>1:23</span></div>
<span data-item-type="model"><a href="/models/artist/">Artist</a></span>
<span data-item-type="category"><a href="/categories/3d/">3D</a></span>
<span data-item-type="tag"><a href="/tags/sample/">Sample</a></span>
<a class="video_meta_pill" href="/members/42/"><img/>User</a>
<script>var flashvars = {
  video_url: 'https://cdn.example.test/video.mp4?token=old',
  video_url_text: '1080p',
  video_alt_url: '//cdn.example.test/low.mp4?token=low',
  video_alt_url_text: '360p',
  video_alt_url2: 'https://cdn.example.test/4k.mp4',
  video_alt_url2_text: '4K',
  preview_url: '/poster.jpg',
  timeline_screens_url: 'https://cdn.example.test/{time}.jpg',
  timeline_screens_interval: '10',
  timeline_screens_count: '3'
};</script>''';

String card(String id, String title) => '''
<div class="item thumb"><a class="th" href="/video/$id/">
<img class="thumb" data-original="/cover.jpg"/>
<span class="thumb_title">$title</span><span class="time">1:23</span>
<div class="quality"></div><span class="rating">95%</span>
</a></div>''';

void main() {
  test('list container excludes sidebar, deduplicates and reads last page', () {
    final (videos, pages) = R34Parser.videoList([
      card('99/sidebar', 'Sidebar'),
      '<div id="list_items">',
      card('42/fixture', 'Fixture &amp; video'),
      card('42/fixture', 'Duplicate'),
      card('43/next', 'Next'),
      '''</div>
      <div class="pagination"><a data-parameters="sort_by:rating;from:03">3</a>
        <a href="/latest-updates/9/">Last</a></div>''',
    ].join());
    expect(videos.map((v) => v.id), ['42/fixture', '43/next']);
    expect(videos.first.title, 'Fixture & video');
    expect(videos.first.cover, 'https://rule34video.com/cover.jpg');
    expect(videos.first.duration, '1:23');
    expect(videos.first.hd, isTrue);
    expect(pages, 9);
    for (final attribute in [
      'data-src',
      'data-rd-src',
      'data-rd-jpg',
      'data-rd-webp',
      'data-webp',
    ]) {
      final lazy = R34Parser.videoList('''
        <div id="list_items">${card('44/lazy', 'Lazy cover').replaceAll('data-original="/cover.jpg"', 'src="data:image/gif;base64,placeholder" $attribute="/cover-lazy.jpg"')}</div>''')
          .$1;
      expect(lazy.single.cover, 'https://rule34video.com/cover-lazy.jpg',
          reason: attribute);
    }
  });

  test('favorite parser accepts the current custom list container', () {
    final (videos, pages) = R34Parser.favoriteList('''
      <div id="custom_list_videos_my_favourite_videos_items">
        ${card('42/fixture', 'Saved video')}
      </div>
      <div id="custom_list_videos_most_recent_videos_items">
        ${card('43/recent', 'Recent video')}
      </div>
      <div class="pagination"><a href="/my/favourites/videos/4/">4</a></div>
    ''');
    expect(videos.map((video) => video.id), ['42/fixture']);
    expect(videos.single.title, 'Saved video');
    expect(pages, 4);
  });

  test('empty terminal list is distinct from an error or challenge page', () {
    expect(R34Parser.videoList('<div id="list_items"></div>').$1, isEmpty);
    expect(() => R34Parser.videoList('<h1>Checking browser</h1>'),
        throwsFormatException);
    expect(() => R34Parser.categoryList('<h1>Not found</h1>'),
        throwsFormatException);
  });

  test('foreign video and category links never become local identities', () {
    for (final address in [
      'https://evilrule34video.com/video/42/fixture/',
      'https://other.test/video/42/fixture/',
      'javascript:/video/42/fixture',
      '/video/42/fixture/extra',
      '/video/42/fixture?other=1',
      '/video/42/%2fetc',
    ]) {
      expect(R34Parser.idOf(address), isNull, reason: address);
    }
    expect(R34Parser.idOf('//rule34video.com/video/42/fixture/'), '42/fixture');
    expect(R34Parser.pathOf('https://rule34video.com.evil.test/categories/x/'),
        isNull);
    expect(
        R34Parser.pathOf('https://u:p@rule34video.com/categories/x/'), isNull);
  });

  test('category parsing keeps main entries, names, image and pagination', () {
    final (categories, pages) = R34Parser.categoryList('''
      <a href="/categories/aside/">Aside</a>
      <div id="list_categories_categories_list_items">
        <a href="/categories/3d/"><img src="/3d.jpg" alt="3D"/>
          <span class="count">100</span></a>
        <a href="/categories/3d/"><span class="thumb_title">Duplicate</span></a>
        <a href="https://evilrule34video.com/categories/x/">Foreign</a>
      </div><div class="pagination"><a href="/categories/4/">4</a></div>''');
    expect(categories.single.name, '3D');
    expect(categories.single.image, 'https://rule34video.com/3d.jpg');
    expect(categories.single.path, '/categories/3d/');
    expect(categories.single.count, '100');
    expect(pages, 4);
  });

  test('video metadata sorts quality and reads tags and timeline', () {
    final video = R34Parser.video(videoFixture, '42/fixture');
    expect(video.sources.map((s) => s.label), ['360p', '1080p', '4K']);
    expect(
        video.sources.first.url, 'https://cdn.example.test/low.mp4?token=low');
    expect(video.title, 'Fixture & video');
    expect(video.poster, 'https://rule34video.com/poster.jpg');
    expect(video.artists.single.name, 'Artist');
    expect(video.categories.single.path, '/categories/3d/');
    expect(video.tags.single.name, 'Sample');
    expect(video.uploader?.name, 'User');
    expect((video.added, video.views, video.duration), ('today', '42', '1:23'));
    expect(video.timeline!.at(const Duration(seconds: 11)),
        'https://cdn.example.test/2.jpg');
    expect(video.timeline!.at(const Duration(hours: 1)),
        'https://cdn.example.test/3.jpg');
    expect(video.timeline!.at(const Duration(seconds: -1)), isNull);
    final fallback = R34Parser.video('''
      <meta property="og:image" content="https://cdn.example.test/fallback.jpg">
      ${videoFixture.replaceAll("preview_url: '/poster.jpg'", "preview_url: ''")}
      ''', '42/fixture');
    expect(fallback.poster, 'https://cdn.example.test/fallback.jpg');
  });

  test('favorite state ignores hidden delete action and reads the visible one',
      () {
    final notSaved = R34Parser.video('''
      $videoFixture
      <div class="btn-favourites vp-fav"><ul>
        <li id="delete_fav_0" class="hidden">
          <a class="button_fav delete" data-action="delete_from_favourites">
            Delete from Favourites
          </a>
        </li>
        <li id="add_fav_0">
          <a class="button_fav" data-action="add_to_favourites">Favourite</a>
        </li>
      </ul></div>
    ''', '42/fixture');
    final saved = R34Parser.video('''
      $videoFixture
      <div class="btn-favourites vp-fav"><ul>
        <li id="delete_fav_0">
          <a class="button_fav delete" data-action="delete_from_favourites">
            Remove from Favourites
          </a>
        </li>
        <li id="add_fav_0" class="hidden">
          <a class="button_fav" data-action="add_to_favourites">Favourite</a>
        </li>
      </ul></div>
    ''', '42/fixture');
    final hiddenActions = R34Parser.video('''
      $videoFixture
      <div class="btn-favourites vp-fav"><ul>
        <li id="delete_fav_0" class="hidden">
          <a class="button_fav delete">Remove from Favourites</a>
        </li>
      </ul></div>
    ''', '42/fixture');

    expect(notSaved.isFavorite, isFalse);
    expect(saved.isFavorite, isTrue);
    expect(hiddenActions.isFavorite, isFalse);
  });

  test('player string literals decode escapes without evaluating code', () {
    final video = R34Parser.video(r'''
      <script>var flashvars = {
        video_url: "https:\/\/cdn.example.test\/file.mp4?token=a\u0026b=1",
        video_url_text: '720p',
        video_title: 'Artist\'s "sample"'
      };</script>''', '42/fixture');
    expect(video.title, 'Artist\'s "sample"');
    expect(video.sources.single.url,
        'https://cdn.example.test/file.mp4?token=a&b=1');
  });

  test('missing player, invalid identity and unusable sources fail', () {
    for (final page in [
      '<h1 class="title_video">Removed</h1>',
      '<script>var flashvars = {video_url: "javascript:bad()", '
          'video_url_text: "720p", video_title: "Bad"};</script>',
      '<script>var flashvars = {video_url: "https://example.test/file", '
          'video_title: "No label"};</script>',
    ]) {
      expect(() => R34Parser.video(page, '42/fixture'), throwsFormatException);
    }
    expect(() => R34Parser.video(videoFixture, '../fixture'),
        throwsFormatException);
  });

  test('durable metadata excludes expiring URLs and survives JSON round trip',
      () {
    final original = R34Parser.video(videoFixture, '42/fixture');
    final encoded = jsonEncode(original.toJson());
    expect(encoded, isNot(contains('token=')));
    expect(encoded, isNot(contains('video.mp4')));
    final restored = R34Video.fromJson(jsonDecode(encoded));
    expect(restored.toJson(), original.toJson());
    expect(restored.sources, isEmpty);
    expect(restored.timeline, isNull);
    expect(restored.toBrief().sourceKey, rule34videoKey);
  });

  test('quality selection works for unordered input and explicit fallback', () {
    final sources = [
      const R34VideoSource('4K', '4'),
      const R34VideoSource('720p', '7'),
      const R34VideoSource('360p', '3'),
    ];
    expect(defaultR34Quality(sources), '720p');
    expect(pickR34Source(sources, '1080p')?.url, '7');
    expect(pickR34Source(sources, '240p')?.url, '3');
    expect(pickR34Source(sources, '4K')?.url, '4');
    expect(pickR34Source([], '720p'), isNull);
    expect(defaultR34Quality([]), '');
    expect(const R34VideoSource('2K', '').height, 1440);
  });

  test('network preserves sort, encoded search and pagination', () async {
    final urls = <String>[];
    final network = Rule34VideoNetwork.withLoader((url, _) async {
      urls.add(url);
      return const Res('<div id="list_items"></div>');
    });
    expect(
        (await network.getList('/categories/3d/', 3, sort: R34Sort.topRated))
            .error,
        isFalse);
    expect(
        urls.last, 'https://rule34video.com/categories/3d/3/?sort_by=rating');
    await network.search('  two  words /? ', 2);
    expect(urls.last,
        'https://rule34video.com/search/two-words-%2F%3F/2/?sort_by=post_date');
    final before = urls.length;
    expect((await network.search('', 1)).error, isTrue);
    expect((await network.getVideo('../wrong')).error, isTrue);
    expect((await network.getCategories(0)).error, isTrue);
    expect(urls.length, before);
  });

  test('video fetch is repeated and uses fresh URL; failure is explicit',
      () async {
    var calls = 0;
    final network = Rule34VideoNetwork.withLoader((url, _) async {
      calls++;
      if (calls == 3) return const Res.error('Not found');
      return Res(videoFixture.replaceAll('token=old', 'token=$calls'));
    });
    final first = await network.getVideo('42/fixture');
    final second = await network.getVideo('42/fixture');
    expect(first.data.sources[1].url, contains('token=1'));
    expect(second.data.sources[1].url, contains('token=2'));
    expect((await network.getVideo('42/fixture')).errorMessage, 'Not found');
    expect(calls, 3);
  });

  test('cancelled response and thrown loaders do not expose stale success',
      () async {
    final gate = Completer<Res<String>>();
    final token = CancelToken();
    final network = Rule34VideoNetwork.withLoader((url, cancellation) {
      expect(cancellation, same(token));
      return gate.future;
    });
    final response = network.getVideo('42/fixture', cancelToken: token);
    token.cancel();
    gate.complete(const Res(videoFixture));
    expect((await response).error, isTrue);
    final throwing =
        Rule34VideoNetwork.withLoader((_, __) => throw StateError('secret'));
    expect((await throwing.getVideo('42/fixture')).errorMessage,
        isNot(contains('secret')));
    expect((await throwing.getList('/latest-updates/', 1)).error, isTrue);
  });

  test('list, search and category requests propagate cancellation', () async {
    for (final kind in ['list', 'search', 'categories']) {
      final gate = Completer<Res<String>>();
      final token = CancelToken();
      var calls = 0;
      final network = Rule34VideoNetwork.withLoader((url, cancellation) {
        calls++;
        expect(cancellation, same(token));
        return gate.future;
      });
      final response = switch (kind) {
        'list' => network.getList('/latest-updates/', 1, cancelToken: token),
        'search' => network.search('sample', 1, cancelToken: token),
        _ => network.getCategories(1, cancelToken: token),
      };
      token.cancel();
      gate.complete(Res(kind == 'categories'
          ? '<div id="list_categories_categories_list_items"></div>'
          : '<div id="list_items"></div>'));
      expect((await response).errorMessage, 'Cancelled', reason: kind);
      expect(calls, 1);
    }
  });

  test('already cancelled requests never reach any video endpoint', () async {
    var calls = 0;
    final token = CancelToken()..cancel();
    final network = Rule34VideoNetwork.withLoader((url, cancellation) async {
      calls++;
      return const Res.error('request must not run');
    });
    expect(
        (await network.getList('/latest-updates/', 1, cancelToken: token))
            .errorMessage,
        'Cancelled');
    expect((await network.search('sample', 1, cancelToken: token)).errorMessage,
        'Cancelled');
    expect((await network.getCategories(1, cancelToken: token)).errorMessage,
        'Cancelled');
    expect(
        (await network.getVideo('42/fixture', cancelToken: token)).errorMessage,
        'Cancelled');
    expect(calls, 0);
  });
}

// Adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'models.dart';

class R34Parser {
  R34Parser._();

  static const baseUrl = 'https://rule34video.com';
  static final _videoPath =
      RegExp(r'^/video/([1-9][0-9]*)/([A-Za-z0-9_-]+)/?$');

  static String? userId(String source) {
    final value = RegExp(
      r'''(?:["']?userId["']?)\s*:\s*["']?(\d+)["']?''',
      caseSensitive: false,
    ).firstMatch(source)?.group(1);
    return (int.tryParse(value ?? '') ?? 0) > 0 ? value : null;
  }

  static String? asyncActionError(String source) {
    final trimmed = source.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map && decoded['status'] == 'failure') {
          final errors = decoded['errors'];
          if (errors is List && errors.isNotEmpty) {
            final first = errors.first;
            if (first is Map && first['message'] != null) {
              return first['message'].toString();
            }
          }
          return '收藏操作失败';
        }
      } on FormatException {
        // A non-JSON response may still carry the site's HTML error node.
      }
    }
    final error = _text(html
        .parse(source)
        .querySelector('error, .generic-error, .field-error'));
    return error.isEmpty ? null : error;
  }

  static bool isLoginPage(String source) {
    if (userId(source) != null) return false;
    final document = html.parse(source);
    return document
            .querySelector('form[action*="login"] input[type="password"], '
                'input[name="pass"][type="password"]') !=
        null;
  }

  static bool isLoggedOut(String source) {
    if (userId(source) != null) return false;
    final document = html.parse(source);
    if (isLoginPage(source)) return true;
    for (final anchor in document.querySelectorAll(
        '#rd-hd-login a#login[href], a.fs-ghost#login[href]')) {
      final uri = Uri.tryParse(anchor.attributes['href'] ?? '');
      if (uri != null &&
          const {'', 'rule34video.com', 'www.rule34video.com'}
              .contains(uri.host) &&
          uri.path == '/login/') {
        return true;
      }
    }
    return false;
  }

  static String? idOf(String url) {
    final path = pathOf(url);
    if (path == null) return null;
    final match = _videoPath.firstMatch(path);
    return match == null ? null : '${match[1]}/${match[2]}';
  }

  static String? pathOf(String? url) {
    if (url == null || url.trim().isEmpty) return null;
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return null;
    if (uri.hasAuthority &&
        uri.host != 'rule34video.com' &&
        !uri.host.endsWith('.rule34video.com')) {
      return null;
    }
    if (uri.scheme.isNotEmpty && uri.scheme != 'https') {
      return null;
    }
    final path = uri.path;
    if (!path.startsWith('/') ||
        path.startsWith('//') ||
        uri.pathSegments.any((part) =>
            part.contains(RegExp(r'[/\\?#]')) || part == '.' || part == '..')) {
      return null;
    }
    return path.endsWith('/') ? path : '$path/';
  }

  static String _text(Element? element) =>
      element?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

  static String _imageUrl(String? raw) {
    if (raw == null || raw.trim().isEmpty || raw.startsWith('data:')) return '';
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) return '';
    final resolved = Uri.parse(baseUrl).resolveUri(uri);
    return {'https', 'http'}.contains(resolved.scheme) &&
            resolved.host.isNotEmpty &&
            resolved.userInfo.isEmpty &&
            !resolved.hasFragment
        ? resolved.toString()
        : '';
  }

  static String _image(Element? image) {
    if (image == null) return '';
    for (final key in const [
      'data-rd-src',
      'data-rd-jpg',
      'data-rd-webp',
      'data-webp',
      'data-original',
      'data-src',
      'data-lazy-src',
      'data-poster',
      'poster',
      'src',
    ]) {
      final url = _imageUrl(image.attributes[key]);
      if (url.isNotEmpty) return url;
    }
    for (final key in const ['data-srcset', 'srcset']) {
      final candidates = image.attributes[key]?.split(',') ?? const [];
      for (final candidate in candidates.reversed) {
        final url = _imageUrl(candidate.trim().split(RegExp(r'\s+')).first);
        if (url.isNotEmpty) return url;
      }
    }
    return '';
  }

  static String _imageFromStyle(String? style) {
    final raw = RegExp(r'''url\(["']?([^"')]+)''').firstMatch(style ?? '')?[1];
    return _imageUrl(raw);
  }

  static (List<R34VideoBrief>, int) videoList(String page) {
    return _videoList(html.parse(page));
  }

  static (List<R34VideoBrief>, int) favoriteList(String page,
      {String? expectedUserId}) {
    final document = html.parse(page);
    final actualUserId = userId(page);
    if (expectedUserId != null &&
        actualUserId != null &&
        actualUserId != expectedUserId) {
      throw const FormatException('Unexpected favorites account');
    }
    final container =
        document.querySelector('#list_videos_my_favourite_videos_items, '
                '#list_videos_favourite_videos_items, '
                '#custom_list_videos_my_favourite_videos_items, '
                '#custom_list_videos_favourite_videos_items, '
                '#custom_list_videos_my_favorites_videos_items, '
                '#custom_list_videos_favorites_videos_items') ??
            document.querySelectorAll(r'[id$="_items"]').where((element) {
              final id = element.id.toLowerCase();
              return id.contains('favourite') || id.contains('favorite');
            }).firstOrNull ??
            document.querySelectorAll('[id]').where((element) {
              return RegExp(
                      r'^(?:custom_)?list_videos_(?:my_)?favo[u]?rites?_videos$')
                  .hasMatch(element.id.toLowerCase());
            }).firstOrNull;
    if (container == null) {
      final root = document.querySelector('main, #main, #content, .content');
      final authenticatedAccountMatches = expectedUserId != null &&
          actualUserId == expectedUserId &&
          root != null;
      final declared =
          document.querySelector('link[rel="canonical"]')?.attributes['href'] ??
              document
                  .querySelector('meta[property="og:url"]')
                  ?.attributes['content'];
      final declaredUri = declared == null
          ? null
          : Uri.tryParse(baseUrl)?.resolve(declared.trim());
      final favoritesDocument =
          declaredUri?.origin == Uri.parse(baseUrl).origin &&
              RegExp(r'^/my/favo[u]?rites/videos(?:/[1-9][0-9]*)?/?$')
                  .hasMatch(declaredUri?.path ?? '');
      final containsVideoLinks = root
              ?.querySelectorAll('a[href]')
              .any((anchor) => idOf(anchor.attributes['href'] ?? '') != null) ??
          false;
      if (!authenticatedAccountMatches ||
          !(_hasEmptyFavoritesMarker(document) ||
              favoritesDocument && !containsVideoLinks)) {
        throw const FormatException('Missing favorites list');
      }
      return (<R34VideoBrief>[], 1);
    }
    final result = _videoList(document, container: container);
    if (result.$1.isEmpty &&
        container.querySelector('a[href*="/video/"]') != null) {
      throw const FormatException('Malformed favorites list');
    }
    return result;
  }

  static bool _hasEmptyFavoritesMarker(Document document) {
    final root = document.querySelector('main, #main, #content, .content') ??
        document.body!;
    final markers = root.querySelectorAll('.no-hits, .no-results, .no-result, '
        '.empty-state, .empty-list, .list-empty, .no-videos, .ma-empty, '
        '[data-empty-state]');
    for (final element in markers) {
      var hidden = false;
      for (Element? node = element; node != null; node = node.parent) {
        if (node.attributes.containsKey('hidden') ||
            node.classes.contains('hidden') ||
            RegExp(r'(?:display\s*:\s*none|visibility\s*:\s*hidden)',
                    caseSensitive: false)
                .hasMatch(node.attributes['style'] ?? '')) {
          hidden = true;
          break;
        }
      }
      if (!hidden) return true;
    }
    if (markers.isNotEmpty) return false;
    final text = _text(root).toLowerCase();
    return RegExp(
            r"\b(no videos (?:found|in (?:your )?favo[u]?rites)|no favo[u]?rite videos|your favo[u]?rites(?: list)? (?:is|are) empty|you have no favo[u]?rites)\b")
        .hasMatch(text);
  }

  static (List<R34VideoBrief>, int) _videoList(Document document,
      {Element? container}) {
    final root = container ?? document.querySelector(r'[id$="_items"]');
    if (root == null) throw const FormatException('Missing video list');
    final videos = <R34VideoBrief>[];
    final seen = <String>{};
    for (final card in root.querySelectorAll(
        'div.item.thumb, div.item.ma-v, div.item.ma-prow, div.item.ma-row')) {
      final link = card.querySelector('a.th.js-open-popup') ??
          card.querySelector('a.th[href*="/video/"]') ??
          card.querySelector('a.ma-thumb') ??
          card.querySelector('a.ma-row__t') ??
          card.querySelector('a[href*="/video/"]');
      final href =
          link?.attributes['href'] ?? card.attributes['data-url'] ?? '';
      final id = idOf(href);
      if (id == null || seen.contains(id)) continue;
      final uri = Uri.tryParse(href);
      if (uri?.hasAuthority == true && pathOf(href) == null) continue;
      final image =
          card.querySelector('img.thumb') ?? card.querySelector('img');
      var cover = _image(image);
      if (cover.isEmpty) cover = _imageFromStyle(card.attributes['style']);
      final title = [
        card.attributes['data-title'],
        _text(card.querySelector('.thumb_title')),
        _text(card.querySelector('.ma-v__t, .ma-row__t')),
        link?.attributes['title'],
        image?.attributes['alt'],
      ].map((value) => value?.trim() ?? '').firstWhere(
            (value) => value.isNotEmpty,
            orElse: () => '',
          );
      if (title.isEmpty) continue;
      seen.add(id);
      final info = [
        _text(card.querySelector('.added')),
        _text(card.querySelector('.rating')),
        ...card.querySelectorAll('.ma-v__m span, .ma-row__m span').map(_text),
      ].where((value) => value.isNotEmpty).join(' · ');
      videos.add(R34VideoBrief(
        title: title,
        cover: cover,
        id: id,
        duration: _text(card.querySelector('.ma-dur, .time')),
        info: info,
        hd: card.querySelector('.quality') != null,
      ));
    }
    return (videos, lastPage(document));
  }

  static int lastPage(Document document) {
    var last = 1;
    for (final pagination in document.querySelectorAll('.pagination')) {
      for (final link in pagination.querySelectorAll('a')) {
        final values = [
          RegExp(r'from[^:;]*:(\d+)')
              .firstMatch(link.attributes['data-parameters'] ?? '')?[1],
          RegExp(r'/(\d+)/?$').firstMatch(link.attributes['href'] ?? '')?[1],
        ];
        for (final value in values) {
          final page = int.tryParse(value ?? '');
          if (page != null && page > last) last = page;
        }
      }
    }
    return last;
  }

  static (List<R34Category>, int) categoryList(String page) {
    final document = html.parse(page);
    final container =
        document.querySelector('#list_categories_categories_list_items');
    if (container == null) throw const FormatException('Missing category list');
    final categories = <R34Category>[];
    final seen = <String>{};
    for (final item in container.querySelectorAll('a[href*="/categories/"]')) {
      final path = pathOf(item.attributes['href']);
      if (path == null || !seen.add(path)) continue;
      var name = _text(item.querySelector('.thumb_title'));
      if (name.isEmpty) {
        name = item.querySelector('img')?.attributes['alt']?.trim() ?? '';
      }
      if (name.isEmpty) continue;
      var image = item.querySelector('img')?.attributes['src'] ?? '';
      if (image.startsWith('//')) image = 'https:$image';
      if (image.startsWith('/')) image = '$baseUrl$image';
      categories.add(R34Category(
        name,
        path,
        image,
        _text(item.querySelector('.count')),
      ));
    }
    return (categories, lastPage(document));
  }

  static String? _flashvar(String page, String name) {
    final literal = RegExp(
      r'''(?:^|[\s,{])''' +
          RegExp.escape(name) +
          r'''\s*:\s*("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')''',
    ).firstMatch(page)?[1];
    if (literal == null) return null;
    if (literal.startsWith('"')) return jsonDecode(literal) as String;
    final inner = literal.substring(1, literal.length - 1);
    final escaped = inner.replaceAllMapped(RegExp(r'''\\.|"'''), (match) {
      final value = match[0]!;
      if (value == r"\'") return "'";
      if (value == '"') return r'\"';
      return value;
    });
    return jsonDecode('"$escaped"') as String;
  }

  static R34Video video(String page, String id) {
    if (!isR34VideoId(id)) {
      throw const FormatException('Invalid video identity');
    }
    final document = html.parse(page);
    final player = document
        .querySelectorAll('script')
        .map((s) => s.text)
        .where((text) =>
            RegExp(r'\b(?:var|let|const)\s+flashvars\s*=').hasMatch(text))
        .firstOrNull;
    if (player == null) throw const FormatException('Missing video player');
    final sources = <R34VideoSource>[];
    for (final key in [
      'video_url',
      'video_alt_url',
      for (var i = 2; i <= 5; i++) 'video_alt_url$i',
    ]) {
      final raw = _flashvar(player, key);
      if (raw == null || raw.isEmpty) continue;
      final uri = Uri.tryParse(raw.startsWith('//') ? 'https:$raw' : raw);
      if (uri == null ||
          !uri.hasAuthority ||
          !{'http', 'https'}.contains(uri.scheme)) {
        continue;
      }
      final label = _flashvar(player, '${key}_text')?.trim() ?? '';
      if (label.isEmpty) continue;
      sources.add(R34VideoSource(label, uri.toString()));
    }
    if (sources.isEmpty) throw const FormatException('No video on this page');
    sources.sort((a, b) => a.height.compareTo(b.height));

    final info = [
      for (final span in document.querySelectorAll('.item_info span'))
        _text(span),
    ];
    List<R34Link> links(String type) => [
          for (final chip
              in document.querySelectorAll('[data-item-type="$type"]'))
            if (chip.querySelector('a[href]') case final anchor?)
              if (pathOf(anchor.attributes['href']) case final path?)
                R34Link(_text(anchor), path),
        ];

    R34Link? uploader;
    for (final anchor
        in document.querySelectorAll('a.video_meta_pill[href*="/members/"]')) {
      final path = pathOf(anchor.attributes['href']);
      if (path == null) continue;
      uploader = R34Link(
        anchor.nodes.whereType<Text>().map((node) => node.text).join().trim(),
        path,
      );
      break;
    }

    R34Timeline? timeline;
    final template = _flashvar(player, 'timeline_screens_url');
    final templateUri = template == null ? null : Uri.tryParse(template);
    if (template != null &&
        template.contains('{time}') &&
        templateUri?.hasAuthority == true &&
        {'http', 'https'}.contains(templateUri!.scheme)) {
      final interval =
          int.tryParse(_flashvar(player, 'timeline_screens_interval') ?? '') ??
              0;
      final count =
          int.tryParse(_flashvar(player, 'timeline_screens_count') ?? '') ?? 0;
      if (interval > 0 && count > 0) {
        timeline = R34Timeline(template, interval, count);
      }
    }

    final poster = [
      _imageUrl(_flashvar(player, 'preview_url')),
      _imageUrl(document
          .querySelector('meta[property="og:image"]')
          ?.attributes['content']),
      _imageUrl(document
          .querySelector('meta[name="twitter:image"]')
          ?.attributes['content']),
      _image(document.querySelector('video')),
      _image(document.querySelector('#player img, .video_preview img')),
      _imageFromStyle(document
          .querySelector('#player, .video_preview')
          ?.attributes['style']),
    ].firstWhere((url) => url.isNotEmpty, orElse: () => '');
    final title = _text(document.querySelector('h1.title_video')).isNotEmpty
        ? _text(document.querySelector('h1.title_video'))
        : _flashvar(player, 'video_title') ?? '';
    if (title.trim().isEmpty) {
      throw const FormatException('Missing video title');
    }
    final visibleFavoriteButtons = document.querySelectorAll(
      '.vp-fav li:not(.hidden) a.button_fav, '
      '.btn-favourites li:not(.hidden) a.button_fav, '
      '#tab_video_info li:not(.hidden) a.button_fav, '
      '.video-info li:not(.hidden) a.button_fav, '
      '.video-holder li:not(.hidden) a.button_fav',
    );
    final hasFavoriteListActions =
        document.querySelector('.vp-fav li a.button_fav, '
                '.btn-favourites li a.button_fav, '
                '#tab_video_info li a.button_fav, '
                '.video-info li a.button_fav, '
                '.video-holder li a.button_fav') !=
            null;
    final favoriteButtons = visibleFavoriteButtons.isNotEmpty
        ? visibleFavoriteButtons
        : hasFavoriteListActions
            ? <Element>[]
            : document.querySelectorAll('.vp-fav a.button_fav, '
                '.btn-favourites a.button_fav, '
                '#tab_video_info a.button_fav, '
                '.video-info a.button_fav, '
                '.video-holder a.button_fav');
    final isFavorite = favoriteButtons.any((button) {
      final action = [
        button.attributes['data-action'],
        button.attributes['data-fav-action'],
        button.attributes['title'],
        button.attributes['aria-label'],
        _text(button),
      ].whereType<String>().join(' ').toLowerCase();
      return (visibleFavoriteButtons.contains(button) &&
              button.classes.contains('delete')) ||
          action.contains('delete_from_favourites') ||
          action.contains('delete_from_favorites') ||
          action.contains('remove from favourites') ||
          action.contains('remove from favorites') ||
          action.contains('delete from favourites') ||
          action.contains('delete from favorites');
    });
    return R34Video(
      id: id,
      title: title,
      poster: poster,
      sources: sources,
      added: info.elementAtOrNull(0) ?? '',
      views: info.elementAtOrNull(1) ?? '',
      duration: info.elementAtOrNull(2) ?? '',
      uploader: uploader,
      artists: links('model'),
      categories: links('category'),
      tags: links('tag'),
      timeline: timeline,
      isFavorite: isFavorite,
    );
  }
}

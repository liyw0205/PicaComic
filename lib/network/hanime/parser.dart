import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';

class HanimeParser {
  HanimeParser._();

  static String text(Element? element) =>
      element?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

  static String? accountId(String source) {
    final href = html
        .parse(source)
        .querySelector('#user-modal-trigger')
        ?.attributes['href'];
    return RegExp(r'/user/([1-9][0-9]*)').firstMatch(href ?? '')?.group(1);
  }

  static bool isLoggedOut(String source) {
    final href = html
        .parse(source)
        .querySelector('#user-modal-trigger')
        ?.attributes['href'];
    return href != null && Uri.tryParse(href)?.path == '/login';
  }

  static String? csrfToken(String source) {
    final document = html.parse(source);
    final meta = document
        .querySelector('meta[name="csrf-token"]')
        ?.attributes['content']
        ?.trim();
    if (meta?.isNotEmpty == true) return meta;
    final input = document
        .querySelector('input[name="_token"]')
        ?.attributes['value']
        ?.trim();
    return input?.isNotEmpty == true ? input : null;
  }

  /// Reads `#video-subscribe-form` on a watch page. The site toggles follow
  /// state when POSTing the form's current `subscribe-status` value.
  static ({
    String? token,
    String userId,
    String artistId,
    String currentStatus
  })? subscribeForm(String source) {
    final document = html.parse(source);
    final form = document.querySelector('#video-subscribe-form');
    if (form == null) return null;
    String field(String name) =>
        form
            .querySelector('input[name="$name"]')
            ?.attributes['value']
            ?.trim() ??
        '';
    final artistId = field('subscribe-artist-id');
    final userId = field('subscribe-user-id');
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(artistId) ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(userId)) {
      return null;
    }
    final status = field('subscribe-status');
    final token = field('_token');
    return (
      token: token.isEmpty ? csrfToken(source) : token,
      userId: userId,
      artistId: artistId,
      currentStatus: status == '1' ? '1' : '',
    );
  }

  static bool? subscribeStatusFromButtonHtml(String buttonHtml) {
    final fragment = html.parseFragment(buttonHtml);
    final status = fragment
        .querySelector('input[name="subscribe-status"]')
        ?.attributes['value']
        ?.trim();
    if (status == '1') return true;
    if (status != null) return false;
    final label = text(fragment.querySelector('#video-subscribe-btn'));
    if (label.contains('已订阅') || label.contains('已訂閱')) return true;
    if (label == '订阅' || label == '訂閱') return false;
    return null;
  }

  static String mediaUrl(String? value) {
    if (value == null || value.trim().isEmpty || value.startsWith('data:')) {
      return '';
    }
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return '';
    final resolved = Uri.parse(hanimeBaseUrl).resolveUri(uri);
    return {'https', 'http'}.contains(resolved.scheme) &&
            resolved.host.isNotEmpty &&
            resolved.userInfo.isEmpty &&
            !resolved.hasFragment
        ? resolved.toString()
        : '';
  }

  static String _imageUrl(Element? image, {String? value}) {
    if (value != null) return mediaUrl(value);
    if (image == null) return '';
    if (image.localName == 'video') {
      return [image.attributes['poster'], image.attributes['data-poster']]
          .map(mediaUrl)
          .firstWhere((url) => url.isNotEmpty, orElse: () => '');
    }
    for (final key in const [
      'data-original',
      'data-src',
      'data-lazy-src',
      'data-poster',
      'data-rd-jpg',
      'poster',
      'src',
    ]) {
      final url = mediaUrl(image.attributes[key]);
      if (url.isNotEmpty) return url;
    }
    for (final key in const ['data-srcset', 'srcset']) {
      final candidates = image.attributes[key]?.split(',') ?? const [];
      for (final candidate in candidates.reversed) {
        final url = mediaUrl(candidate.trim().split(RegExp(r'\s+')).first);
        if (url.isNotEmpty) return url;
      }
    }
    final style = image.attributes['style'] ?? '';
    final background = RegExp(r'''url\(["']?([^"')]+)''').firstMatch(style)?[1];
    return mediaUrl(background);
  }

  static const _cardClasses = {
    'video-item-container',
    'video-item',
    'video-card',
    'thumb',
    'item',
    'horizontal-card',
    'playlist-video-card',
    'search-doujin-videos',
    'related-watch-wrap',
  };

  static bool _isCardElement(Element element) =>
      element.localName == 'article' ||
      element.classes.any(_cardClasses.contains);

  static int _watchIdsIn(Element element) => element
      .querySelectorAll('a[href]')
      .map((a) => hanimeIdOf(a.attributes['href'] ?? ''))
      .whereType<String>()
      .toSet()
      .length;

  static Element _card(Element anchor) {
    // Prefer the closest single-video container that actually holds a title.
    // Playlist cards wrap the thumbnail in .horizontal-card and put
    // .video-title in a sibling .video-info-container, so stopping at
    // .horizontal-card only sees duration and view/like stats.
    var parent = anchor.parent;
    Element? best;
    while (parent != null) {
      if (_isCardElement(parent)) {
        if (_watchIdsIn(parent) == 1) {
          best ??= parent;
          if (parent.querySelector(
                    '.home-rows-videos-title, .card-mobile-title, '
                    '.video-title, .playlist-video-title, .title',
                  ) !=
                  null ||
              parent.attributes['title']?.trim().isNotEmpty == true) {
            return parent;
          }
        } else if (best == null) {
          return anchor;
        }
      }
      if (parent.localName == 'body' ||
          parent.localName == 'main' ||
          parent.classes.contains('home-rows-videos-wrapper')) {
        break;
      }
      parent = parent.parent;
    }
    return best ?? anchor;
  }

  static List<HanimeVideoBrief> _videos(
    Element root, {
    String? currentId,
    String? currentTitle,
  }) {
    final result = <String, HanimeVideoBrief>{};
    for (final anchor in root.querySelectorAll('a[href]')) {
      final id = hanimeIdOf(anchor.attributes['href'] ?? '');
      if (id == null) continue;
      final isMetaLink = anchor.parent?.classes.any((c) => const {
                    'meta-author',
                    'meta-stats',
                    'video-meta-data',
                  }.contains(c)) ==
              true ||
          anchor.classes.contains('card-mobile-user');
      if (isMetaLink) continue;
      final card = _card(anchor);
      const titles = '.home-rows-videos-title, .card-mobile-title, '
          '.video-title, .playlist-video-title, .title';
      final cardImages = card
          .querySelectorAll('img')
          .where(
              (image) => !_imageUrl(image).contains('card_doujin_background'))
          .toList();
      final images =
          cardImages.isNotEmpty ? cardImages : anchor.querySelectorAll('img');
      final image = cardImages.lastOrNull;
      final cover =
          images.map(_imageUrl).where((url) => url.isNotEmpty).lastOrNull ?? '';
      // Never use a thumbnail anchor's innerText (duration + like/view stats)
      // as a title. Anchor text is only trusted when the anchor is or wraps
      // the actual title element.
      final titleAnchorText = anchor.querySelector(titles) != null ||
              anchor.parent?.classes.contains('video-title') == true
          ? text(anchor)
          : '';
      final titleCandidates = [
        if (id == currentId && currentTitle != null) currentTitle,
        text(anchor.querySelector(titles)),
        text(card.querySelector(titles)),
        anchor.attributes['title'] ?? '',
        anchor.attributes['aria-label'] ?? '',
        card.attributes['title'] ?? '',
        image?.attributes['alt'] ?? '',
        titleAnchorText,
      ];
      final title = titleCandidates
              .map((v) => v.trim())
              .where((v) =>
                  v.isNotEmpty &&
                  v != id &&
                  !RegExp(r'^\d{1,3}:\d{2}(?::\d{2})?$').hasMatch(v))
              .firstOrNull ??
          '';
      final existing = result[id];
      if (title.isEmpty && existing == null) continue;
      final video = HanimeVideoBrief(
          id: id,
          title: title.isEmpty ? existing!.title : title,
          cover: cover.isNotEmpty ? cover : (existing?.cover ?? ''),
          duration: [
                ...card.querySelectorAll('.duration, .card-mobile-duration'),
              ]
                  .map(text)
                  .where(
                      (s) => RegExp(r'^\d{1,3}:\d{2}(?::\d{2})?$').hasMatch(s))
                  .firstOrNull ??
              '',
          info: text(card.querySelector(
              '.subtitle, .video-meta-data, .meta-stats, .card-mobile-user')));
      if (existing == null) {
        result[id] = video;
      } else {
        result[id] = HanimeVideoBrief(
            id: id,
            title: video.title.isNotEmpty && video.title != id
                ? video.title
                : existing.title,
            cover: existing.cover.isNotEmpty ? existing.cover : video.cover,
            duration: existing.duration.isNotEmpty
                ? existing.duration
                : video.duration,
            info: existing.info.isNotEmpty ? existing.info : video.info);
      }
    }
    return result.values.toList();
  }

  static void _checkIdentity(Document document, Uri target) {
    final declared =
        document.querySelector('link[rel="canonical"]')?.attributes['href'] ??
            document
                .querySelector('meta[property="og:url"]')
                ?.attributes['content'];
    if (declared == null) return;
    final actual = Uri.parse(hanimeBaseUrl).resolve(declared.trim());
    String path(Uri uri) {
      final value = uri.path.isEmpty ? '/' : uri.path;
      return value.length > 1 ? value.replaceFirst(RegExp(r'/+$'), '') : value;
    }

    final savedPath =
        RegExp(r'^/user/([1-9][0-9]*)/saves/?$').firstMatch(target.path);
    final canonicalPath = path(actual);
    final matchesTarget = canonicalPath == path(target) ||
        savedPath != null && canonicalPath == '/user/${savedPath.group(1)}';
    if (actual.origin != Uri.parse(hanimeBaseUrl).origin ||
        !matchesTarget ||
        target.path == '/watch' &&
            actual.queryParameters['v'] != target.queryParameters['v'] ||
        target.path == '/search' &&
            const ['query', 'genre', 'sort', 'page'].any((key) =>
                actual.queryParameters.containsKey(key) &&
                (actual.queryParameters[key] ?? '') !=
                    (target.queryParameters[key] ?? ''))) {
      throw const FormatException('Unexpected Hanime document');
    }
  }

  static (List<HanimeVideoBrief>, int) list(String source, Uri target) {
    final document = html.parse(source);
    _checkIdentity(document, target);
    final savedPath =
        RegExp(r'^/user/([1-9][0-9]*)/saves/?$').firstMatch(target.path);
    final savedRoot = savedPath == null
        ? null
        : document
            .querySelector('.user-tab-item-wrapper, .content-padding-new');
    final root = savedRoot ??
        document.querySelector('main, #content, .search-results') ??
        document.body!;
    final videos = _videos(root);
    final account = savedPath == null ? null : accountId(source);
    final savedAccountMatches =
        savedPath != null && account == savedPath.group(1);
    final hasListHost = document.querySelector('.home-rows-videos-wrapper, '
                '#home-rows-wrapper, .search-results, #search-results, .search-doujin-videos, '
                '.no-results') !=
            null ||
        savedRoot != null ||
        savedAccountMatches;
    if (videos.isEmpty && !hasListHost && savedRoot == null) {
      throw const FormatException('Missing Hanime list');
    }
    var last = int.tryParse(target.queryParameters['page'] ?? '') ?? 1;
    for (final anchor
        in document.querySelectorAll('.pagination a[href], a[rel="next"]')) {
      final uri = Uri.tryParse(anchor.attributes['href'] ?? '');
      final page = int.tryParse(uri?.queryParameters['page'] ?? '');
      if (page != null && page > last) last = page;
    }
    return (videos, last);
  }

  /// Parses the logged-in /subscriptions page (followed artists' latest uploads).
  static (List<HanimeVideoBrief>, int) subscriptionsList(
      String source, Uri target) {
    final document = html.parse(source);
    if (document.querySelector('a[href*="/login"]') != null &&
        document.querySelector('main') == null) {
      throw const FormatException('Login required');
    }
    final root = document.querySelector('main, #content') ?? document.body!;
    final videos = _videos(root);
    var last = int.tryParse(target.queryParameters['page'] ?? '') ?? 1;
    for (final anchor
        in document.querySelectorAll('.pagination a[href], a[rel="next"]')) {
      final uri = Uri.tryParse(anchor.attributes['href'] ?? '');
      final page = int.tryParse(uri?.queryParameters['page'] ?? '');
      if (page != null && page > last) last = page;
    }
    if (videos.isEmpty) {
      final container = document.querySelector(
          '.home-rows-videos-wrapper, .search-results, .no-results, main');
      if (container == null) throw const FormatException('Missing Hanime list');
    }
    return (videos, last);
  }

  static HanimeVideo video(String source, String id) {
    if (!isHanimeId(id)) throw const FormatException('Invalid Hanime ID');
    final document = html.parse(source);
    _checkIdentity(document, Uri.parse(hanimeVideoUrl(id)));
    final title = [
      text(document.querySelector('#shareBtn-title')),
      text(document.querySelector('h1')),
      document
              .querySelector('meta[property="og:title"]')
              ?.attributes['content'] ??
          '',
    ].where((s) => s.isNotEmpty).firstOrNull;
    if (title == null ||
        document.querySelector('#player, video, #video-details, '
                '.video-details-wrapper, .video-description-panel') ==
            null) {
      throw const FormatException('Missing Hanime video');
    }
    final sources = <String, VideoStream>{};
    for (final element in document.querySelectorAll('video source, video[src], '
        'video[data-src], [data-url], a[href*=".mp4"]')) {
      final url = mediaUrl(element.attributes['src'] ??
          element.attributes['data-src'] ??
          element.attributes['data-url'] ??
          element.attributes['href']);
      if (url.isEmpty ||
          !RegExp(r'\.mp4(?:[/?]|$)', caseSensitive: false)
              .hasMatch(Uri.parse(url).path)) {
        continue;
      }
      final hint = element.attributes['size'] ??
          element.attributes['data-quality'] ??
          element.attributes['label'] ??
          '${text(element)} $url';
      final height =
          RegExp(r'(2160|1440|1080|720|480|360|240)p?', caseSensitive: false)
              .firstMatch(hint)?[1];
      sources[url] = VideoStream(height == null ? 'MP4' : '${height}p', url);
    }
    final streams = sources.values.toList()
      ..sort((a, b) => a.height.compareTo(b.height));
    final poster = [
      _imageUrl(null,
          value: document
              .querySelector('meta[property="og:image"]')
              ?.attributes['content']),
      _imageUrl(null,
          value: document
              .querySelector('meta[name="twitter:image"]')
              ?.attributes['content']),
      _imageUrl(document.querySelector(
          '#player video, #video-details video, .video-details-wrapper video, video')),
      _imageUrl(document.querySelector('#player img, #video-details img, '
          '.video-details-wrapper img')),
    ].firstWhere((url) => url.isNotEmpty, orElse: () => '');
    final tags = <String>{};
    final tagCounts = <String, int>{};
    for (final element in document.querySelectorAll('.video-tags a, '
        'a[href*="tags%5B"], a[href*="tags["]')) {
      if (element.querySelector('.material-icons, .material-icons-outlined') !=
          null) {
        continue;
      }
      final rawLabel = text(element);
      final countMatch = RegExp(r'\s*\((\d+)\)\s*$').firstMatch(rawLabel);
      final label = rawLabel
          .replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '')
          .replaceFirst(RegExp(r'^#\s*'), '')
          .trim();
      if (label.isNotEmpty && label.length <= 120) {
        tags.add(label);
        final count = int.tryParse(countMatch?.group(1) ?? '');
        if (count != null) tagCounts[label] = count;
      }
    }
    final seriesRoot = document.querySelector('#playlist-scroll') ??
        document.querySelector('#video-playlist-wrapper') ??
        document.querySelector('.hover-video-playlist');
    final saveCheckbox =
        document.querySelector('#playlist-save-checkbox input, input#save');
    final playlist = seriesRoot == null
        ? <HanimeVideoBrief>[]
        : _videos(seriesRoot, currentId: id, currentTitle: title);
    final series = playlist.where((video) => video.id != id).toList();
    final seriesIds = series.map((v) => v.id).toSet();
    final relatedRoot = document.querySelector('#related-tabcontent');
    final subscribe = subscribeForm(source);
    final artistAnchor = document.querySelector('#video-artist-name');
    String? artistIdFromLink;
    final selfId = accountId(source);
    for (final link in document.querySelectorAll('a[href*="/user/"]')) {
      final candidate = RegExp(r'/user/([1-9][0-9]*)(?:[/?#]|$)')
          .firstMatch(link.attributes['href'] ?? '')
          ?.group(1);
      if (candidate != null &&
          candidate != selfId &&
          (link.querySelector('#video-user-avatar') != null ||
              artistIdFromLink == null)) {
        artistIdFromLink = candidate;
      }
      if (link.querySelector('#video-user-avatar') != null &&
          candidate != selfId) {
        break;
      }
    }
    final statusInput = document
        .querySelector('#video-subscribe-form input[name="subscribe-status"]');
    final statusValue = statusInput?.attributes['value']?.trim();
    return HanimeVideo(
        brief: HanimeVideoBrief(
            id: id,
            title: title,
            cover: poster,
            info:
                text(artistAnchor ?? document.querySelector('.video-author'))),
        sources: streams,
        isSaved: saveCheckbox?.attributes.containsKey('checked') ?? false,
        tags: tags.toList(),
        tagCounts: tagCounts,
        description: text(document.querySelector(
            '.video-description-panel .video-caption-text, '
            '.video-details-wrapper .video-caption-text, #video-description')),
        series: series,
        playlist: playlist,
        related: relatedRoot == null
            ? const []
            : _videos(relatedRoot)
                .where((v) => v.id != id && !seriesIds.contains(v.id))
                .toList(),
        authorName: text(artistAnchor),
        artistId: subscribe?.artistId ?? artistIdFromLink,
        accountUserId: subscribe?.userId ?? accountId(source),
        artistSubscribed: subscribe == null ? null : statusValue == '1');
  }
}

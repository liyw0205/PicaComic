import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'models.dart';
import 'site.dart';

class MissAvParser {
  MissAvParser._();

  static const baseUrl = MissAvVideoUrl.baseUrl;
  static const _reserved = {
    'search',
    'legacy',
    'login',
    'register',
    'saved',
    'history',
    'playlists',
    'favorites',
    'favorite',
    'account',
    'contact',
    'privacy',
    'terms',
    'new-releases',
    'most-popular',
    'genres',
    'actresses',
    'makers',
    'directors',
    'series',
    'labels',
    'new',
    'release',
    'today-hot',
    'weekly-hot',
    'monthly-hot',
    'english-subtitle',
    'chinese-subtitle',
    'uncensored-leak',
    'api',
    'random',
    'logout',
  };
  static const relationKinds = {
    'genres',
    'actresses',
    'makers',
    'series',
    'labels',
    'tags',
  };

  static String text(Element? e) =>
      e?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

  static String? siteUrl(String? raw, {String base = baseUrl}) {
    if (raw == null || raw.trim().isEmpty) return null;
    final uri = Uri.tryParse(base)?.resolve(raw.trim());
    return uri?.scheme == 'https' &&
            uri?.host == 'missav.ai' &&
            uri?.userInfo.isEmpty == true &&
            uri?.port == 443
        ? uri!.toString()
        : null;
  }

  static String? idOf(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final uri = Uri.tryParse(value.trim());
    if (uri == null || (uri.hasAuthority && siteUrl(value) == null))
      return null;
    final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    if (parts.isNotEmpty && RegExp(r'^dm\d+$').hasMatch(parts.first))
      parts.removeAt(0);
    if (parts.isNotEmpty && RegExp(r'^[a-z]{2}$').hasMatch(parts.first))
      parts.removeAt(0);
    if (parts.length != 1 || _reserved.contains(parts.single.toLowerCase()))
      return null;
    return RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{2,80}$').hasMatch(parts.single)
        ? parts.single
        : null;
  }

  static String browserNavigationPattern({String? videoId}) {
    final origin = '${RegExp.escape(baseUrl)}(?::443)?';
    if (videoId == null) return '^$origin(?:[/?#].*)?\$';
    final id = idOf(videoId);
    if (id == null) throw ArgumentError('Invalid MissAV video ID');
    return '^$origin/(?:cdn-cgi/.*|(?:dm\\d+/)?(?:[a-z]{2}/)?'
        '${RegExp.escape(id)}/?(?:[?#].*)?)\$';
  }

  static bool blocksVideoNavigation(String url, String videoId) {
    if (url == 'about:blank') return false;
    final safe = siteUrl(url);
    if (safe == null) return true;
    if (Uri.parse(safe).path.startsWith('/cdn-cgi/')) return false;
    return idOf(safe) != videoId;
  }

  static String image(Element? e, {String? pageUrl}) {
    if (e == null) return '';
    for (final key in const [
      'data-src',
      'data-original',
      'data-lazy-src',
      'data-original-src',
      'src',
    ]) {
      final url = imageUrl(e.attributes[key] ?? '', pageUrl: pageUrl);
      if (url.isNotEmpty) return url;
    }
    for (final key in const ['data-srcset', 'srcset']) {
      final candidates = e.attributes[key]?.split(',') ?? const <String>[];
      for (final candidate in candidates.reversed) {
        final raw = candidate.trim().split(RegExp(r'\s+')).firstOrNull ?? '';
        final url = imageUrl(raw, pageUrl: pageUrl);
        if (url.isNotEmpty) return url;
      }
    }
    return '';
  }

  static String imageUrl(String raw, {String? pageUrl}) {
    if (raw.trim().isEmpty) return '';
    final uri = Uri.tryParse(pageUrl ?? baseUrl)?.resolve(raw.trim());
    return uri?.scheme == 'https' && uri?.userInfo.isEmpty == true
        ? uri.toString()
        : '';
  }

  /// MissAV's OG metadata is not always the value shown in the information
  /// panel (notably release date and duration). Keep the page value readable.
  static String formatDuration(String raw) {
    final value = raw.trim();
    final seconds = int.tryParse(value);
    if (seconds == null || seconds < 0) return value;
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remainder = seconds % 60;
    return hours > 0
        ? '$hours:${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}'
        : '$minutes:${remainder.toString().padLeft(2, '0')}';
  }

  static bool isPromotionalDescription(String value) {
    final normalized = value.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) return false;
    return [
      '免费高清日本av',
      '日本av在线观看',
      '无需下载',
      '高速播放没有延迟',
      '超过十万部影片',
      '每日更新',
      '开始播放后不会再有广告',
      '支持任何装置',
      '免费加入会员',
      'free hd japanese av',
      'watch online without downloading',
      'over 100,000 videos',
      'updated daily',
      'join for free',
    ].any(normalized.contains);
  }

  static (String?, String?) preview(Element? card, {String? pageUrl}) {
    final video = card?.querySelector('video');
    final source = video?.querySelector('source');
    var snapshot = card?.attributes.containsKey('data-pica-preview') == true
        ? card
        : card?.querySelector('[data-pica-preview]');
    if (snapshot == null) {
      for (var parent = card?.parent;
          parent != null &&
              !{'main', 'body', 'html'}.contains(parent.localName);
          parent = parent.parent) {
        if (parent.attributes.containsKey('data-pica-preview')) {
          snapshot = parent;
          break;
        }
      }
    }
    final mime = video?.attributes['type'] ??
        source?.attributes['type'] ??
        snapshot?.attributes['data-pica-preview-type'];
    for (final raw in [
      video?.attributes['data-src'],
      video?.attributes['src'],
      source?.attributes['data-src'],
      source?.attributes['src'],
      snapshot?.attributes['data-pica-preview'],
    ]) {
      if (raw == null) continue;
      final url = imageUrl(raw, pageUrl: pageUrl);
      if (url.isNotEmpty) {
        return (url, mime?.trim().isEmpty == true ? null : mime?.trim());
      }
    }
    return (null, null);
  }

  static List<MissAvVideoBrief> videoList(String page, {String? pageUrl}) {
    final document = html.parse(page);
    final videos = <MissAvVideoBrief>[];
    final seen = <String>{};
    final thumbnails = document.querySelectorAll('.thumbnail.group');
    // A detail page renders the same recommendations in a sidebar and a
    // responsive grid.  The grid is the parent of every thumbnail, so using
    // the parent as the card repeats the first item for every child.
    final cards = thumbnails.isNotEmpty
        ? thumbnails
        : document
            .querySelectorAll('.video-card, article, a[href]')
            .where((e) => e.querySelector('img') != null);
    for (final card in cards) {
      // Detail-page recommendation snapshots may split the thumbnail and
      // its title link into sibling nodes inside an <article>.  Use that
      // item wrapper when it contains only this thumbnail; never promote a
      // thumbnail to a shared grid, otherwise every item would be repeated.
      final parent = card.parent;
      final item = parent != null &&
              parent.querySelectorAll('.thumbnail.group').length == 1 &&
              parent.querySelectorAll('a[href]').length <= 4
          ? parent
          : card;
      final anchors = [
        if (item.localName == 'a') item,
        ...item.querySelectorAll('a[href]')
      ];
      final videoAnchors =
          anchors.where((a) => idOf(a.attributes['href']) != null).toList();
      if (videoAnchors.isEmpty) continue;
      final anchor = videoAnchors.first;
      final id = idOf(anchor.attributes['href'])!;
      if (seen.contains(id)) continue;
      final named = videoAnchors
          .where((a) => text(a).isNotEmpty)
          // Duration badges are links too, but are not recommendation titles.
          .where((a) => !RegExp(r'^(?:\d{1,2}:){1,2}\d{2}$').hasMatch(text(a)))
          .toList();
      final heading =
          text(item.querySelector('.my-2, h2, h3, .title, .video-title'));
      final title = (anchor.attributes['title'] ??
              anchor.attributes['aria-label'] ??
              (heading.isNotEmpty
                  ? heading
                  : named.isNotEmpty
                      ? text(named.last)
                      : ''))
          .trim();
      var resolvedTitle = title;
      if (RegExp(r'^(?:\d{1,2}:){1,2}\d{2}$').hasMatch(resolvedTitle)) {
        resolvedTitle = '';
      }
      // MissAV's detail recommendations put the title link beside the
      // thumbnail. A browser snapshot may retain only the thumbnail as the
      // selected card, so look at the nearest single-card ancestor for a
      // named video link outside the thumbnail itself.
      if (resolvedTitle.isEmpty) {
        final nestedAnchors = item.querySelectorAll('a[href]').toSet();
        for (var parent = item.parent;
            parent != null &&
                !{'main', 'body', 'html'}.contains(parent.localName);
            parent = parent.parent) {
          if (parent.querySelectorAll('.thumbnail.group').length != 1) {
            continue;
          }
          final outside = parent.querySelectorAll('a[href]').where((a) =>
              !nestedAnchors.contains(a) &&
              idOf(a.attributes['href']) != null &&
              text(a).isNotEmpty);
          final candidate = outside.lastOrNull;
          if (candidate != null) {
            resolvedTitle = text(candidate);
            break;
          }
        }
      }
      final cover = item
          .querySelectorAll('img')
          .map((element) => image(element, pageUrl: pageUrl))
          .firstWhere((url) => url.isNotEmpty, orElse: () => '');
      if (resolvedTitle.isEmpty) continue;
      seen.add(id);
      final durationText = text(item.querySelector('time,.duration'));
      final duration = durationText.isNotEmpty
          ? durationText
          : RegExp(r'\b\d{1,2}:\d{2}(?::\d{2})?\b')
                  .firstMatch(text(item))
                  ?.group(0) ??
              '';
      final (previewUrl, previewMimeType) = preview(item, pageUrl: pageUrl);
      videos.add(MissAvVideoBrief(
          title: resolvedTitle,
          cover: cover,
          id: id,
          duration: duration,
          info: text(card.querySelector('.metadata,.info')),
          previewUrl: previewUrl,
          previewMimeType: previewMimeType,
          pageUrl:
              siteUrl(anchor.attributes['href'], base: pageUrl ?? baseUrl)));
    }
    return videos;
  }

  static int lastPage(String page, {String? pageUrl}) {
    var result = 1;
    for (final a in html.parse(page).querySelectorAll('a[href]')) {
      final url = siteUrl(a.attributes['href'], base: pageUrl ?? baseUrl);
      if (url == null) continue;
      final uri = Uri.parse(url);
      if (pageUrl != null && uri.path != Uri.parse(pageUrl).path) continue;
      final value = int.tryParse(uri.queryParameters['page'] ?? '');
      if (value != null && value > result && value <= 10000) result = value;
    }
    return result;
  }

  static String? nextUrl(String page, String pageUrl) {
    final current = Uri.parse(pageUrl);
    final pageNumber = int.tryParse(current.queryParameters['page'] ?? '') ?? 1;
    for (final a in html.parse(page).querySelectorAll('a[href]')) {
      final url = siteUrl(a.attributes['href'], base: pageUrl);
      if (url == null) continue;
      final uri = Uri.parse(url);
      if (uri.path == current.path &&
          int.tryParse(uri.queryParameters['page'] ?? '') == pageNumber + 1)
        return url;
    }
    return null;
  }

  static List<MissAvLink> navigation(String page, {String? pageUrl}) {
    final result = <MissAvLink>[];
    final seen = <String>{};
    for (final a in html.parse(page).querySelectorAll('a[href]')) {
      final url = siteUrl(a.attributes['href'], base: pageUrl ?? baseUrl);
      if (url == null) continue;
      final parts = Uri.parse(url).pathSegments;
      if (parts.isNotEmpty &&
          MissAvSite.sections.containsKey(parts.last) &&
          seen.add(parts.last)) {
        result.add(MissAvLink(MissAvSite.sections[parts.last]!, url,
            kind: parts.last));
      }
    }
    return result;
  }

  static MissAvCatalog catalog(String page, String pageUrl, String kind) {
    final document = html.parse(page);
    final result = <MissAvLink>[];
    final seen = <String>{};
    for (final a in (document.querySelector('main') ?? document.body!)
        .querySelectorAll('a[href]')) {
      final url = siteUrl(a.attributes['href'], base: pageUrl);
      if (url == null) continue;
      final parts = Uri.parse(url).pathSegments;
      final index = parts.indexOf(kind);
      final name = text(a);
      if (index < 0 ||
          index != parts.length - 2 ||
          name.isEmpty ||
          {'ranking', 'news'}.contains(parts.last) ||
          !seen.add(url)) continue;
      result.add(MissAvLink(name, url, kind: kind));
    }
    return MissAvCatalog(result, nextUrl: nextUrl(page, pageUrl));
  }

  static List<MissAvLink> bilingualLinks(List<MissAvLink> links,
      String language, List<MissAvLink> alternate, String alternateLanguage) {
    final names = {
      for (final link in alternate) MissAvSite.routeKey(link.url): link.name
    };
    return [
      for (final link in links)
        MissAvLink(link.name, link.url,
            kind: link.kind,
            chineseName: language == 'cn'
                ? link.name
                : alternateLanguage == 'cn'
                    ? names[MissAvSite.routeKey(link.url)]
                    : null,
            englishName: language == 'en'
                ? link.name
                : alternateLanguage == 'en'
                    ? names[MissAvSite.routeKey(link.url)]
                    : null),
    ];
  }

  static String? csrf(String page) => html
      .parse(page)
      .querySelector('meta[name="csrf-token"]')
      ?.attributes['content'];

  static MissAvVideo detail(String page, String pageUrl) {
    final id = idOf(pageUrl);
    if (id == null) throw const FormatException('Invalid detail URL');
    final document = html.parse(page);
    String meta(String name) =>
        document
            .querySelector('meta[property="$name"],meta[name="$name"]')
            ?.attributes['content']
            ?.trim() ??
        '';
    final title = meta('og:title').isNotEmpty
        ? meta('og:title')
        : text(document.querySelector('h1'));
    if (title.isEmpty) throw const FormatException('Missing detail title');
    String infoValue(String label) {
      for (final row in document.querySelectorAll('.text-secondary')) {
        final spans = row.querySelectorAll('span');
        if (spans.isEmpty ||
            text(spans.first).replaceAll(':', '').trim() != label) continue;
        final value = row.querySelector('time, .font-medium');
        if (value != null && text(value).isNotEmpty) return text(value);
      }
      return '';
    }

    String firstInfoValue(Iterable<String> labels) {
      for (final label in labels) {
        final value = infoValue(label);
        if (value.isNotEmpty) return value;
      }
      return '';
    }

    final visibleReleaseDate =
        firstInfoValue(const ['发行日期', '發行日期', 'Release date']);
    final originalTitle = firstInfoValue(const ['标题', '標題', 'Title']);
    final source = document
        .querySelectorAll('[x-data],[x-init],script:not([src])')
        .map((e) => e.localName == 'script'
            ? e.text
            : '${e.attributes['x-data'] ?? ''}\n${e.attributes['x-init'] ?? ''}')
        .join('\n');
    final itemId = RegExp(r'/api/items/([A-Za-z0-9_-]{1,100})/(?:view|save)')
        .firstMatch(source)
        ?.group(1);
    final links = <MissAvLink>[];
    final seen = <String>{};
    for (final a in document.querySelectorAll('a[href]')) {
      final url = siteUrl(a.attributes['href'], base: pageUrl);
      if (url == null) continue;
      final parts = Uri.parse(url).pathSegments;
      final kind = parts.where(relationKinds.contains).firstOrNull;
      if (kind != null &&
          parts.indexOf(kind) == parts.length - 2 &&
          text(a).isNotEmpty &&
          seen.add(url)) links.add(MissAvLink(text(a), url, kind: kind));
    }
    return MissAvVideo(
        brief: MissAvVideoBrief(
            title: title,
            cover: imageUrl(meta('og:image'), pageUrl: pageUrl),
            id: id,
            pageUrl: pageUrl,
            duration: formatDuration(meta('og:video:duration'))),
        url: pageUrl,
        itemId: itemId,
        description: isPromotionalDescription(meta('description'))
            ? ''
            : meta('description'),
        originalTitle: originalTitle,
        releaseDate: visibleReleaseDate.isNotEmpty
            ? visibleReleaseDate
            : meta('og:video:release_date'),
        links: links,
        recommendations: videoList(page, pageUrl: pageUrl)
            .where((v) => v.id != id)
            .toList());
  }
}

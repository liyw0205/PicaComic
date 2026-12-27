import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';

/// Parses Jable listing and video pages.
///
/// Every method throws [FormatException] when the document does not look like
/// the expected Jable page, so a challenge page or a site redesign surfaces as
/// an error instead of an empty result.
class JableParser {
  JableParser._();

  static final _hlsVariable =
      RegExp(r'''var\s+hlsUrl\s*=\s*['"]([^'"]+)['"]''');
  static final _hlsUrl =
      RegExp(r'''https://[^\s"'<>\\]+?\.m3u8(?:\?[^\s"'<>\\]*)?''');
  static final _isoDate = RegExp(r'\d{4}-\d{2}-\d{2}');

  static String text(Element? element) =>
      element?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

  static bool isChallengePage(String source) {
    final document = html.parse(source);
    final title =
        document.querySelector('title')?.text.trim().toLowerCase() ?? '';
    if (title.contains('just a moment') || title.contains('请稍候')) {
      return true;
    }
    if (document.querySelector('#cf-browser-verification, #challenge-form, '
            '#challenge-running, [name="cf-turnstile-response"]') !=
        null) {
      return true;
    }
    final challengeStage = document.querySelector('#challenge-stage');
    if (challengeStage != null && text(challengeStage).isNotEmpty) {
      return true;
    }
    // Only treat scripts actually bootstrapping a challenge as a challenge
    // page; normal Jable pages can include CF beacon/orchestrate scripts that
    // merely mention "challenge-platform" in their URL.
    for (final script in document.querySelectorAll('script')) {
      final src = (script.attributes['src'] ?? '').toLowerCase();
      final inline = script.text.toLowerCase();
      if (src.contains('orchestrate/chl_page/') ||
          inline.contains('_cf_chl_opt')) {
        return true;
      }
    }
    return false;
  }

  static String mediaUrl(String? raw) {
    if (raw == null || raw.trim().isEmpty || raw.startsWith('data:')) return '';
    final value = raw.trim();
    final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
    if (uri == null) return '';
    final resolved = Uri.parse(jableBaseUrl).resolveUri(uri);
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
      'data-src',
      'data-original',
      'data-lazy-src',
      'data-poster',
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
    return '';
  }

  static (List<JableVideoBrief>, int) list(String source, int currentPage) {
    if (isChallengePage(source)) {
      throw const FormatException('Unexpected Jable document');
    }
    final document = html.parse(source);
    final cards = document.querySelectorAll('.video-img-box');
    if (cards.isEmpty) {
      // An empty search result is legitimate, but a page without any list
      // container at all means the markup changed or the request was blocked.
      final container = document.querySelector(
          '[id^="list_videos"], #site-content, .content-header, .pagination');
      if (container == null) {
        throw const FormatException('Missing Jable list');
      }
    }
    final videos = <JableVideoBrief>[];
    final seen = <String>{};
    for (final card in cards) {
      final link = card.querySelector('.detail .title a') ??
          card.querySelector('.detail h6 a') ??
          card.querySelector('a[href*="/videos/"]');
      final id = jableIdOf(link?.attributes['href'] ?? '');
      if (id == null || !seen.add(id)) continue;
      final title = text(link);
      if (title.isEmpty) continue;
      videos.add(JableVideoBrief(
        title: title,
        cover: _image(
            card.querySelector('.img-box img') ?? card.querySelector('img')),
        id: id,
        duration: text(card.querySelector('.absolute-bottom-right .label') ??
            card.querySelector('.label')),
        info: text(card.querySelector('.detail .duration, .detail .meta')),
      ));
    }
    return (videos, lastPage(document, currentPage));
  }

  /// The largest page number offered by the pager, never below [currentPage].
  static int lastPage(Document document, int currentPage) {
    var last = currentPage < 1 ? 1 : currentPage;
    for (final link
        in document.querySelectorAll('.pagination .page-link, .pagination a')) {
      final value = link.attributes['href'];
      final page = int.tryParse(text(link)) ??
          int.tryParse(RegExp(r'/(\d+)/?$').firstMatch(value ?? '')?[1] ?? '');
      if (page != null && page > last) last = page;
    }
    return last;
  }

  static JableVideo video(String source, String id) {
    if (!isJableId(id)) {
      throw const FormatException('Invalid Jable ID');
    }
    if (isChallengePage(source)) {
      throw const FormatException('Unexpected Jable document');
    }
    final document = html.parse(source);
    final title = text(document.querySelector('.header-left h4')).isNotEmpty
        ? text(document.querySelector('.header-left h4'))
        : document
                .querySelector('meta[property="og:title"]')
                ?.attributes['content']
                ?.trim() ??
            '';
    if (title.isEmpty) throw const FormatException('Missing Jable video');

    final rawStream = _hlsVariable.firstMatch(source)?.group(1) ??
        _hlsUrl.firstMatch(source)?.group(0);
    final stream = rawStream?.replaceAll('&amp;', '&');
    final streamUrl = mediaUrl(stream);
    if (streamUrl.isEmpty) throw const FormatException('Missing Jable stream');

    final poster = [
      _image(document.querySelector('video#player')),
      mediaUrl(document
          .querySelector('meta[property="og:image"]')
          ?.attributes['content']),
    ].firstWhere((url) => url.isNotEmpty, orElse: () => '');

    List<JableLink> links(String selector) => [
          for (final anchor in document.querySelectorAll(selector))
            if (anchor.attributes['href'] case final href?)
              if (href.contains('/models/') || href.contains('/tags/'))
                JableLink(
                    anchor.attributes['data-original-title'] ??
                        anchor.attributes['title'] ??
                        text(anchor),
                    href),
        ];

    final date = _isoDate
        .firstMatch(
            text(document.querySelector('.header-right .inactive-color')))
        ?.group(0);

    final related = <JableVideoBrief>[];
    final seen = <String>{id};
    for (final card in document.querySelectorAll('.video-img-box')) {
      final link = card.querySelector('.detail .title a') ??
          card.querySelector('a[href*="/videos/"]');
      final relatedId = jableIdOf(link?.attributes['href'] ?? '');
      if (relatedId == null || !seen.add(relatedId)) continue;
      final relatedTitle = text(link);
      if (relatedTitle.isEmpty) continue;
      related.add(JableVideoBrief(
        title: relatedTitle,
        cover: _image(card.querySelector('img')),
        id: relatedId,
        duration: text(card.querySelector('.label')),
      ));
    }

    return JableVideo(
      id: normalizeJableId(id),
      title: title,
      poster: poster,
      sources: [VideoStream('HLS', streamUrl)],
      duration: text(document.querySelector('.header-right .duration')),
      added: date ?? '',
      performers: links('.header-left .models a.model'),
      tags: links('h5.tags a'),
      related: related,
    );
  }
}

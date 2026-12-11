import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'models.dart';

class MissAvParser {
  MissAvParser._();

  static const baseUrl = MissAvVideoUrl.baseUrl;
  static final _skipIds = <String>{
    'search',
    'login',
    'register',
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
  };

  static String _text(Element? element) =>
      element?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

  static String? idOf(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final uri = Uri.tryParse(value.trim());
    if (uri?.hasAuthority == true &&
        uri!.host != 'missav.ai' &&
        !uri.host.endsWith('.missav.ai')) {
      return null;
    }
    final path = uri?.path ?? value.trim().split(RegExp(r'[?#]')).first;
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    if (parts.any((part) => _skipIds.contains(part.toLowerCase()))) return null;
    final candidate = parts.last.trim();
    if (candidate.isEmpty ||
        candidate.length < 3 ||
        _skipIds.contains(candidate.toLowerCase())) {
      return null;
    }
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{2,80}$').hasMatch(candidate)) {
      return null;
    }
    return candidate;
  }

  static String _absolute(String value) {
    if (value.startsWith('//')) return 'https:$value';
    if (value.startsWith('/')) return '$baseUrl$value';
    return value;
  }

  static String _image(Element? image) {
    final value = image?.attributes['data-src'] ??
        image?.attributes['data-original'] ??
        image?.attributes['data-lazy-src'] ??
        image?.attributes['src'] ??
        '';
    return _absolute(value.trim());
  }

  static Element? _card(Element anchor) {
    Element? current = anchor;
    for (var i = 0; i < 5 && current != null; i++, current = current.parent) {
      final classes = current.classes;
      if (classes.any((c) => c.contains('video') || c == 'group')) {
        return current;
      }
    }
    return anchor.parent;
  }

  static List<MissAvVideoBrief> videoList(String page) {
    final document = html.parse(page);
    final videos = <MissAvVideoBrief>[];
    final seen = <String>{};
    for (final anchor in document.querySelectorAll('a[href]')) {
      final id = idOf(anchor.attributes['href']);
      if (id == null || !seen.add(id)) continue;
      final card = _card(anchor) ?? anchor;
      final image = card.querySelector('img');
      final title = (anchor.attributes['title'] ??
              anchor.attributes['aria-label'] ??
              _text(card.querySelector('h2, h3, .title, .video-title')))
          .trim();
      final cover = _image(image);
      if (title.isEmpty || cover.isEmpty) {
        seen.remove(id);
        continue;
      }
      final duration = _text(card.querySelector('time, .duration'));
      final info = _text(card.querySelector('.metadata, .info, .text-gray'));
      videos.add(MissAvVideoBrief(
          title: title, cover: cover, id: id, duration: duration, info: info));
    }
    return videos;
  }

  static int lastPage(String page) {
    final document = html.parse(page);
    var result = 1;
    for (final anchor in document.querySelectorAll('a[href]')) {
      final text = _text(anchor);
      final href = anchor.attributes['href'] ?? '';
      final match =
          RegExp(r'(?:page[=/]|/)(\d+)(?:/?$|[?#])', caseSensitive: false)
              .firstMatch(href);
      final value = int.tryParse(match?.group(1) ?? text);
      if (value != null && value > result && value < 10000) result = value;
    }
    return result;
  }
}

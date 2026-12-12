import 'package:pica_comic/comic_source/comic_source.dart';

import 'models.dart';
import 'parser.dart';
import 'site.dart';

class MissAvCatalogSnapshot {
  const MissAvCatalogSnapshot(this.catalog, this.savedAt,
      {this.loadedPage = 1});
  final MissAvCatalog catalog;
  final int savedAt;
  final int loadedPage;

  bool get isFresh {
    final age = DateTime.now().millisecondsSinceEpoch - savedAt;
    return age >= 0 && age <= MissAvCatalogCache.freshFor.inMilliseconds;
  }
}

class MissAvCatalogCache {
  MissAvCatalogCache(this.source);
  final ComicSource source;

  static const storageKey = 'missavCatalogPages';
  static const freshFor = Duration(days: 7);
  static const maxPages = 200;
  static const maxLinks = 1000;

  static List<MissAvLink> builtIn(String kind, String language) {
    final links = switch (kind) {
      'genres' => const [
          MissAvLink('VR', 'https://missav.ai/dm2093/cn/genres/VR',
              kind: 'genres',
              chineseName: '虚拟现实',
              englishName: 'Virtual reality'),
        ],
      'makers' => const [
          MissAvLink('Prestige', 'https://missav.ai/dm68/cn/makers/Prestige',
              kind: 'makers', chineseName: 'Prestige', englishName: 'Prestige'),
          MissAvLink("Moody's", "https://missav.ai/dm825/cn/makers/Moody%27s",
              kind: 'makers', chineseName: "Moody's", englishName: "Moody's"),
        ],
      _ => const <MissAvLink>[],
    };
    return [
      for (final link in links)
        MissAvLink(
            language == 'en'
                ? link.englishName ?? link.name
                : link.chineseName ?? link.name,
            MissAvSite.localize(link.url, language),
            kind: link.kind,
            chineseName: link.chineseName,
            englishName: link.englishName)
    ];
  }

  String _key(String kind, String language, int page) =>
      '$kind:$language:$page';

  MissAvCatalogSnapshot? read(String kind, String language,
      {int page = 1, bool allowStale = true}) {
    if (!{'genres', 'makers', 'actresses'}.contains(kind) ||
        !MissAvSite.languages.containsKey(language) ||
        page < 1 ||
        page > maxPages) return null;
    final data = source.data[storageKey];
    if (data is! Map || data['version'] != 1 || data['entries'] is! Map)
      return null;
    final record = (data['entries'] as Map)[_key(kind, language, page)];
    if (record is! Map || record['savedAt'] is! int || record['links'] is! List)
      return null;
    final savedAt = record['savedAt'] as int;
    final age = DateTime.now().millisecondsSinceEpoch - savedAt;
    if (age < 0 || (!allowStale && age > freshFor.inMilliseconds)) return null;
    final links = <MissAvLink>[];
    for (final value in (record['links'] as List).take(maxLinks)) {
      if (value is! Map ||
          value['name'] is! String ||
          value['url'] is! String ||
          (value['zh'] != null && value['zh'] is! String) ||
          (value['en'] != null && value['en'] is! String) ||
          MissAvParser.siteUrl(value['url'] as String?) == null ||
          MissAvSite.routeKey(value['url'] as String) !=
              '$kind/${Uri.parse(value['url'] as String).pathSegments.last}') {
        return null;
      }
      links.add(MissAvLink(value['name'] as String,
          MissAvParser.siteUrl(value['url'] as String)!,
          kind: kind,
          chineseName: value['zh'] as String?,
          englishName: value['en'] as String?));
    }
    final next = MissAvParser.siteUrl(record['next'] as String?);
    if (links.isEmpty) return null;
    return MissAvCatalogSnapshot(MissAvCatalog(links, nextUrl: next), savedAt,
        loadedPage: page);
  }

  MissAvCatalogSnapshot? readLocalized(String kind, String language,
      {int page = 1, bool freshOnly = false}) {
    final local = read(kind, language, page: page, allowStale: !freshOnly);
    if (local != null) return local;
    for (final otherLanguage in MissAvSite.languages.keys) {
      if (otherLanguage == language) continue;
      final other =
          read(kind, otherLanguage, page: page, allowStale: !freshOnly);
      if (other == null) continue;
      return MissAvCatalogSnapshot(
          MissAvCatalog([
            for (final link in other.catalog.links)
              MissAvLink(
                  language == 'en'
                      ? link.englishName ?? link.name
                      : link.chineseName ?? link.name,
                  MissAvSite.localize(link.url, language),
                  kind: kind,
                  chineseName: link.chineseName,
                  englishName: link.englishName)
          ],
              nextUrl: other.catalog.nextUrl == null
                  ? null
                  : MissAvSite.localize(other.catalog.nextUrl!, language)),
          other.savedAt,
          loadedPage: page);
    }
    return null;
  }

  MissAvCatalogSnapshot? readCollection(String kind, String language) {
    final first = readLocalized(kind, language);
    if (first == null) return null;
    final links = List<MissAvLink>.from(first.catalog.links);
    final seen = links.map((link) => MissAvSite.routeKey(link.url)).toSet();
    var next = first.catalog.nextUrl;
    var savedAt = first.savedAt;
    var page = 1;
    while (next != null && page < maxPages) {
      final uri = Uri.parse(next);
      if (MissAvSite.routeKey(next) != kind ||
          int.tryParse(uri.queryParameters['page'] ?? '') != page + 1) break;
      final cached = readLocalized(kind, language, page: page + 1);
      if (cached == null) break;
      links.addAll(cached.catalog.links
          .where((link) => seen.add(MissAvSite.routeKey(link.url))));
      next = cached.catalog.nextUrl;
      if (cached.savedAt < savedAt) savedAt = cached.savedAt;
      page++;
    }
    return MissAvCatalogSnapshot(MissAvCatalog(links, nextUrl: next), savedAt,
        loadedPage: page);
  }

  Future<void> write(
      String kind, String language, int page, MissAvCatalog catalog) async {
    if (!{'genres', 'makers', 'actresses'}.contains(kind) ||
        !MissAvSite.languages.containsKey(language) ||
        page < 1 ||
        page > maxPages ||
        catalog.links.isEmpty ||
        catalog.links.any((link) =>
            MissAvParser.siteUrl(link.url) == null ||
            MissAvSite.routeKey(link.url) !=
                '$kind/${Uri.parse(link.url).pathSegments.last}')) return;
    final data = source.data[storageKey];
    final entries = <String, dynamic>{};
    if (data is Map && data['version'] == 1 && data['entries'] is Map) {
      for (final entry in (data['entries'] as Map).entries) {
        if (entry.key is String && entry.value is Map) {
          final savedAt = (entry.value as Map)['savedAt'];
          if (savedAt is int &&
              savedAt <= DateTime.now().millisecondsSinceEpoch) {
            entries[entry.key] = entry.value;
          }
        }
      }
    }
    final key = _key(kind, language, page);
    entries.remove(key);
    entries[key] = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'next': MissAvParser.siteUrl(catalog.nextUrl),
      'links': [
        for (final link in catalog.links.take(maxLinks))
          {
            'name': link.name,
            'url': MissAvParser.siteUrl(link.url),
            if (link.chineseName != null) 'zh': link.chineseName,
            if (link.englishName != null) 'en': link.englishName,
          }
      ],
    };
    while (entries.length > maxPages) {
      entries.remove(entries.keys.first);
    }
    final next = {'version': 1, 'entries': entries};
    source.data[storageKey] = next;
    try {
      await source.saveData();
    } catch (_) {
      if (identical(source.data[storageKey], next)) {
        if (data == null) {
          source.data.remove(storageKey);
        } else {
          source.data[storageKey] = data;
        }
      }
      rethrow;
    }
  }
}

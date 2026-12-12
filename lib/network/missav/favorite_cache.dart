import 'dart:convert';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'models.dart';
import 'parser.dart';
import 'site.dart';

class MissAvFavoriteSnapshot {
  const MissAvFavoriteSnapshot(
      this.videos, this.more, this.nextUrl, this.savedAt,
      {this.loadedPage = 1});
  final List<MissAvVideoBrief> videos;
  final bool more;
  final String? nextUrl;
  final int savedAt;
  final int loadedPage;

  bool get isFresh {
    final age = DateTime.now().millisecondsSinceEpoch - savedAt;
    return age >= 0 && age <= MissAvFavoriteCache.freshFor.inMilliseconds;
  }
}

/// Private snapshots belong to one source instance and explicit account revision.
class MissAvFavoriteCache {
  MissAvFavoriteCache(this.source)
      : _epoch = source.requestEpoch.value,
        _revision = source.data['missavAccountRevision'] ?? 0;
  final ComicSource source;
  final int _epoch;
  final Object _revision;
  static const storageKey = 'missavPrivateLists';
  static const freshFor = Duration(minutes: 10);
  static const maxVideos = 400, maxPages = 12;
  bool get _current =>
      identical(ComicSource.find(missavKey), source) &&
      source.requestEpoch.value == _epoch &&
      source.isLogin &&
      (source.data['missavAccountRevision'] ?? 0) == _revision;

  String? _key(String path, int page) {
    final safe = MissAvParser.siteUrl(path);
    if (safe == null || page < 1 || MissAvSite.routeKey(safe) != 'saved')
      return null;
    final uri = Uri.parse(safe);
    final query = Map<String, String>.from(uri.queryParameters)..remove('page');
    final keys = query.keys.toList()..sort();
    return jsonEncode([
      MissAvSite.languageOf(safe),
      'saved',
      page,
      {for (final key in keys) key: query[key]}
    ]);
  }

  MissAvFavoriteSnapshot? read(String path, {int page = 1}) {
    if (!_current) return null;
    final data = source.data[storageKey];
    final key = _key(path, page);
    if (key == null ||
        data is! Map ||
        data['version'] != 1 ||
        data['revision'] != _revision ||
        data['entries'] is! Map) return null;
    final record = (data['entries'] as Map)[key];
    if (record is! Map ||
        record['videos'] is! List ||
        record['savedAt'] is! int ||
        record['more'] is! bool) return null;
    final age =
        DateTime.now().millisecondsSinceEpoch - (record['savedAt'] as int);
    if (age < 0 || age > const Duration(days: 30).inMilliseconds) return null;
    final previewsFresh = age <= freshFor.inMilliseconds;
    try {
      final videos = <MissAvVideoBrief>[];
      for (final value in (record['videos'] as List).take(maxVideos)) {
        if (value is! Map ||
            value['id'] is! String ||
            value['title'] is! String ||
            value['cover'] is! String ||
            MissAvParser.idOf(value['url'] as String?) != value['id'])
          return null;
        videos.add(MissAvVideoBrief(
            id: value['id'],
            title: value['title'],
            cover: MissAvParser.imageUrl(value['cover']),
            duration: value['duration'] as String? ?? '',
            info: value['info'] as String? ?? '',
            previewUrl: previewsFresh && value['preview'] is String
                ? MissAvParser.imageUrl(value['preview'] as String)
                : null,
            previewMimeType:
                previewsFresh ? value['previewType'] as String? : null,
            pageUrl: MissAvParser.siteUrl(value['url'] as String?)));
      }
      return MissAvFavoriteSnapshot(
          videos,
          record['more'] as bool,
          MissAvParser.siteUrl(record['next'] as String?),
          record['savedAt'] as int,
          loadedPage: record['loadedPage'] is int
              ? (record['loadedPage'] as int).clamp(1, 10000)
              : 1);
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> write(String path, List<MissAvVideoBrief> videos,
      {int page = 1,
      int loadedPage = 1,
      bool more = false,
      String? nextUrl}) async {
    final key = _key(path, page);
    // Never save a truncated list with a cursor that would skip its missing items.
    if (!_current || key == null || videos.length > maxVideos) return;
    final previous = source.data[storageKey];
    final entries = <String, dynamic>{};
    if (previous is Map &&
        previous['version'] == 1 &&
        previous['revision'] == _revision &&
        previous['entries'] is Map) {
      for (final entry in (previous['entries'] as Map).entries) {
        if (entry.key is String) entries[entry.key] = entry.value;
      }
    }
    entries.remove(key);
    entries[key] = {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'more': more,
      'loadedPage': loadedPage.clamp(1, 10000),
      'next': MissAvParser.siteUrl(nextUrl),
      'videos': [
        for (final video in videos.take(maxVideos))
          {
            'id': video.id,
            'title': video.title,
            'cover': video.cover,
            'url': video.url,
            'duration': video.duration,
            'info': video.info,
            if (video.previewUrl != null) 'preview': video.previewUrl,
            if (video.previewMimeType != null)
              'previewType': video.previewMimeType,
          }
      ],
    };
    while (entries.length > maxPages) {
      entries.remove(entries.keys.first);
    }
    final next = {'version': 1, 'revision': _revision, 'entries': entries};
    source.data[storageKey] = next;
    try {
      await source.saveData();
    } catch (_) {
      if (_current && identical(source.data[storageKey], next)) {
        if (previous == null) {
          source.data.remove(storageKey);
        } else {
          source.data[storageKey] = previous;
        }
      }
      rethrow;
    }
  }
}

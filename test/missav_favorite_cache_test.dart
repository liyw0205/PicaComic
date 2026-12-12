import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/favorite_cache.dart';
import 'package:pica_comic/network/missav/models.dart';

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
  int saves = 0;
  bool failSaves = false;
  @override
  Future<void> saveData() async {
    saves++;
    if (failSaves) throw StateError('save failed');
  }
}

void main() {
  late _Source source;
  late List<ComicSource> previous;
  const video = MissAvVideoBrief(
      id: 'ssis-001',
      title: 'Saved item',
      cover: '',
      duration: '01:20',
      pageUrl: 'https://missav.ai/cn/ssis-001');
  setUp(() {
    previous = ComicSource.sources;
    source = _Source()..data['account'] = 'web';
    ComicSource.sources = [source];
  });
  tearDown(() => ComicSource.sources = previous);

  test(
      'successful snapshots survive serialization and preserve confirmed emptiness',
      () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video],
        more: true, nextUrl: 'https://missav.ai/cn/saved?page=2');
    source.data = jsonDecode(jsonEncode(source.data));
    final restored = MissAvFavoriteCache(source).read('/cn/saved');
    expect(restored!.videos.single.id, video.id);
    expect(restored.more, isTrue);
    expect(restored.nextUrl, 'https://missav.ai/cn/saved?page=2');
    expect(restored.isFresh, isTrue);
    await cache.write('/cn/saved', []);
    expect(cache.read('/cn/saved')!.videos, isEmpty);
  });

  test('expired successful snapshots remain available but are not fresh',
      () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video]);
    final data = source.data[MissAvFavoriteCache.storageKey] as Map;
    final entries = data['entries'] as Map;
    final key = entries.keys.single;
    final record = entries[key] as Map;
    record['savedAt'] = DateTime.now()
        .subtract(MissAvFavoriteCache.freshFor + const Duration(seconds: 1))
        .millisecondsSinceEpoch;

    final restored = MissAvFavoriteCache(source).read('/cn/saved');
    expect(restored!.videos.single.id, video.id);
    expect(restored.isFresh, isFalse);
  });

  test('language, page and account revision isolate private lists', () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video]);
    expect(cache.read('/en/saved'), isNull);
    expect(cache.read('/cn/saved', page: 2), isNull);
    source.data['missavAccountRevision'] = 1;
    expect(cache.read('/cn/saved'), isNull);
    expect(MissAvFavoriteCache(source).read('/cn/saved'), isNull);
    await cache.write('/cn/saved', [video]);
    expect(source.saves, 1);
  });

  test('logout and source invalidation prevent stale reads and writes',
      () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video]);
    source.data['account'] = null;
    expect(cache.read('/cn/saved'), isNull);
    await cache.write('/cn/saved', []);
    source.data['account'] = 'web';
    source.invalidateRequests();
    expect(cache.read('/cn/saved'), isNull);
    await cache.write('/cn/saved', []);
    expect(source.saves, 1);
  });

  test('snapshot page and item limits are bounded', () async {
    final cache = MissAvFavoriteCache(source);
    final videos = List.filled(MissAvFavoriteCache.maxVideos, video);
    for (var page = 1; page <= MissAvFavoriteCache.maxPages + 1; page++) {
      await cache.write('/cn/saved', videos, page: page);
    }
    expect(cache.read('/cn/saved'), isNull);
    expect(
        cache.read('/cn/saved', page: MissAvFavoriteCache.maxPages + 1)!.videos,
        hasLength(MissAvFavoriteCache.maxVideos));
  });

  test('oversized snapshots keep the last complete list and cursor', () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video],
        more: true, nextUrl: 'https://missav.ai/cn/saved?page=2');
    await cache.write(
        '/cn/saved', List.filled(MissAvFavoriteCache.maxVideos + 1, video),
        more: false, loadedPage: 20);
    final snapshot = cache.read('/cn/saved')!;
    expect(snapshot.videos, hasLength(1));
    expect(snapshot.loadedPage, 1);
    expect(snapshot.nextUrl, 'https://missav.ai/cn/saved?page=2');
    expect(snapshot.more, isTrue);
  });

  test('failed persistence restores the last successful private snapshot',
      () async {
    final cache = MissAvFavoriteCache(source);
    await cache.write('/cn/saved', [video]);
    final previous = source.data[MissAvFavoriteCache.storageKey];
    source.failSaves = true;
    await expectLater(cache.write('/cn/saved', []), throwsStateError);
    expect(source.data[MissAvFavoriteCache.storageKey], same(previous));
    expect(MissAvFavoriteCache(source).read('/cn/saved')!.videos, hasLength(1));
  });
}

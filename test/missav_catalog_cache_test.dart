import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/catalog_cache.dart';
import 'package:pica_comic/network/missav/models.dart';

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
  @override
  Future<void> saveData() async {
    if (failSaves) throw StateError('save failed');
  }

  bool failSaves = false;
}

void main() {
  late _Source source;
  late List<ComicSource> previous;

  setUp(() {
    previous = ComicSource.sources;
    source = _Source();
    ComicSource.sources = [source];
  });
  tearDown(() => ComicSource.sources = previous);

  test('verified built-ins retain localized routes and bilingual labels', () {
    final chinese = MissAvCatalogCache.builtIn('genres', 'cn').single;
    final english = MissAvCatalogCache.builtIn('genres', 'en').single;
    expect(chinese.url, 'https://missav.ai/dm2093/cn/genres/VR');
    expect(english.url, 'https://missav.ai/dm2093/en/genres/VR');
    expect(chinese.bilingualName, '虚拟现实 / Virtual reality');
    expect(MissAvCatalogCache.builtIn('makers', 'cn'), hasLength(2));
    expect(MissAvCatalogCache.builtIn('actresses', 'cn'), isEmpty);
  });

  test('catalog pages survive serialization and localize cached links',
      () async {
    final cache = MissAvCatalogCache(source);
    await cache.write(
        'genres',
        'en',
        1,
        const MissAvCatalog([
          MissAvLink('Virtual reality', 'https://missav.ai/dm2093/en/genres/VR',
              kind: 'genres',
              chineseName: '虛擬現實',
              englishName: 'Virtual reality')
        ], nextUrl: 'https://missav.ai/en/genres?page=2'));
    source.data = jsonDecode(jsonEncode(source.data));

    final restored = MissAvCatalogCache(source).readLocalized('genres', 'cn')!;
    expect(restored.catalog.links.single.url,
        'https://missav.ai/dm2093/cn/genres/VR');
    expect(
        restored.catalog.links.single.bilingualName, '虛擬現實 / Virtual reality');
    expect(restored.catalog.nextUrl, 'https://missav.ai/cn/genres?page=2');
  });

  test('kind, locale and page isolate cached catalog pages', () async {
    final cache = MissAvCatalogCache(source);
    await cache.write(
        'makers',
        'cn',
        1,
        const MissAvCatalog([
          MissAvLink('Prestige', 'https://missav.ai/dm68/cn/makers/Prestige',
              kind: 'makers')
        ]));
    expect(cache.read('genres', 'cn'), isNull);
    expect(cache.read('makers', 'cn', page: 2), isNull);
    expect(cache.read('makers', 'ja'), isNull);
    expect(cache.readLocalized('makers', 'en')!.catalog.links.single.url,
        'https://missav.ai/dm68/en/makers/Prestige');
  });

  test('expired snapshots remain readable for fallback but not fresh-only',
      () async {
    final cache = MissAvCatalogCache(source);
    await cache.write(
        'makers',
        'cn',
        1,
        const MissAvCatalog([
          MissAvLink('Prestige', 'https://missav.ai/dm68/cn/makers/Prestige',
              kind: 'makers')
        ]));
    final data = source.data[MissAvCatalogCache.storageKey] as Map;
    final entries = data['entries'] as Map;
    final record = entries.values.single as Map;
    record['savedAt'] = DateTime.now()
        .subtract(MissAvCatalogCache.freshFor + const Duration(seconds: 1))
        .millisecondsSinceEpoch;

    expect(cache.read('makers', 'cn'), isNotNull);
    expect(cache.read('makers', 'cn', allowStale: false), isNull);
  });

  test(
      'offline categories retain old successful pages and restore all loaded pages',
      () async {
    final cache = MissAvCatalogCache(source);
    await cache.write(
        'actresses',
        'cn',
        1,
        const MissAvCatalog([
          MissAvLink('Actor one', 'https://missav.ai/cn/actresses/actor-one',
              kind: 'actresses')
        ], nextUrl: 'https://missav.ai/cn/actresses?page=2'));
    await cache.write(
        'actresses',
        'cn',
        2,
        const MissAvCatalog([
          MissAvLink('Actor two', 'https://missav.ai/cn/actresses/actor-two',
              kind: 'actresses')
        ], nextUrl: 'https://missav.ai/cn/actresses?page=3'));
    final entries =
        (source.data[MissAvCatalogCache.storageKey] as Map)['entries'] as Map;
    for (final record in entries.values) {
      record['savedAt'] = DateTime.now()
          .subtract(const Duration(days: 400))
          .millisecondsSinceEpoch;
    }
    final restored = cache.readCollection('actresses', 'en')!;
    expect(restored.catalog.links.map((link) => link.name),
        ['Actor one', 'Actor two']);
    expect(restored.catalog.links.first.url,
        'https://missav.ai/en/actresses/actor-one');
    expect(restored.loadedPage, 2);
    expect(restored.catalog.nextUrl, 'https://missav.ai/en/actresses?page=3');
    expect(restored.isFresh, isFalse);
    expect(cache.read('actresses', 'cn', allowStale: false), isNull);
  });

  test('failed persistence does not replace a successful catalog snapshot',
      () async {
    final cache = MissAvCatalogCache(source);
    const original = MissAvCatalog([
      MissAvLink('Original', 'https://missav.ai/cn/makers/Original',
          kind: 'makers')
    ]);
    await cache.write('makers', 'cn', 1, original);
    final previous = source.data[MissAvCatalogCache.storageKey];
    source.failSaves = true;
    await expectLater(
        cache.write(
            'makers',
            'cn',
            1,
            const MissAvCatalog([
              MissAvLink(
                  'Replacement', 'https://missav.ai/cn/makers/Replacement',
                  kind: 'makers')
            ])),
        throwsStateError);
    expect(source.data[MissAvCatalogCache.storageKey], same(previous));
    expect(cache.read('makers', 'cn')!.catalog.links.single.name, 'Original');
  });

  test('empty or malformed catalogs never evict existing successful data',
      () async {
    final cache = MissAvCatalogCache(source);
    const original = MissAvCatalog([
      MissAvLink('Studio', 'https://missav.ai/cn/makers/Studio', kind: 'makers')
    ]);
    await cache.write('makers', 'cn', 1, original);
    final previous = source.data[MissAvCatalogCache.storageKey];
    for (final invalid in [
      const MissAvCatalog([]),
      const MissAvCatalog(
          [MissAvLink('Foreign', 'https://other.test/cn/makers/Studio')]),
      const MissAvCatalog(
          [MissAvLink('Wrong kind', 'https://missav.ai/cn/genres/VR')]),
    ]) {
      await cache.write('makers', 'cn', 1, invalid);
      expect(source.data[MissAvCatalogCache.storageKey], same(previous));
    }
  });
}

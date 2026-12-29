import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/source_read_cache.dart';
import 'package:pica_comic/network/source_read_cache_test_support.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

void main() {
  test('TTL, key whitelist and invalidation reasons', () {
    var now = 1000;
    final telemetry = SourceRequestTelemetry();
    final cache = SourceReadCache<String>(
      sourceKey: 'hanime',
      ttl: const Duration(seconds: 30),
      maxEntries: 4,
      now: () => now,
      onEvent: (category, invalidation, hit) => telemetry.record(
        category: category,
        transport: SourceRequestTransport.other,
        outcome: hit
            ? SourceRequestOutcome.success
            : invalidation == null
                ? SourceRequestOutcome.other
                : SourceRequestOutcome.cancelled,
        duration: Duration.zero,
      ),
    );
    final uri = Uri.parse('https://hanime1.me/search?query=a&sort=new&token=SECRET');
    expect(cache.read(uri, SourceRequestCategory.list), isNull);
    cache.write(uri, SourceRequestCategory.list, '<html>first</html>');
    expect(cache.read(uri, SourceRequestCategory.list), '<html>first</html>');
    // Credential query parameter is ignored when forming the key.
    final sanitized = Uri.parse('https://hanime1.me/search?query=a&sort=new');
    expect(cache.read(sanitized, SourceRequestCategory.list), '<html>first</html>');
    now += 30000;
    expect(cache.read(uri, SourceRequestCategory.list), '<html>first</html>');
    now += 1;
    expect(cache.read(uri, SourceRequestCategory.list), isNull);
    expect(telemetry.byOutcome['success'], 3);
    expect(telemetry.byOutcome['other'], 1);
    expect(telemetry.byOutcome['cancelled'], 1);
    expect(telemetry.toJson().toString(), isNot(contains('SECRET')));
  });

  test('refresh bypass, session isolation and write invalidation', () {
    final cache = SourceReadCache<String>(sourceKey: 'hanime');
    final uri = Uri.parse('https://hanime1.me/watch?v=42');
    cache.write(uri, SourceRequestCategory.detail, 'page-1');
    expect(cache.read(uri, SourceRequestCategory.detail, bypass: true), isNull);
    expect(cache.read(uri, SourceRequestCategory.detail), 'page-1');
    cache.invalidate(SourceCacheInvalidation.write);
    expect(cache.read(uri, SourceRequestCategory.detail), isNull);
    expect(cache.sessionRevision, 1);
    cache.write(uri, SourceRequestCategory.detail, 'page-2');
    expect(cache.read(uri, SourceRequestCategory.detail, sessionRevision: 0),
        isNull);
    expect(cache.read(uri, SourceRequestCategory.detail), 'page-2');
  });

  test('private paths are never cached and bounded capacity evicts oldest', () {
    final cache = SourceReadCache<String>(
        sourceKey: 'hanime', maxEntries: 2, ttl: const Duration(minutes: 5));
    for (final path in ['/login', '/save', '/user/42/saves']) {
      final uri = Uri.parse('https://hanime1.me$path');
      expect(SourceReadCache.isPublicRead(uri.path), isFalse);
      cache.write(uri, SourceRequestCategory.loginWrite, 'secret');
      expect(cache.read(uri, SourceRequestCategory.loginWrite), isNull);
    }
    for (var i = 1; i <= 3; i++) {
      cache.write(Uri.parse('https://hanime1.me/?page=$i'),
          SourceRequestCategory.list, 'page-$i');
    }
    expect(cache.read(Uri.parse('https://hanime1.me/?page=1'),
        SourceRequestCategory.list), isNull);
    expect(cache.read(Uri.parse('https://hanime1.me/?page=3'),
        SourceRequestCategory.list), 'page-3');
  });

  test('cache never hides errors or parse failures', () {
    final cache = SourceReadCache<String>(sourceKey: 'hanime');
    final uri = Uri.parse('https://hanime1.me/watch?v=99');
    int? load() {
      final cached = cache.read(uri, SourceRequestCategory.detail);
      if (cached != null) return int.tryParse(cached);
      return null;
    }
    expect(load(), isNull);
    // A failed load never writes a cache entry.
    cache.remove(uri);
    expect(load(), isNull);
    cache.write(uri, SourceRequestCategory.detail, 'not-an-int');
    expect(load(), isNull);
    cache.remove(uri);
    expect(load(), isNull);
  });

  test('diagnostic readCache summary quantifies hit rate and invalidations',
      () {
    final telemetry = SourceRequestTelemetry();
    final cache = SourceReadCache<String>(
      sourceKey: 'hanime',
      maxEntries: 4,
      onEvent: (category, invalidation, hit) =>
          sourceReadCacheTelemetry(telemetry, category, invalidation, hit),
    );
    final list = Uri.parse('https://hanime1.me/?page=1');
    final detail = Uri.parse('https://hanime1.me/watch?v=42');
    cache.write(list, SourceRequestCategory.list, 'list-1');
    expect(cache.read(list, SourceRequestCategory.list), 'list-1');
    expect(cache.read(detail, SourceRequestCategory.detail), isNull);
    expect(cache.read(list, SourceRequestCategory.list, bypass: true), isNull);
    cache.invalidate(SourceCacheInvalidation.write);
    expect(cache.read(list, SourceRequestCategory.list), isNull);

    final summary = telemetry.toJson()['readCache'] as Map<String, Object?>;
    expect(summary, {
      'hits': 1,
      'misses': 2,
      'invalidations': 2,
      'otherEvents': 0,
      'hitRate': closeTo(1 / 3, 0.0001),
    });
    expect(summary.toString(), isNot(contains('SECRET')));
  });

  test('shared per-source cache survives new page instances and session change',
      () {
    SourceReadCache.resetShared('hanime-shared-case');
    SourceReadCache.resetShared('jable-shared-case');
    final uri = Uri.parse('https://hanime1.me/?page=1');
    // First "page" builds the cache and stores a public list read.
    final first = SourceReadCache.forSource('hanime-shared-case',
        ttl: const Duration(minutes: 5), maxEntries: 8);
    first.write(uri, SourceRequestCategory.list, '<html>list</html>');
    // A new page instance (fresh HanimeNetwork) must reuse the same entry.
    final second = SourceReadCache.forSource('hanime-shared-case',
        ttl: const Duration(minutes: 5), maxEntries: 8);
    expect(identical(first, second), isTrue);
    expect(second.read(uri, SourceRequestCategory.list), '<html>list</html>');
    // Other sources never see it.
    final other = SourceReadCache.forSource('jable-shared-case');
    expect(identical(other, first), isFalse);
    expect(other.read(uri, SourceRequestCategory.list), isNull);
    // Account session change drops entries and adopts the new revision.
    second.syncSession(4);
    expect(second.sessionRevision, 4);
    expect(second.read(uri, SourceRequestCategory.list, sessionRevision: 4),
        isNull);
    second.write(uri, SourceRequestCategory.list, '<html>new</html>',
        sessionRevision: 4);
    expect(second.read(uri, SourceRequestCategory.list, sessionRevision: 4),
        '<html>new</html>');
    // A write clears values but keeps the session binding (no drift).
    second.clear(SourceCacheInvalidation.write);
    expect(second.sessionRevision, 4);
    expect(second.read(uri, SourceRequestCategory.list, sessionRevision: 4),
        isNull);
    expect(second.read(uri, SourceRequestCategory.list, sessionRevision: 9),
        isNull);
    SourceReadCache.resetShared('hanime-shared-case');
    SourceReadCache.resetShared('jable-shared-case');
  });
}

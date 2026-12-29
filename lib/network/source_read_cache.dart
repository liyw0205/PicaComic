import 'package:pica_comic/network/source_request_telemetry.dart';

/// Why a cached read was not used.
enum SourceCacheInvalidation {
  expired,
  refresh,
  sessionChanged,
  sourceChanged,
  write,
  eviction,
  error,
}

/// Bounded, source-scoped read-only cache for repeated public page reads.
///
/// Keys are constructed from a normalized path and an allow-list of safe query
/// parameters only: never from full URLs, headers, cookies, tokens or bodies.
/// Failures are never cached and never hidden by a stale entry.
class SourceReadCache<T> {
  SourceReadCache({
    required this.sourceKey,
    this.ttl = const Duration(seconds: 30),
    this.maxEntries = 64,
    int Function()? now,
    this.onEvent,
  })  : _now = now ?? _defaultClock;

  static final Map<String, SourceReadCache<String>> _shared = {};

  /// Shared per-source cache, so re-entering a page (which builds a fresh
  /// network object) still benefits from repeated reads within the TTL.
  /// Entries stay bound to the account session revision, so a new page in
  /// another session can never read them.
  static SourceReadCache<String> forSource(
    String sourceKey, {
    Duration ttl = const Duration(seconds: 30),
    int maxEntries = 32,
    void Function(SourceRequestCategory category,
        SourceCacheInvalidation? invalidation, bool hit)? onEvent,
  }) {
    final existing = _shared[sourceKey];
    if (existing != null) {
      // Keep the newest wiring (e.g. after a source is re-registered).
      if (onEvent != null) existing.onEvent = onEvent;
      return existing;
    }
    return _shared[sourceKey] = SourceReadCache<String>(
      sourceKey: sourceKey,
      ttl: ttl,
      maxEntries: maxEntries,
      onEvent: onEvent,
    );
  }

  /// Test/seam helper: drops a shared instance (e.g. on logout).
  static void resetShared(String? sourceKey) {
    if (sourceKey == null) {
      _shared.clear();
      return;
    }
    _shared.remove(sourceKey)?.clear(SourceCacheInvalidation.sourceChanged);
  }

  final String sourceKey;
  final Duration ttl;
  final int maxEntries;
  final int Function() _now;
  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;
  void Function(SourceRequestCategory category,
      SourceCacheInvalidation? invalidation, bool hit)? onEvent;

  final Map<String, _Entry<T>> _entries = <String, _Entry<T>>{};
  int _sessionRevision = 0;

  int get sessionRevision => _sessionRevision;

  /// Adopts the caller's account session revision, dropping entries when it
  /// changed. Unlike [invalidate] this cannot drift away from the source's own
  /// counter, so a shared cache keeps working across page instances.
  void syncSession(int revision) {
    if (revision == _sessionRevision) return;
    final count = _entries.length;
    _entries.clear();
    _sessionRevision = revision;
    for (var i = 0; i < count; i++) {
      onEvent?.call(SourceRequestCategory.other,
          SourceCacheInvalidation.sessionChanged, false);
    }
  }

  /// Drops cached values without changing the session binding (writes).
  void clear([SourceCacheInvalidation reason = SourceCacheInvalidation.write]) {
    final count = _entries.length;
    _entries.clear();
    for (var i = 0; i < count; i++) {
      onEvent?.call(SourceRequestCategory.other, reason, false);
    }
  }

  /// Called on account/source change or after a write operation.
  void invalidate([SourceCacheInvalidation reason = SourceCacheInvalidation.sessionChanged]) {
    final count = _entries.length;
    _entries.clear();
    _sessionRevision++;
    for (var i = 0; i < count; i++) {
      onEvent?.call(SourceRequestCategory.other, reason, false);
    }
  }

  /// Builds a credential-free key from a normalized path and safe parameters.
  static String keyFor(Uri uri, {int sessionRevision = 0}) {
    const allowedParams = {
      'page',
      'query',
      'keyword',
      'sort',
      'tags[]',
      'genre',
      'v',
    };
    final params = <String, String>{};
    for (final entry in uri.queryParameters.entries) {
      if (allowedParams.contains(entry.key.toLowerCase())) {
        params[entry.key.toLowerCase()] = entry.value;
      }
    }
    final names = params.keys.toList()..sort();
    final query = names.map((name) => '$name=${params[name]}').join('&');
    final path = uri.path.isEmpty ? '/' : uri.path;
    return '$sessionRevision|$path${query.isEmpty ? '' : '?$query'}';
  }

  static bool isPublicRead(String path) {
    final lower = path.toLowerCase();
    const privateSegments = [
      '/login',
      '/logout',
      '/register',
      '/save',
      '/subscribe',
      '/favorite',
      '/bookmark',
      '/user/',
      '/account',
      '/settings',
    ];
    for (final segment in privateSegments) {
      if (lower.contains(segment)) return false;
    }
    return true;
  }

  /// Returns a cached value when fresh, otherwise null and records the reason.
  T? read(Uri uri, SourceRequestCategory category,
      {bool bypass = false, int? sessionRevision}) {
    final revision = sessionRevision ?? _sessionRevision;
    if (revision != _sessionRevision) {
      onEvent?.call(category, SourceCacheInvalidation.sessionChanged, false);
      return null;
    }
    if (bypass) {
      onEvent?.call(category, SourceCacheInvalidation.refresh, false);
      return null;
    }
    final key = keyFor(uri, sessionRevision: revision);
    final entry = _entries[key];
    if (entry == null) {
      onEvent?.call(category, null, false);
      return null;
    }
    if (_now() - entry.savedAt > ttl.inMilliseconds) {
      _entries.remove(key);
      onEvent?.call(category, SourceCacheInvalidation.expired, false);
      return null;
    }
    _entries.remove(key);
    _entries[key] = entry;
    onEvent?.call(category, null, true);
    return entry.value;
  }

  /// Stores a successful public read. Never caches errors or private content.
  void write(Uri uri, SourceRequestCategory category, T value,
      {int? sessionRevision}) {
    final revision = sessionRevision ?? _sessionRevision;
    if (revision != _sessionRevision || !isPublicRead(uri.path)) return;
    final key = keyFor(uri, sessionRevision: revision);
    _entries.remove(key);
    _entries[key] = _Entry<T>(value, _now());
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
      onEvent?.call(category, SourceCacheInvalidation.eviction, false);
    }
  }

  /// Drops a single key after a failed or invalidated read.
  void remove(Uri uri, {int? sessionRevision}) {
    _entries.remove(keyFor(uri, sessionRevision: sessionRevision ?? _sessionRevision));
  }
}

class _Entry<T> {
  _Entry(this.value, this.savedAt);
  final T value;
  final int savedAt;
}

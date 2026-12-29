/// Logical category of a request issued by a video/comic source.
enum SourceRequestCategory { list, detail, play, api, loginWrite, download, other }

/// Transport that actually carried the request to the network.
enum SourceRequestTransport { dio, webview, headless, bridge, native, other }

/// Coarse result category used by bounded diagnostics. Provider-controlled
/// messages, URLs, tokens and response bodies are never stored here.
enum SourceRequestOutcome {
  success,
  challenge,
  loginExpired,
  timeout,
  rateLimited,
  network,
  parse,
  cancelled,
  httpError,
  other,
}

SourceRequestCategory parseSourceRequestCategory(Object? value) {
  if (value is SourceRequestCategory) return value;
  final name = value?.toString().trim().toLowerCase();
  for (final category in SourceRequestCategory.values) {
    if (category.name.toLowerCase() == name) return category;
  }
  return SourceRequestCategory.other;
}

SourceRequestTransport parseSourceRequestTransport(Object? value) {
  if (value is SourceRequestTransport) return value;
  final name = value?.toString().trim().toLowerCase();
  for (final transport in SourceRequestTransport.values) {
    if (transport.name.toLowerCase() == name) return transport;
  }
  return SourceRequestTransport.other;
}

SourceRequestOutcome parseSourceRequestOutcome(Object? value) {
  if (value is SourceRequestOutcome) return value;
  final name = value?.toString().trim().toLowerCase();
  for (final outcome in SourceRequestOutcome.values) {
    if (outcome.name.toLowerCase() == name) return outcome;
  }
  return SourceRequestOutcome.other;
}

/// Infers a coarse request category from an HTTP method and a normalized path.
/// The path is used only for comparisons and is never retained in counters.
SourceRequestCategory inferSourceRequestCategory(String method, String path) {
  final verb = method.toUpperCase();
  final p = path.toLowerCase();
  if (p.contains('/download') ||
      p.contains('/file/') ||
      p.endsWith('/file') ||
      p.contains('/attachment')) {
    return SourceRequestCategory.download;
  }
  if (verb != 'GET' && verb != 'HEAD') {
    if (p.contains('login') ||
        p.contains('signin') ||
        p.contains('logout') ||
        p.contains('register') ||
        p.contains('token') ||
        p.contains('/save') ||
        p.contains('/subscribe') ||
        p.contains('/favorite') ||
        p.contains('/bookmark') ||
        p.contains('/user/')) {
      return SourceRequestCategory.loginWrite;
    }
    return SourceRequestCategory.api;
  }
  if (p.contains('/play') ||
      p.contains('/stream') ||
      p.contains('.m3u8') ||
      p.contains('/hls')) {
    return SourceRequestCategory.play;
  }
  if (p.contains('/watch') ||
      RegExp(r'/videos?/[^/]+').hasMatch(p) ||
      p.contains('/detail') ||
      p.contains('/post/')) {
    return SourceRequestCategory.detail;
  }
  if (p.startsWith('/api/') ||
      p.contains('/api/') ||
      p.startsWith('/ajax')) {
    return SourceRequestCategory.api;
  }
  if (p == '/' ||
      p.isEmpty ||
      p.contains('search') ||
      p.contains('latest') ||
      p.contains('hot') ||
      p.contains('new') ||
      p.contains('popular') ||
      p.contains('trending') ||
      p.contains('subscription') ||
      p.contains('/user/') ||
      p.contains('/category') ||
      p.contains('/list')) {
    return SourceRequestCategory.list;
  }
  return SourceRequestCategory.other;
}

/// Fixed duration buckets (milliseconds):
/// [0,100), [100,300), [300,1000), [1000,3000), [3000,10000), [10000,inf).
const List<int> sourceRequestDurationEdgesMs = <int>[100, 300, 1000, 3000, 10000];

int sourceRequestDurationBucket(int milliseconds) {
  final value = milliseconds < 0 ? 0 : milliseconds;
  for (var i = 0; i < sourceRequestDurationEdgesMs.length; i++) {
    if (value < sourceRequestDurationEdgesMs[i]) return i;
  }
  return sourceRequestDurationEdgesMs.length;
}

/// Fixed-size, per-source request telemetry embedded in [SourceNetworkHealth].
///
/// Every map key comes from a fixed enum (or a bounded fallback chain of enum
/// names), so long-running sessions cannot grow memory without bound. No URL,
/// query string, header, cookie, token or request body is accepted by [record].
class SourceRequestTelemetry {
  static const int maxFallbackChains = 32;
  static const int maxChainLength = 4;
  static const int maxRetryBucket = 5;

  int total = 0;
  final Map<String, int> byTransport = <String, int>{};
  final Map<String, int> byCategory = <String, int>{};
  final Map<String, int> byOutcome = <String, int>{};
  final Map<String, int> byCategoryTransport = <String, int>{};
  final Map<String, int> byCategoryTransportOutcome = <String, int>{};
  final Map<String, List<int>> durationBucketsMs = <String, List<int>>{};
  final Map<String, int> fallbackChains = <String, int>{};
  final Map<String, int> fallbackOutcomes = <String, int>{};
  final List<int> retryHistogram = List<int>.filled(maxRetryBucket + 1, 0);

  /// Read-only cache outcomes recorded under the `other` transport:
  /// hits (success), misses (other), bypass/invalidation (cancelled).
  /// Derived from [byCategoryTransportOutcome] and [total] so counters stay
  /// bounded and the diagnostic format needs no new fields.
  Map<String, Object?> readCacheSummary() {
    var hits = 0;
    var misses = 0;
    var invalidations = 0;
    var otherEvents = 0;
    for (final entry in byCategoryTransportOutcome.entries) {
      final parts = entry.key.split('|');
      if (parts.length != 3 || parts[1] != 'other') continue;
      final isCacheEvent = parts[0] == 'list' ||
          parts[0] == 'detail' ||
          // Bulk clears (`invalidate`/`clear`/`syncSession`) are emitted with
          // the neutral `other` category because they span many keys.
          parts[0] == 'other';
      if (!isCacheEvent) {
        otherEvents += entry.value;
        continue;
      }
      if (parts[2] == 'success') {
        hits += entry.value;
      } else if (parts[2] == 'other') {
        misses += entry.value;
      } else if (parts[2] == 'cancelled') {
        invalidations += entry.value;
      } else {
        otherEvents += entry.value;
      }
    }
    final decisions = hits + misses;
    return <String, Object?>{
      'hits': hits,
      'misses': misses,
      'invalidations': invalidations,
      'otherEvents': otherEvents,
      'hitRate': decisions == 0 ? 0.0 : hits / decisions,
    };
  }

  /// Records one completed request attempt. This method never throws.
  void record({
    required SourceRequestCategory category,
    required SourceRequestTransport transport,
    Iterable<SourceRequestTransport>? fallbackChain,
    required SourceRequestOutcome outcome,
    required Duration duration,
    int retries = 0,
    int count = 1,
  }) {
    if (count <= 0) return;
    try {
      total += count;
      final categoryName = category.name;
      final transportName = transport.name;
      final outcomeName = outcome.name;
      final transportKey = '$categoryName|$transportName';
      final outcomeKey = '$categoryName|$transportName|$outcomeName';

      byTransport[transportName] =
          (byTransport[transportName] ?? 0) + count;
      byCategory[categoryName] = (byCategory[categoryName] ?? 0) + count;
      byOutcome[outcomeName] = (byOutcome[outcomeName] ?? 0) + count;
      byCategoryTransport[transportKey] =
          (byCategoryTransport[transportKey] ?? 0) + count;
      byCategoryTransportOutcome[outcomeKey] =
          (byCategoryTransportOutcome[outcomeKey] ?? 0) + count;

      final buckets = durationBucketsMs.putIfAbsent(
          transportKey, () => List<int>.filled(6, 0));
      buckets[sourceRequestDurationBucket(duration.inMilliseconds)] += count;

      retryHistogram[retries.clamp(0, maxRetryBucket)] += count;

      var label = _fallbackLabel(fallbackChain, transport);
      if (!fallbackChains.containsKey(label) &&
          fallbackChains.length >= maxFallbackChains - 1) {
        label = 'overflow';
      }
      fallbackChains[label] = (fallbackChains[label] ?? 0) + count;
      final fallbackOutcomeKey = '$label|$outcomeName';
      fallbackOutcomes[fallbackOutcomeKey] =
          (fallbackOutcomes[fallbackOutcomeKey] ?? 0) + count;
    } catch (_) {
      // Diagnostics must never interfere with the request it observes.
    }
  }

  String _fallbackLabel(
      Iterable<SourceRequestTransport>? chain, SourceRequestTransport finalHop) {
    final hops = <String>[];
    if (chain != null) {
      for (final hop in chain) {
        if (hops.length >= maxChainLength) break;
        hops.add(hop.name);
      }
    }
    if (hops.isEmpty) hops.add(finalHop.name);
    if (hops.length >= maxChainLength) {
      hops[hops.length - 1] = finalHop.name;
    } else if (hops.last != finalHop.name) {
      hops.add(finalHop.name);
    }
    final label = hops.join('>');
    return label;
  }

  Map<String, Object?> toJson() {
    Map<String, int> sorted(Map<String, int> source) => Map.unmodifiable(
        Map<String, int>.fromEntries(source.entries.toList()
          ..sort((a, b) => a.key.compareTo(b.key))));
    return <String, Object?>{
      'total': total,
      'byTransport': sorted(byTransport),
      'byCategory': sorted(byCategory),
      'byOutcome': sorted(byOutcome),
      'byCategoryTransport': sorted(byCategoryTransport),
      'byCategoryTransportOutcome': sorted(byCategoryTransportOutcome),
      'durationBucketsMs': Map.unmodifiable({
        for (final key in durationBucketsMs.keys.toList()..sort())
          key: List<int>.unmodifiable(durationBucketsMs[key]!),
      }),
      'durationBucketEdgesMs': List<int>.unmodifiable(sourceRequestDurationEdgesMs),
      'fallbackChains': sorted(fallbackChains),
      'fallbackOutcomes': sorted(fallbackOutcomes),
      'retryHistogram': List<int>.unmodifiable(retryHistogram),
      'readCache': readCacheSummary(),
    };
  }

  void reset() {
    total = 0;
    byTransport.clear();
    byCategory.clear();
    byOutcome.clear();
    byCategoryTransport.clear();
    byCategoryTransportOutcome.clear();
    durationBucketsMs.clear();
    fallbackChains.clear();
    fallbackOutcomes.clear();
    for (var i = 0; i < retryHistogram.length; i++) {
      retryHistogram[i] = 0;
    }
  }
}

import 'package:pica_comic/network/source_read_cache.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

/// Telemetry bridge for [SourceReadCache] events.
///
/// Cache hits/misses/invalidations are counted under `api` with the
/// `other` transport so they never inflate real network counts.
void sourceReadCacheTelemetry(
  SourceRequestTelemetry telemetry,
  SourceRequestCategory category,
  SourceCacheInvalidation? invalidation,
  bool hit,
) {
  telemetry.record(
    category: category,
    transport: SourceRequestTransport.other,
    outcome: hit
        ? SourceRequestOutcome.success
        : invalidation == null
            ? SourceRequestOutcome.other
            : SourceRequestOutcome.cancelled,
    duration: Duration.zero,
  );
}

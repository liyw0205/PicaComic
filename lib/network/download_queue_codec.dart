/// Pure helpers for decoding and validating persisted download queue
/// snapshots. Keeping these stateless makes corruption/version edge cases easy
/// to verify without spinning up a DownloadManager instance.
class DownloadQueueCodec {
  const DownloadQueueCodec._();

  static const int currentVersion = 1;
  static const String fileName = 'newDownload.json';

  static Map<String, dynamic> decodeEnvelope(Object? value) {
    if (value is! Map) {
      throw const FormatException('Invalid download queue snapshot');
    }
    final envelope = Map<String, dynamic>.from(value);
    final version = envelope['version'];
    if (version != null && version != currentVersion) {
      throw FormatException('Unsupported download queue version: $version');
    }
    if (envelope.containsKey('generation') && generationOf(envelope) < 0) {
      throw const FormatException('Invalid download queue generation');
    }
    final state = envelope['state'];
    if (state != null && state != 'committed') {
      throw const FormatException('Uncommitted download queue snapshot');
    }
    if (envelope['downloading'] is! List) {
      throw const FormatException('Missing download queue records');
    }
    return envelope;
  }

  static int generationOf(Map<String, dynamic> envelope) {
    final generation = envelope['generation'];
    if (generation == null) return 0;
    if (generation is int) return generation;
    if (generation is num && generation == generation.toInt()) {
      return generation.toInt();
    }
    throw const FormatException('Invalid download queue generation');
  }

  /// Extract paused IDs that still correspond to tasks in [restoredIds].
  static Set<String> restorePausedIds(
      Map<String, dynamic> envelope, Iterable<String> restoredIds) {
    final validIds = restoredIds.toSet();
    return <String>{
      for (final id in (envelope['pausedIds'] as List? ?? const []))
        if (id is String && validIds.contains(id)) id,
    };
  }
}

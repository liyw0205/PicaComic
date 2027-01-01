import 'package:flutter/foundation.dart';

/// Remembers images that recently failed to load so a page rebuild does not
/// hammer a dead cover URL or an unreachable image host forever.
///
/// Without this, a failing cover is retried on every rebuild of the widget
/// tree (and each attempt itself retries), so a single unreachable cover keeps
/// producing requests and log lines for as long as the page stays open.
class ImageLoadBackoff {
  ImageLoadBackoff._();

  /// First cooldown after a failure; doubles per consecutive failure.
  static const Duration baseDelay = Duration(seconds: 20);

  /// Upper bound so a recovered host is picked up again within minutes.
  static const Duration maxDelay = Duration(minutes: 5);

  static const int maxEntries = 256;

  /// Injectable clock for tests.
  static DateTime Function() clock = DateTime.now;

  static final Map<String, _Failure> _failures = {};

  /// How long the caller should still wait before asking for [key] again.
  static Duration remaining(String key) {
    final failure = _failures[key];
    if (failure == null) return Duration.zero;
    final elapsed = clock().difference(failure.failedAt);
    if (elapsed >= failure.cooldown) return Duration.zero;
    return failure.cooldown - elapsed;
  }

  /// Records another failure for [key]; consecutive failures back off further.
  static void recordFailure(String key) {
    final previous = _failures.remove(key);
    final streak = (previous?.streak ?? 0) + 1;
    final cooldown = _cooldownFor(streak);
    _failures[key] = _Failure(clock(), cooldown, streak);
    _trim();
  }

  static void clear(String key) => _failures.remove(key);

  static void reset() => _failures.clear();

  @visibleForTesting
  static int get entryCount => _failures.length;

  @visibleForTesting
  static int streakOf(String key) => _failures[key]?.streak ?? 0;

  static Duration _cooldownFor(int streak) {
    var cooldown = baseDelay;
    for (var i = 1; i < streak; i++) {
      cooldown *= 2;
      if (cooldown >= maxDelay) return maxDelay;
    }
    return cooldown > maxDelay ? maxDelay : cooldown;
  }

  static void _trim() {
    while (_failures.length > maxEntries) {
      _failures.remove(_failures.keys.first);
    }
  }
}

class _Failure {
  _Failure(this.failedAt, this.cooldown, this.streak);

  final DateTime failedAt;
  final Duration cooldown;
  final int streak;
}

/// Thrown instead of starting a network request while a key is cooling down.
class ImageLoadCooldownException implements Exception {
  const ImageLoadCooldownException(this.key, this.remaining);

  final String key;
  final Duration remaining;

  @override
  String toString() =>
      'ImageLoadCooldownException($key, waiting ${remaining.inSeconds}s)';
}

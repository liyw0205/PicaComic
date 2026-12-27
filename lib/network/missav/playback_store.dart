import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';

import 'models.dart';

class MissAvPlaybackCheckpoint {
  const MissAvPlaybackCheckpoint(this.positionMs, this.durationMs, this.savedAt,
      {this.played = false});

  final int positionMs;
  final int durationMs;
  final int savedAt;
  final bool played;

  bool canResume({DateTime? now}) {
    final age = (now ?? DateTime.now()).millisecondsSinceEpoch - savedAt;
    return age >= 0 &&
        age <= MissAvPlaybackStore.retention.inMilliseconds &&
        positionMs > 0 &&
        durationMs > 0 &&
        positionMs < durationMs;
  }
}

class MissAvPlaybackPreferences {
  const MissAvPlaybackPreferences(
      {this.speed = 1,
      this.quality = 0,
      this.fullscreenOrientation = 'landscape',
      this.subtitleOffsetMs = 0,
      this.subtitleFontSize = 24});

  final double speed;
  final int quality;
  final String fullscreenOrientation;
  final int subtitleOffsetMs;
  final int subtitleFontSize;

  MissAvPlaybackPreferences copyWith(
          {double? speed,
          int? quality,
          String? fullscreenOrientation,
          int? subtitleOffsetMs,
          int? subtitleFontSize}) =>
      MissAvPlaybackPreferences(
          speed: speed ?? this.speed,
          quality: quality ?? this.quality,
          fullscreenOrientation:
              fullscreenOrientation ?? this.fullscreenOrientation,
          subtitleOffsetMs: subtitleOffsetMs ?? this.subtitleOffsetMs,
          subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize);
}

/// Local playback state is bounded and keyed by the stable MissAV slug.
class MissAvPlaybackStore {
  MissAvPlaybackStore(this.source);

  final ComicSource source;

  static const checkpointKey = 'missavPlaybackCheckpoints';
  static const preferencesKey = 'missavPlaybackPreferences';
  static const historyMigrationKey = 'missavPlaybackHistoryMigrated';
  static final _migrations = <ComicSource, Future<void>>{};
  static const retention = Duration(days: 30);
  static const maxEntries = 100;
  static const speeds = VideoPlayerPreferences.speeds;
  static const orientations = ['landscape', 'portrait', 'system'];
  Future<void> _writes = Future<void>.value();

  bool get _current => identical(ComicSource.find(missavKey), source);

  bool hasPlayed(String id) {
    final history = HistoryManager.cache;
    if (!_current || !_validId(id)) return false;
    final item =
        history?.isOpen == true ? history!.findSync('missav:$id') : null;
    if (item != null && sourceIdMatches(item.type.value, missavKey))
      return true;
    return (history?.isOpen != true || source.data[historyMigrationKey] != 1) &&
        readCheckpoint(id)?.played == true;
  }

  /// Consume old playback evidence once; deleted history must not reappear
  /// from a checkpoint that remains available for resume.
  Future<void> migratePlayedHistory() {
    final running = _migrations[source];
    if (running != null) return running;
    final history = HistoryManager.cache;
    if (!_current ||
        history?.isOpen != true ||
        source.data[historyMigrationKey] == 1) return Future<void>.value();
    final future = _migrate(history!).whenComplete(() {
      _migrations.remove(source);
    });
    _migrations[source] = future;
    return future;
  }

  Future<void> _migrate(HistoryManager history) async {
    final migrated = <History>[];
    final data = source.data[checkpointKey];
    if (data is Map && data['version'] == 1 && data['entries'] is Map) {
      for (final item in (data['entries'] as Map).entries.take(maxEntries)) {
        if (!_current ||
            !history.isOpen ||
            !identical(HistoryManager.cache, history)) return;
        final id = item.key, entry = item.value;
        if (id is! String ||
            !_validId(id) ||
            entry is! Map ||
            entry['played'] != true ||
            entry['savedAt'] is! int ||
            entry['positionMs'] is! int ||
            entry['durationMs'] is! int) continue;
        final savedAt = entry['savedAt'] as int;
        final position = entry['positionMs'] as int;
        final duration = entry['durationMs'] as int;
        if (savedAt < 0 ||
            savedAt > DateTime.now().millisecondsSinceEpoch ||
            position < 0 ||
            duration <= 0 ||
            position > duration ||
            history.findSync('missav:$id') != null) continue;
        migrated.add(History(
            const HistoryType(missavSourceId),
            DateTime.fromMillisecondsSinceEpoch(savedAt),
            id,
            '',
            '',
            0,
            0,
            'missav:$id'));
      }
    }
    if (migrated.isNotEmpty &&
        _current &&
        history.isOpen &&
        identical(HistoryManager.cache, history)) {
      await history.addHistoryBatch(migrated);
    }
    if (_current &&
        history.isOpen &&
        identical(HistoryManager.cache, history)) {
      await _persist(historyMigrationKey, 1);
    }
  }

  MissAvPlaybackCheckpoint? readCheckpoint(String id) {
    if (!_current || !_validId(id)) return null;
    final data = source.data[checkpointKey];
    if (data is! Map || data['version'] != 1 || data['entries'] is! Map) {
      return null;
    }
    final entry = (data['entries'] as Map)[id];
    if (entry is! Map ||
        entry['positionMs'] is! int ||
        entry['durationMs'] is! int ||
        entry['savedAt'] is! int) return null;
    final positionMs = entry['positionMs'] as int;
    final durationMs = entry['durationMs'] as int;
    if (positionMs < 0 || durationMs <= 0 || positionMs > durationMs) {
      return null;
    }
    final checkpoint = MissAvPlaybackCheckpoint(entry['positionMs'] as int,
        entry['durationMs'] as int, entry['savedAt'] as int,
        played: entry['played'] == true);
    final age = DateTime.now().millisecondsSinceEpoch - checkpoint.savedAt;
    return age < 0 || age > retention.inMilliseconds ? null : checkpoint;
  }

  MissAvPlaybackPreferences readPreferences() {
    if (!_current) return const MissAvPlaybackPreferences();
    final data = source.data[preferencesKey];
    if (data is! Map || data['version'] != 1) {
      return const MissAvPlaybackPreferences();
    }
    final rawSpeed = data['speed'];
    final speed = rawSpeed is num ? rawSpeed.toDouble() : 1.0;
    final quality = data['quality'] is int ? data['quality'] as int : 0;
    final offset =
        data['subtitleOffsetMs'] is int ? data['subtitleOffsetMs'] as int : 0;
    final fontSize =
        data['subtitleFontSize'] is int ? data['subtitleFontSize'] as int : 24;
    return MissAvPlaybackPreferences(
        speed: speeds.contains(speed) ? speed : 1,
        quality: quality >= 0 && quality <= 4320 ? quality : 0,
        fullscreenOrientation: orientations.contains(data['orientation'])
            ? data['orientation'] as String
            : 'landscape',
        subtitleOffsetMs: offset.clamp(-60000, 60000).toInt(),
        subtitleFontSize: fontSize.clamp(12, 64).toInt());
  }

  Future<void> saveCheckpoint(String id, double position, double duration,
      {DateTime? now, bool played = false}) async {
    if (!_current || !_validId(id) || !position.isFinite || !duration.isFinite)
      return;
    await migratePlayedHistory();
    if (!_current) return;
    final timestamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final previous = source.data[checkpointKey];
    final entries = <String, dynamic>{};
    if (previous is Map &&
        previous['version'] == 1 &&
        previous['entries'] is Map) {
      for (final item in (previous['entries'] as Map).entries) {
        if (item.key is String && item.value is Map) {
          final savedAt = (item.value as Map)['savedAt'];
          if (savedAt is int &&
              timestamp - savedAt >= 0 &&
              timestamp - savedAt <= retention.inMilliseconds) {
            entries[item.key as String] = item.value;
          }
        }
      }
    }
    final previousEntry = entries.remove(id);
    entries[id] = {
      'positionMs': position.round().clamp(0, 7 * 24 * 60 * 60 * 1000).toInt(),
      'durationMs': duration.round().clamp(0, 7 * 24 * 60 * 60 * 1000).toInt(),
      'savedAt': timestamp,
      'played':
          played || previousEntry is Map && previousEntry['played'] == true,
    };
    while (entries.length > maxEntries) {
      entries.remove(entries.keys.first);
    }
    await _persist(checkpointKey, {
      'version': 1,
      'entries': entries,
    });
  }

  Future<void> savePreferences(MissAvPlaybackPreferences preferences) async {
    if (!_current ||
        !speeds.contains(preferences.speed) ||
        !orientations.contains(preferences.fullscreenOrientation) ||
        preferences.subtitleOffsetMs < -60000 ||
        preferences.subtitleOffsetMs > 60000 ||
        preferences.subtitleFontSize < 12 ||
        preferences.subtitleFontSize > 64 ||
        preferences.quality < 0 ||
        preferences.quality > 4320) return;
    await _persist(preferencesKey, {
      'version': 1,
      'speed': preferences.speed,
      'quality': preferences.quality,
      'orientation': preferences.fullscreenOrientation,
      'subtitleOffsetMs': preferences.subtitleOffsetMs,
      'subtitleFontSize': preferences.subtitleFontSize,
    });
  }

  Future<void> _persist(String key, Object value) async {
    final write = _writes.catchError((_) {}).then((_) async {
      if (!_current) return;
      final previous = source.data[key];
      source.data[key] = value;
      try {
        await source.saveData();
      } catch (_) {
        if (_current && identical(source.data[key], value)) {
          if (previous == null) {
            source.data.remove(key);
          } else {
            source.data[key] = previous;
          }
        }
        rethrow;
      }
    });
    _writes = write;
    await write;
  }

  bool _validId(String id) =>
      RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{2,80}$').hasMatch(id);
}

/// A visit, a paused frame or a seek alone is not evidence of playback.
class MissAvPlaybackObserver {
  double? _position;
  Object? _seekRevision;

  void reset() => _position = null;

  bool observe(Map<String, dynamic>? state) {
    if (_seekRevision != state?['seekRevision']) {
      _seekRevision = state?['seekRevision'];
      reset();
    }
    final position = state?['currentTime'];
    final width = state?['width'];
    if (state?['ready'] != true ||
        state?['paused'] != false ||
        state?['seeking'] == true ||
        width is! num ||
        !width.isFinite ||
        width <= 0 ||
        position is! num ||
        !position.isFinite ||
        position <= 0) {
      reset();
      return false;
    }
    final previous = _position;
    _position = position.toDouble();
    return previous != null && position > previous && position - previous <= 5;
  }
}

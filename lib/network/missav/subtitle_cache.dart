import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:pica_comic/foundation/app.dart';

import 'subtitle.dart';

/// Cached source/translated subtitle for one video.
///
/// The original cues are kept alongside the translation so changing the AI
/// configuration can re-translate without downloading the source again.
class MissAvSubtitleCacheRecord {
  const MissAvSubtitleCacheRecord({
    required this.name,
    required this.original,
    this.language,
    this.translated,
    this.translationDigest,
    this.translationTarget,
    required this.updatedAt,
  });

  final String name;
  final String? language;
  final List<MissAvSubtitleCue> original;
  final List<MissAvSubtitleCue>? translated;
  final String? translationDigest;
  final String? translationTarget;
  final DateTime updatedAt;

  bool matchesTranslation(String digest, String target) =>
      translationDigest == digest && translationTarget == target;

  Map<String, Object?> toJson() => {
        'version': 1,
        'name': name,
        if (language != null) 'language': language,
        'original': _encodeCues(original),
        if (translated != null) 'translated': _encodeCues(translated!),
        if (translationDigest != null)
          'translationDigest': translationDigest,
        if (translationTarget != null)
          'translationTarget': translationTarget,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  static MissAvSubtitleCacheRecord? fromJson(Object? value) {
    try {
      if (value is! Map) return null;
      final name = value['name'];
      if (name is! String || name.length > 512) return null;
      final original = _decodeCues(value['original']);
      final translated = value['translated'] == null
          ? null
          : _decodeCues(value['translated']);
      if (original == null || (value['translated'] != null && translated == null)) {
        return null;
      }
      if (original.isEmpty) return null;
      final language = value['language'];
      final digest = value['translationDigest'];
      final target = value['translationTarget'];
      final updated = DateTime.tryParse('${value['updatedAt'] ?? ''}');
      if ((language != null && language is! String) ||
          (digest != null && digest is! String) ||
          (target != null && target is! String)) {
        return null;
      }
      return MissAvSubtitleCacheRecord(
        name: name,
        language: language as String?,
        original: original,
        translated: translated,
        translationDigest: digest as String?,
        translationTarget: target as String?,
        updatedAt: updated ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
    } on Object {
      return null;
    }
  }

  static List<List<Object>> _encodeCues(List<MissAvSubtitleCue> cues) => [
        for (final cue in cues) [cue.startMs, cue.endMs, cue.text]
      ];

  static List<MissAvSubtitleCue>? _decodeCues(Object? value) {
    if (value is! List) return null;
    if (value.length > MissAvSubtitle.maxCues) return null;
    final cues = <MissAvSubtitleCue>[];
    for (final item in value) {
      if (item is! List || item.length != 3) return null;
      final start = item[0], end = item[1], text = item[2];
      if (start is! int ||
          end is! int ||
          text is! String ||
          start < 0 ||
          end <= start ||
          text.isEmpty ||
          text.length > MissAvSubtitle.maxCueTextLength) {
        return null;
      }
      cues.add(MissAvSubtitleCue(start, end, text));
    }
    return List.unmodifiable(cues);
  }
}

/// Small file cache under the app data directory.
///
/// Files are one JSON per video and bounded to avoid unbounded storage growth.
class MissAvSubtitleCache {
  MissAvSubtitleCache(this.directory);

  final String directory;

  static const maxFiles = 300;
  static const maxFileBytes = 4 * 1024 * 1024;

  /// Null while the app data directory is unavailable (early startup/tests).
  static MissAvSubtitleCache? forAppData() {
    try {
      return MissAvSubtitleCache('${App.dataPath}/subtitles');
    } catch (_) {
      return null;
    }
  }

  File _file(String key) =>
      File('$directory/${sha1.convert(utf8.encode(key))}.json');

  Future<MissAvSubtitleCacheRecord?> load(String key) async {
    try {
      final file = _file(key);
      if (!await file.exists()) return null;
      if (await file.length() > maxFileBytes) return null;
      return MissAvSubtitleCacheRecord.fromJson(
          jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String key, MissAvSubtitleCacheRecord record) async {
    final dir = Directory(directory);
    await dir.create(recursive: true);
    final file = _file(key);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await temp.rename(file.path);
    await _prune();
  }

  Future<void> delete(String key) async {
    try {
      final file = _file(key);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Cache cleanup is best-effort.
    }
  }

  Future<void> _prune() async {
    try {
      final files = <File>[];
      await for (final entity in Directory(directory).list()) {
        if (entity is File && entity.path.endsWith('.json')) {
          files.add(entity);
        }
      }
      if (files.length <= maxFiles) return;
      final stats = <(File, DateTime)>[];
      for (final file in files) {
        stats.add((file, (await file.stat()).modified));
      }
      stats.sort((a, b) => a.$2.compareTo(b.$2));
      for (var i = 0; i < stats.length - maxFiles; i++) {
        try {
          await stats[i].$1.delete();
        } catch (_) {}
      }
    } catch (_) {
      // Pruning is best-effort and must never fail a subtitle load/save.
    }
  }
}

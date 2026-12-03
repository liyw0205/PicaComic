import 'package:collection/collection.dart';

DateTime? parseFollowUpdateTime(String? value) {
  if (value == null) return null;
  final match = RegExp(
          r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:Z|[+-](\d{2}):?(\d{2}))$')
      .firstMatch(value);
  if (match == null) return null;
  final parts = [for (var i = 1; i <= 6; i++) int.parse(match[i]!)];
  final date =
      DateTime.utc(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]);
  if (date.year != parts[0] ||
      date.month != parts[1] ||
      date.day != parts[2] ||
      date.hour != parts[3] ||
      date.minute != parts[4] ||
      date.second != parts[5] ||
      (match[7] != null && int.parse(match[7]!) > 23) ||
      (match[8] != null && int.parse(match[8]!) > 59)) {
    return null;
  }
  return DateTime.tryParse(value)?.toUtc();
}

class FollowUpdateChapter {
  FollowUpdateChapter({
    required this.id,
    required this.title,
    required this.readerEpisode,
  }) {
    if (id.trim().isEmpty || readerEpisode < 1) {
      throw const FormatException('Invalid chapter identity or reader episode');
    }
  }

  final String id;
  final String title;
  final int readerEpisode;

  Map<String, Object> toJson() => {
        'id': id,
        'title': title,
        'readerEpisode': readerEpisode,
      };

  factory FollowUpdateChapter.fromJson(Map<String, dynamic> json) =>
      FollowUpdateChapter(
        id: json['id'] as String,
        title: json['title'] as String,
        readerEpisode: json['readerEpisode'] as int,
      );
}

class FollowUpdateSnapshot {
  FollowUpdateSnapshot({
    required this.sourceKey,
    required this.comicId,
    required this.title,
    required this.cover,
    List<FollowUpdateChapter>? chapters,
    DateTime? updatedAt,
    this.unavailableReason,
  })  : chapters = chapters == null ? null : List.unmodifiable(chapters),
        updatedAt = updatedAt?.toUtc() {
    if (sourceKey.trim().isEmpty || comicId.trim().isEmpty) {
      throw const FormatException('Missing comic identity');
    }
    final ids = <String>{};
    final episodes = <int>{};
    for (final chapter in this.chapters ?? <FollowUpdateChapter>[]) {
      if (!ids.add(chapter.id) || !episodes.add(chapter.readerEpisode)) {
        throw const FormatException(
            'Duplicate chapter identity or reader episode');
      }
    }
  }

  final String sourceKey;
  final String comicId;
  final String title;
  final String cover;

  /// Null means the source did not supply a complete chapter list.
  final List<FollowUpdateChapter>? chapters;
  final DateTime? updatedAt;
  final String? unavailableReason;

  ({String source, String id}) get key => (source: sourceKey, id: comicId);
  bool get canCheck => chapters != null || updatedAt != null;

  Map<String, Object?> toJson() => {
        'sourceKey': sourceKey,
        'comicId': comicId,
        'title': title,
        'cover': cover,
        'chapters': chapters?.map((chapter) => chapter.toJson()).toList(),
        'updatedAt': updatedAt?.toIso8601String(),
        'unavailableReason': unavailableReason,
      };

  factory FollowUpdateSnapshot.fromJson(Map<String, dynamic> json) {
    final time = json['updatedAt'] as String?;
    final parsed = parseFollowUpdateTime(time);
    if (time != null && parsed == null) {
      throw const FormatException('Invalid update timestamp');
    }
    return FollowUpdateSnapshot(
      sourceKey: json['sourceKey'] as String,
      comicId: json['comicId'] as String,
      title: json['title'] as String,
      cover: json['cover'] as String,
      chapters: (json['chapters'] as List?)
          ?.map((chapter) =>
              FollowUpdateChapter.fromJson(Map<String, dynamic>.from(chapter)))
          .toList(),
      updatedAt: parsed,
      unavailableReason: json['unavailableReason'] as String?,
    );
  }

  FollowUpdateDifference compareWith(FollowUpdateSnapshot? previous) {
    if (previous != null && previous.key != key) {
      throw const FormatException('Cannot compare different comics');
    }
    if (!canCheck || (previous?.chapters != null && chapters == null)) {
      return FollowUpdateDifference._(FollowUpdateChange.unavailable);
    }
    if (previous == null || !previous.canCheck) {
      return FollowUpdateDifference._(FollowUpdateChange.baseline);
    }
    final oldChapters = previous.chapters;
    final currentChapters = chapters;
    final added = <FollowUpdateChapter>[];
    final removed = <String>[];
    final renamed = <String>[];
    var reordered = false;
    if (oldChapters != null && currentChapters != null) {
      final old = {for (final chapter in oldChapters) chapter.id: chapter};
      final current = {
        for (final chapter in currentChapters) chapter.id: chapter
      };
      added.addAll(
          currentChapters.where((chapter) => !old.containsKey(chapter.id)));
      removed.addAll(old.keys.where((id) => !current.containsKey(id)));
      renamed.addAll(currentChapters
          .where((chapter) =>
              old.containsKey(chapter.id) &&
              old[chapter.id]!.title != chapter.title)
          .map((chapter) => chapter.id));
      // Compare common IDs so an insertion alone is not also a reorder.
      reordered = !const ListEquality<String>().equals(
          old.keys.where(current.containsKey).toList(),
          current.keys.where(old.containsKey).toList());
    }
    final timestampChanged = previous.updatedAt != null &&
        updatedAt != null &&
        previous.updatedAt != updatedAt;
    final metadataChanged = previous.title != title || previous.cover != cover;
    final informationChanged = removed.isNotEmpty ||
        renamed.isNotEmpty ||
        reordered ||
        timestampChanged ||
        metadataChanged;
    return FollowUpdateDifference._(
      added.isNotEmpty
          ? FollowUpdateChange.chaptersAdded
          : informationChanged
              ? FollowUpdateChange.informationChanged
              : FollowUpdateChange.unchanged,
      added: added,
      removed: removed,
      renamed: renamed,
      reordered: reordered,
      timestampChanged: timestampChanged,
      metadataChanged: metadataChanged,
    );
  }
}

enum FollowUpdateChange {
  unavailable,
  baseline,
  unchanged,
  chaptersAdded,
  informationChanged,
}

class FollowUpdateDifference {
  FollowUpdateDifference._(this.change,
      {List<FollowUpdateChapter> added = const [],
      List<String> removed = const [],
      List<String> renamed = const [],
      this.reordered = false,
      this.timestampChanged = false,
      this.metadataChanged = false})
      : added = List.unmodifiable(added),
        removed = List.unmodifiable(removed),
        renamed = List.unmodifiable(renamed);

  final FollowUpdateChange change;
  final List<FollowUpdateChapter> added;
  final List<String> removed;
  final List<String> renamed;
  final bool reordered;
  final bool timestampChanged;
  final bool metadataChanged;
}

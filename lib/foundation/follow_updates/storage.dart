part of '../local_favorites.dart';

class FollowUpdateScope {
  FollowUpdateScope._(
      this._owner, this._epoch, this.folder, Map<WorkKey, FavoriteItem> works)
      : works = Map.unmodifiable(works);

  final Object _owner;
  final int _epoch;
  final String folder;
  final Map<WorkKey, FavoriteItem> works;
}

class FollowUpdateRecord {
  FollowUpdateRecord._({
    required this.key,
    required this.baseline,
    required this.lastAttemptAt,
    required this.checkedAt,
    required this.problem,
    required this.unavailable,
    required this.notificationToken,
    required this.confirmedToken,
    required this.change,
    required Iterable<String> pendingChapterIds,
  }) : pendingChapterIds = List.unmodifiable(pendingChapterIds);

  final WorkKey key;
  final FollowUpdateSnapshot? baseline;
  final DateTime lastAttemptAt;
  final DateTime? checkedAt;
  final String? problem;
  final bool unavailable;
  final String? notificationToken;
  final String? confirmedToken;
  final FollowUpdateChange? change;
  final List<String> pendingChapterIds;

  bool get hasReminder =>
      notificationToken != null && notificationToken != confirmedToken;

  Map<String, Object?> toJson() => {
        'formatVersion': 1,
        'sourceKey': key.source,
        'comicId': key.id,
        'baseline': baseline?.toJson(),
        'lastAttemptAt': lastAttemptAt.toIso8601String(),
        'checkedAt': checkedAt?.toIso8601String(),
        'problem': problem,
        'unavailable': unavailable,
        'notificationToken': notificationToken,
        'confirmedToken': confirmedToken,
        'change': change?.name,
        'pendingChapterIds': pendingChapterIds,
      };

  factory FollowUpdateRecord.fromJson(Map<String, dynamic> json) {
    if (json['formatVersion'] != 1) {
      throw const FormatException('Unsupported follow-update record');
    }
    final key =
        (source: json['sourceKey'] as String, id: json['comicId'] as String);
    final rawBaseline = json['baseline'] as Map?;
    final baseline = rawBaseline == null
        ? null
        : FollowUpdateSnapshot.fromJson(Map<String, dynamic>.from(rawBaseline));
    final attempt = parseFollowUpdateTime(json['lastAttemptAt'] as String?);
    final checked = parseFollowUpdateTime(json['checkedAt'] as String?);
    final token = json['notificationToken'] as String?;
    final confirmed = json['confirmedToken'] as String?;
    final pending = List<String>.from(json['pendingChapterIds'] as List);
    final change = json['change'] == null
        ? null
        : FollowUpdateChange.values.byName(json['change'] as String);
    final problem = json['problem'] as String?;
    final unavailable = json['unavailable'] as bool;
    final hasReminder = token != null && token != confirmed;
    final chapterIds = baseline?.chapters?.map((chapter) => chapter.id).toSet();
    if (key.source.isEmpty ||
        key.id.isEmpty ||
        attempt == null ||
        (json['checkedAt'] != null && checked == null) ||
        (baseline != null && (baseline.key != key || !baseline.canCheck)) ||
        ((baseline == null) != (checked == null)) ||
        (baseline == null && problem == null) ||
        (problem != null && problem.trim().isEmpty) ||
        (unavailable && problem == null) ||
        (token != null && token.isEmpty) ||
        (confirmed != null && confirmed.isEmpty) ||
        (confirmed != null && token == null) ||
        (change != null && token == null) ||
        (token != null && baseline == null) ||
        (token != null &&
            change != FollowUpdateChange.chaptersAdded &&
            change != FollowUpdateChange.informationChanged) ||
        pending.toSet().length != pending.length ||
        (pending.isNotEmpty && !hasReminder) ||
        (hasReminder &&
            (change == FollowUpdateChange.chaptersAdded) !=
                pending.isNotEmpty) ||
        pending.any((id) => chapterIds?.contains(id) != true)) {
      throw const FormatException('Invalid follow-update record');
    }
    return FollowUpdateRecord._(
      key: key,
      baseline: baseline,
      lastAttemptAt: attempt,
      checkedAt: checked,
      problem: problem,
      unavailable: unavailable,
      notificationToken: token,
      confirmedToken: confirmed,
      change: change,
      pendingChapterIds: pending,
    );
  }
}

extension FavoriteFollowUpdates on LocalFavoritesManager {
  void Function() deferFollowUpdateNotifications() {
    _followNotificationDepth++;
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      _followNotificationDepth--;
      if (_followNotificationDepth == 0 && _followNotificationPending) {
        _followNotificationPending = false;
        followUpdatesVersion.value++;
      }
    };
  }

  void _notifyFollowUpdates() {
    if (_followNotificationDepth > 0) {
      _followNotificationPending = true;
    } else {
      followUpdatesVersion.value++;
    }
  }

  FollowUpdateScope followUpdateScope(String folder) {
    if (!_isOpen || !folderNames.contains(folder)) {
      throw StateError('Favorite folder is unavailable');
    }
    final works = <WorkKey, FavoriteItem>{};
    for (final item in getAllComics(folder)) {
      final key = favoriteWorkKey(item);
      if (key != null) works.putIfAbsent(key, () => item);
    }
    return FollowUpdateScope._(_followOwner, _followScopeEpoch, folder, works);
  }

  bool isFollowUpdateScopeCurrent(FollowUpdateScope scope) =>
      _isOpen &&
      identical(scope._owner, _followOwner) &&
      scope._epoch == _followScopeEpoch &&
      folderNames.contains(scope.folder);

  FollowUpdateRecord? followUpdateRecord(WorkKey key) {
    if (!_isOpen) return null;
    final rows = _db.select(
        'SELECT record FROM marks.follow_updates WHERE source = ? AND target = ?',
        [key.source, key.id]);
    if (rows.isEmpty) return null;
    final result = FollowUpdateRecord.fromJson(
        jsonDecode(rows.single['record'] as String) as Map<String, dynamic>);
    if (result.key != key) {
      throw const FormatException('Follow-update record identity mismatch');
    }
    return result;
  }

  Future<bool> applyFollowUpdateCheck(FollowUpdateScope scope, WorkKey key,
      {FollowUpdateSnapshot? snapshot,
      String? error,
      DateTime? attemptedAt,
      bool Function()? isCurrent}) {
    if ((snapshot == null) == (error == null) ||
        error?.trim().isEmpty == true ||
        (snapshot != null && snapshot.key != key) ||
        !scope.works.containsKey(key)) {
      throw ArgumentError('Check result does not match its favorite scope');
    }
    return DataMaintenance.run(() {
      if (!isFollowUpdateScopeCurrent(scope) || isCurrent?.call() == false) {
        return false;
      }
      final previous = followUpdateRecord(key);
      final now = (attemptedAt ?? DateTime.now()).toUtc();
      final difference = snapshot?.compareWith(previous?.baseline);
      final unavailable = difference?.change == FollowUpdateChange.unavailable;
      final succeeded = error == null && !unavailable;
      final reason = snapshot?.unavailableReason;
      var token = previous?.notificationToken;
      var change = previous?.change;
      var pending = previous?.pendingChapterIds ?? const <String>[];
      if (succeeded &&
          (difference!.change == FollowUpdateChange.chaptersAdded ||
              difference.change == FollowUpdateChange.informationChanged)) {
        final currentIds =
            snapshot!.chapters?.map((chapter) => chapter.id).toSet();
        pending = {
          if (previous?.hasReminder == true) ...pending,
          ...difference.added.map((chapter) => chapter.id),
        }.where((id) => currentIds?.contains(id) == true).toList();
        token = _newFollowUpdateToken();
        change = pending.isEmpty
            ? FollowUpdateChange.informationChanged
            : FollowUpdateChange.chaptersAdded;
      }
      final record = FollowUpdateRecord._(
        key: key,
        baseline: succeeded ? snapshot : previous?.baseline,
        lastAttemptAt: now,
        checkedAt: succeeded ? now : previous?.checkedAt,
        problem: error ??
            (unavailable
                ? (reason?.trim().isNotEmpty == true ? reason : '来源暂未提供完整的更新依据')
                : null),
        unavailable: unavailable,
        notificationToken: token,
        confirmedToken: previous?.confirmedToken,
        change: change,
        pendingChapterIds: pending,
      );
      _transaction(() => _writeFollowUpdateRecord(record));
      _notifyFollowUpdates();
      return true;
    }, operationName: 'follow-update-check');
  }

  Future<bool> confirmFollowUpdate(WorkKey key, String expectedToken) =>
      DataMaintenance.run(() {
        final previous = followUpdateRecord(key);
        if (previous == null ||
            !previous.hasReminder ||
            previous.notificationToken != expectedToken) {
          return false;
        }
        final confirmed = FollowUpdateRecord._(
          key: key,
          baseline: previous.baseline,
          lastAttemptAt: previous.lastAttemptAt,
          checkedAt: previous.checkedAt,
          problem: previous.problem,
          unavailable: previous.unavailable,
          notificationToken: previous.notificationToken,
          confirmedToken: expectedToken,
          change: previous.change,
          pendingChapterIds: const [],
        );
        _transaction(() => _writeFollowUpdateRecord(confirmed));
        _notifyFollowUpdates();
        return true;
      }, operationName: 'follow-update-confirm');

  void _writeFollowUpdateRecord(FollowUpdateRecord record) {
    _db.execute('''
      INSERT INTO marks.follow_updates (source, target, record) VALUES (?, ?, ?)
      ON CONFLICT(source, target) DO UPDATE SET record = excluded.record
    ''', [record.key.source, record.key.id, jsonEncode(record.toJson())]);
  }

  void _mergeFollowUpdateRecords(Database source) {
    if (source
        .select("SELECT 1 FROM sqlite_master WHERE type = 'table' "
            "AND name = 'follow_updates'")
        .isEmpty) {
      return;
    }
    for (final row in source.select('SELECT * FROM follow_updates')) {
      final record = FollowUpdateRecord.fromJson(
          jsonDecode(row['record'] as String) as Map<String, dynamic>);
      if (record.key.source != row['source'] ||
          record.key.id != row['target']) {
        throw const FormatException('Follow-update record identity mismatch');
      }
      // Restoring an older archive must not replace a local reminder or confirm it.
      _db.execute('INSERT OR IGNORE INTO marks.follow_updates VALUES (?, ?, ?)',
          [record.key.source, record.key.id, jsonEncode(record.toJson())]);
    }
  }

  static String _newFollowUpdateToken() {
    final random = math.Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }
}

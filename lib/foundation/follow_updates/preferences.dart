part of '../local_favorites.dart';

class FollowUpdatePreferences {
  const FollowUpdatePreferences(
      {this.folder,
      this.automatic = false,
      this.intervalHours = 24,
      this.lastAutomaticAt});

  final String? folder;
  final bool automatic;
  final int intervalHours;
  final DateTime? lastAutomaticAt;

  factory FollowUpdatePreferences._fromRow(Row row) {
    final folder = row['folder'] as String?;
    final enabled = row['enabled'];
    final hours = row['interval_hours'] as int;
    final time = row['last_auto_at'] as String?;
    final parsed = parseFollowUpdateTime(time);
    if ((folder != null && folder.isEmpty) ||
        (enabled != 0 && enabled != 1) ||
        (enabled == 1 && folder == null) ||
        hours < 1 ||
        hours > 168 ||
        (time != null && parsed == null)) {
      throw const FormatException('Invalid follow-update preferences');
    }
    return FollowUpdatePreferences(
        folder: folder,
        automatic: enabled == 1,
        intervalHours: hours,
        lastAutomaticAt: parsed);
  }
}

extension FavoriteFollowPreferences on LocalFavoritesManager {
  FollowUpdatePreferences get followUpdatePreferences {
    if (!_isOpen) return const FollowUpdatePreferences();
    final rows = _db.select('SELECT * FROM marks.follow_settings WHERE id = 1');
    return rows.isEmpty
        ? const FollowUpdatePreferences()
        : FollowUpdatePreferences._fromRow(rows.single);
  }

  Future<void> configureFollowUpdates(
          {required String? folder,
          required bool automatic,
          required int intervalHours}) =>
      DataMaintenance.run(() {
        if (!_isOpen || (folder != null && !folderNames.contains(folder))) {
          throw StateError('Favorite folder is unavailable');
        }
        if (intervalHours < 1 ||
            intervalHours > 168 ||
            (automatic && folder == null)) {
          throw ArgumentError('Invalid follow-update preferences');
        }
        final previous = followUpdatePreferences;
        _transaction(() => _writeFollowPreferences(FollowUpdatePreferences(
            folder: folder,
            automatic: automatic,
            intervalHours: intervalHours,
            lastAutomaticAt:
                folder == previous.folder ? previous.lastAutomaticAt : null)));
        if (folder != previous.folder) _followScopeEpoch++;
        _notifyFollowUpdates();
      }, operationName: 'follow-update-preferences');

  Future<String?> claimAutomaticFollowCheck(DateTime now) =>
      DataMaintenance.run(() {
        final prefs = followUpdatePreferences;
        final folder = prefs.folder;
        final last = prefs.lastAutomaticAt;
        final at = now.toUtc();
        if (!_isOpen ||
            !prefs.automatic ||
            folder == null ||
            !folderNames.contains(folder) ||
            (last != null &&
                at.difference(last) < Duration(hours: prefs.intervalHours))) {
          return null;
        }
        _transaction(() => _writeFollowPreferences(FollowUpdatePreferences(
            folder: folder,
            automatic: true,
            intervalHours: prefs.intervalHours,
            lastAutomaticAt: at)));
        _notifyFollowUpdates();
        return folder;
      }, operationName: 'follow-update-auto-claim');

  void _writeFollowPreferences(FollowUpdatePreferences prefs) => _db.execute('''
    INSERT INTO marks.follow_settings VALUES (1, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET folder = excluded.folder,
      enabled = excluded.enabled, interval_hours = excluded.interval_hours,
      last_auto_at = excluded.last_auto_at
  ''', [
        prefs.folder,
        prefs.automatic ? 1 : 0,
        prefs.intervalHours,
        prefs.lastAutomaticAt?.toIso8601String()
      ]);

  void _removeFollowFolder(String folder) => _db.execute('''
    UPDATE marks.follow_settings SET folder = NULL, enabled = 0,
      last_auto_at = NULL WHERE folder = ?
  ''', [folder]);

  void _renameFollowFolder(String before, String after) => _db.execute(
      'UPDATE marks.follow_settings SET folder = ? WHERE folder = ?',
      [after, before]);

  void _mergeFollowPreferences(Database source) {
    if (source
        .select("SELECT 1 FROM sqlite_master WHERE type = 'table' "
            "AND name = 'follow_settings'")
        .isEmpty) {
      return;
    }
    final rows = source.select('SELECT * FROM follow_settings');
    if (rows.length > 1 || (rows.isNotEmpty && rows.single['id'] != 1)) {
      throw const FormatException('Invalid follow-update preferences');
    }
    if (rows.isEmpty) return;
    final prefs = FollowUpdatePreferences._fromRow(rows.single);
    if (_db
        .select('SELECT 1 FROM marks.follow_settings WHERE id = 1')
        .isNotEmpty) {
      return;
    }
    // Importing an archive must not enable automatic network requests.
    _writeFollowPreferences(FollowUpdatePreferences(
        folder: prefs.folder, intervalHours: prefs.intervalHours));
  }
}

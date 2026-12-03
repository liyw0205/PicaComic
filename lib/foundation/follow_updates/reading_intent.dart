import '../local_favorites.dart';

class FollowUpdateReadingIntent {
  FollowUpdateReadingIntent({
    required this.store,
    required this.scope,
    required this.key,
    required this.token,
    required Iterable<String> chapterIds,
  }) : chapterIds = Set.unmodifiable(chapterIds);

  final LocalFavoritesManager store;
  final FollowUpdateScope scope;
  final WorkKey key;
  final String token;
  final Set<String> chapterIds;

  bool isPending(String chapterId) {
    if (!chapterIds.contains(chapterId) ||
        !store.isFollowUpdateScopeCurrent(scope)) {
      return false;
    }
    final record = store.followUpdateRecord(key);
    return record?.hasReminder == true &&
        record?.notificationToken == token &&
        record!.pendingChapterIds.contains(chapterId);
  }

  Future<bool> confirm(String chapterId, {required bool Function() isCurrent}) {
    if (!chapterIds.contains(chapterId) || !isCurrent()) {
      return Future.value(false);
    }
    return store.confirmFollowUpdateChapter(key, token, chapterId,
        scope: scope, isCurrent: isCurrent);
  }
}

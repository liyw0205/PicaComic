import '../../comic_source/comic_source.dart';
import '../../foundation/follow_updates/reading_intent.dart';
import '../../foundation/follow_updates/snapshot.dart';
import '../../foundation/follow_updates/source_loader.dart';
import '../../foundation/history.dart';
import '../../foundation/data_maintenance.dart';
import '../../foundation/local_favorites.dart';
import '../../network/network_logging.dart';
import '../../network/res.dart';
import 'comic_reading_page.dart';

class FollowUpdateReadSession {
  const FollowUpdateReadSession(this.data, this.episode, this.item, this.type);

  final ReadingData data;
  final int episode;
  final FavoriteItem item;
  final HistoryType type;

  Future<bool> prepareHistory({bool Function()? isCurrent}) =>
      DataMaintenance.run(() async {
        if (isCurrent?.call() == false) return false;
        final previous = HistoryManager().findSync(data.id);
        if (previous != null) {
          if (previous.type != type) {
            throw StateError('同 ID 的其他来源历史已存在，无法保存本次阅读位置');
          }
          return true;
        }
        await HistoryManager().addHistory(History(type, DateTime.now(),
            data.title, item.author, item.coverPath, 0, 0, data.id));
        return true;
      }, operationName: 'follow-update-reading-history');
}

class FollowUpdateReader {
  FollowUpdateReader({
    Future<Res<FollowUpdateSnapshot>> Function(WorkKey)? load,
    ComicSource? Function(String)? findSource,
  })  : load = load ??
            ((key) => FollowUpdateSourceLoader().load(key.source, key.id)),
        findSource = findSource ?? ComicSource.find;

  final Future<Res<FollowUpdateSnapshot>> Function(WorkKey) load;
  final ComicSource? Function(String) findSource;

  Future<Res<FollowUpdateReadSession>> prepare({
    required LocalFavoritesManager store,
    required FollowUpdateScope scope,
    required WorkKey key,
    required String token,
    required String chapterId,
    required bool Function() isCurrent,
  }) async {
    bool valid() {
      if (!isCurrent() || !store.isFollowUpdateScopeCurrent(scope)) {
        return false;
      }
      final record = store.followUpdateRecord(key);
      return scope.works.containsKey(key) &&
          record?.hasReminder == true &&
          record?.notificationToken == token &&
          record!.pendingChapterIds.contains(chapterId);
    }

    try {
      if (!valid()) return const Res.error('提醒已变化，请重新选择新增章节');
      final result = await load(key);
      if (!valid()) return const Res.error('提醒已变化，请重新选择新增章节');
      if (result.error) return Res.fromErrorRes(result);
      final snapshot = result.data;
      final chapters = snapshot.chapters;
      if (snapshot.key != key || chapters == null || chapters.isEmpty) {
        return const Res.error('来源未提供完整章节，原提醒已保留');
      }
      final chapter =
          chapters.where((chapter) => chapter.id == chapterId).firstOrNull;
      if (chapter == null) {
        return const Res.error('新增章节已不存在，请重新检查');
      }
      final ordered = chapters.toList()
        ..sort((a, b) => a.readerEpisode.compareTo(b.readerEpisode));
      if (ordered.indexed.any((e) => e.$2.readerEpisode != e.$1 + 1)) {
        return const Res.error('章节顺序不完整，原提醒已保留');
      }
      final eps = {for (final chapter in ordered) chapter.id: chapter.title};
      final ReadingData data;
      final HistoryType type;
      switch (key.source) {
        case 'picacg':
          data = PicacgReadingData.fromChapters(snapshot.title, key.id, eps);
          type = HistoryType.picacg;
        case 'jm':
          data = JmReadingData(
              snapshot.title, key.id, eps.keys.toList(), eps.values.toList());
          type = HistoryType.jmComic;
        case 'htmanga':
          data = HtReadingData(snapshot.title, key.id, Map.unmodifiable(eps));
          type = HistoryType.htmanga;
        default:
          final source = findSource(key.source);
          if (source == null ||
              source.key != key.source ||
              source.loadComicPages == null) {
            return const Res.error('来源不可用或不支持阅读');
          }
          data = CustomReadingData(
              key.id, snapshot.title, source, Map.unmodifiable(eps));
          type = HistoryType(source.intKey);
      }
      // Legacy downloads are indexed by position, not stable chapter identity.
      data.useDownloadedChapters = false;
      final record = store.followUpdateRecord(key)!;
      data.followUpdateIntent = FollowUpdateReadingIntent(
          store: store,
          scope: scope,
          key: key,
          token: token,
          chapterIds: record.pendingChapterIds);
      return Res(FollowUpdateReadSession(
          data, chapter.readerEpisode, scope.works[key]!, type));
    } catch (error) {
      return Res.error('准备章节失败：${safeNetworkError(error)}');
    }
  }
}

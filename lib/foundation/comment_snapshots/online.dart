import '../../comic_source/comic_source.dart';
import '../../network/eh_network/eh_main_network.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/nhentai_network/nhentai_main_network.dart';
import '../../network/picacg_network/methods.dart';
import '../../network/res.dart';
import 'adapters.dart';
import 'models.dart';

typedef CommentSnapshotRefresh = Future<Res<CommentSnapshotPage>> Function();

CommentSnapshotRefresh? commentSnapshotRefresher(CommentSnapshotScope scope) {
  final source = ComicSource.find(scope.source);
  if (source == null) return null;
  final chapter = scope.kind == CommentSnapshotKind.chapter;
  if (source.isBuiltIn) {
    if (scope.source == 'jm' &&
        (scope.subId != null || scope.replyId != null)) {
      return null;
    }
    if (scope.source != 'jm' && chapter) return null;
    if (scope.source == 'ehentai' || scope.source == 'nhentai') {
      if (scope.subId != null || scope.replyId != null) return null;
    }
    if (scope.source == 'ehentai') {
      final uri = Uri.tryParse(scope.comicId);
      if (uri == null ||
          uri.scheme != 'https' ||
          !{'e-hentai.org', 'exhentai.org'}.contains(uri.host) ||
          !RegExp(r'^/g/\d+/[^/]+/?$').hasMatch(uri.path)) return null;
    }
    if (!{'picacg', 'jm', 'ehentai', 'nhentai'}.contains(scope.source))
      return null;
  } else if (chapter
      ? source.chapterCommentsLoader == null
      : source.commentsLoader == null) {
    return null;
  }
  return () async {
    if (!identical(ComicSource.find(scope.source), source)) {
      return const Res.error('评论来源已变化，请重新打开');
    }
    final result = await _load(scope, source);
    return identical(ComicSource.find(scope.source), source)
        ? result
        : const Res.error('评论来源已变化，请重新打开');
  };
}

Future<Res<CommentSnapshotPage>> _load(
    CommentSnapshotScope scope, ComicSource source) async {
  if (!source.isBuiltIn) {
    final result = scope.kind == CommentSnapshotKind.chapter
        ? await source.chapterCommentsLoader!(
            scope.comicId, scope.chapterId!, 1, scope.replyId)
        : await source.commentsLoader!(
            scope.comicId, scope.subId, 1, scope.replyId);
    if (result.error) return Res.error(result.errorMessageWithoutNull);
    return Res(CommentSnapshotPage(1, result.data.map(savedCustomComment),
        maxPage: result.subData));
  }
  switch (scope.source) {
    case 'picacg':
      final replyId = scope.replyId;
      if (replyId != null) {
        final result = await PicacgNetwork().getReply(replyId);
        if (result.loaded != 1) return const Res.error('加载评论失败');
        return Res(CommentSnapshotPage(
            1, result.comments.map(savedPicacgComment),
            maxPage: result.total));
      }
      final result = await PicacgNetwork()
          .getCommends(scope.comicId, type: scope.subId ?? 'comics');
      if (result.loaded != 1) return const Res.error('加载评论失败');
      return Res(CommentSnapshotPage(1, result.comments.map(savedPicacgComment),
          maxPage: result.pages));
    case 'jm':
      final result = await JmNetwork().getComment(
          scope.chapterId ?? scope.comicId,
          1,
          scope.kind == CommentSnapshotKind.chapter ? 'all' : 'manhua');
      if (result.error) return Res.error(result.errorMessageWithoutNull);
      final total = result.subData is int ? result.subData as int : null;
      return Res(CommentSnapshotPage(1, result.data.map(savedJmComment),
          endReached: result.data.isEmpty ||
              total != null && total >= 0 && result.data.length >= total));
    case 'ehentai':
      final result = await EhNetwork().getComments(scope.comicId);
      if (result.error) return Res.error(result.errorMessageWithoutNull);
      return Res(
          CommentSnapshotPage(1, result.data.map(savedEhComment), maxPage: 1));
    case 'nhentai':
      final result = await NhentaiNetwork().getComments(scope.comicId);
      if (result.error) return Res.error(result.errorMessageWithoutNull);
      return Res(CommentSnapshotPage(1, result.data.map(savedNhentaiComment),
          maxPage: 1));
    default:
      return const Res.error('来源不支持评论');
  }
}

import '../../comic_source/comic_source.dart' as custom;
import '../../network/eh_network/eh_models.dart' as eh;
import '../../network/jm_network/jm_models.dart' as jm;
import '../../network/nhentai_network/models.dart' as nh;
import '../../network/picacg_network/models.dart' as pica;
import 'models.dart';

SavedComment savedCustomComment(custom.Comment comment) => SavedComment(
      content: comment.content,
      userName: comment.userName,
      id: comment.id,
      avatar: comment.avatar,
      time: comment.time,
      replyCount: comment.replyCount,
    );

SavedComment savedPicacgComment(pica.Comment comment) => SavedComment(
      content: comment.text,
      userName: comment.name,
      id: comment.id,
      avatar: comment.avatarUrl,
      time: comment.time,
      replyCount: comment.reply,
      likes: comment.likes,
      isLiked: comment.isLiked,
      level: comment.level,
      frame: comment.frame,
      slogan: comment.slogan,
    );

SavedComment savedJmComment(jm.Comment comment) => _savedJmComment(comment, 0);

SavedComment _savedJmComment(jm.Comment comment, int depth) {
  if (depth > 16) {
    throw const FormatException('Saved JM replies exceed nesting limit');
  }
  return SavedComment(
    content: comment.content,
    userName: comment.name,
    id: comment.id,
    avatar: comment.avatar,
    time: comment.time,
    // JM supplies loaded replies, not a reliable total reply count.
    replies: comment.reply.map((reply) => _savedJmComment(reply, depth + 1)),
  );
}

SavedComment savedEhComment(eh.Comment comment) => SavedComment(
      content: comment.content,
      userName: comment.name,
      id: comment.id,
      time: comment.time,
      score: comment.score,
      voteUp: comment.voteUP,
    );

SavedComment savedNhentaiComment(nh.NhentaiComment comment) => SavedComment(
      content: comment.content,
      userName: comment.userName,
      avatar: comment.avatar,
      time:
          DateTime.fromMillisecondsSinceEpoch(comment.date * 1000, isUtc: true)
              .toIso8601String(),
    );

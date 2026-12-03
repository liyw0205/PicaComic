import 'dart:convert';

enum CommentSnapshotKind { comic, chapter }

class CommentSnapshotScope {
  CommentSnapshotScope.comic(this.source, this.comicId,
      {this.subId, this.replyId})
      : kind = CommentSnapshotKind.comic,
        chapterId = null {
    _validate();
  }

  CommentSnapshotScope.chapter(this.source, this.comicId, String chapter,
      {this.replyId})
      : kind = CommentSnapshotKind.chapter,
        chapterId = chapter,
        subId = null {
    _validate();
  }

  final String source, comicId;
  final CommentSnapshotKind kind;
  final String? subId, chapterId, replyId;

  void _validate() {
    _identity(source);
    _identity(comicId);
    if (subId != null) _text(subId, 4096);
    if (chapterId != null) _identity(chapterId!);
    if (replyId != null) _identity(replyId!);
  }

  String get key =>
      jsonEncode([1, source, comicId, kind.name, subId, chapterId, replyId]);

  factory CommentSnapshotScope.fromKey(String key) {
    final value = jsonDecode(key);
    if (value is! List ||
        value.length != 7 ||
        value[0] != 1 ||
        value[1] is! String ||
        value[2] is! String ||
        value[4] != null && value[4] is! String ||
        value[5] != null && value[5] is! String ||
        value[6] != null && value[6] is! String) {
      throw const FormatException('Invalid comment snapshot scope');
    }
    if (value[3] == 'comic' && value[5] == null) {
      return CommentSnapshotScope.comic(value[1], value[2],
          subId: value[4], replyId: value[6]);
    }
    if (value[3] == 'chapter' && value[4] == null && value[5] is String) {
      return CommentSnapshotScope.chapter(value[1], value[2], value[5],
          replyId: value[6]);
    }
    throw const FormatException('Invalid comment snapshot kind');
  }

  CommentSnapshotScope reply(String id) => kind == CommentSnapshotKind.chapter
      ? CommentSnapshotScope.chapter(source, comicId, chapterId!, replyId: id)
      : CommentSnapshotScope.comic(source, comicId, subId: subId, replyId: id);

  @override
  bool operator ==(Object other) =>
      other is CommentSnapshotScope && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

class SavedComment {
  SavedComment({
    required this.content,
    this.userName = '',
    this.id,
    this.avatar,
    this.time,
    this.replyCount,
    this.score,
    this.likes,
    this.isLiked,
    this.voteUp,
    this.level,
    this.frame,
    this.slogan,
    Iterable<SavedComment> replies = const [],
  }) : replies = List.unmodifiable(replies);

  final String content, userName;
  final String? id, avatar, time, frame, slogan;
  final int? replyCount, score, likes, level;
  final bool? isLiked, voteUp;
  final List<SavedComment> replies;

  Map<String, Object?> toJson() => _encode(_CommentBudget(), 0);

  Map<String, Object?> _encode(_CommentBudget budget, int depth) {
    budget.take(depth);
    _text(content, 100000);
    _text(userName, 4096);
    for (final value in [id, avatar, time, frame, slogan]) {
      if (value != null) _text(value, 4096);
    }
    for (final value in [replyCount, likes, level]) {
      if (value != null && value < 0) {
        throw const FormatException('Invalid saved comment count');
      }
    }
    return {
      'content': content,
      'userName': userName,
      if (id != null) 'id': id,
      if (avatar != null) 'avatar': avatar,
      if (time != null) 'time': time,
      if (replyCount != null) 'replyCount': replyCount,
      if (score != null) 'score': score,
      if (likes != null) 'likes': likes,
      if (isLiked != null) 'isLiked': isLiked,
      if (voteUp != null) 'voteUp': voteUp,
      if (level != null) 'level': level,
      if (frame != null) 'frame': frame,
      if (slogan != null) 'slogan': slogan,
      if (replies.isNotEmpty)
        'replies': [
          for (final reply in replies) reply._encode(budget, depth + 1)
        ]
    };
  }

  factory SavedComment.fromJson(Object? value) =>
      SavedComment._decode(value, _CommentBudget(), 0);

  static SavedComment _decode(Object? value, _CommentBudget budget, int depth) {
    budget.take(depth);
    if (value is! Map ||
        value.keys.any((key) => !const {
              'content',
              'userName',
              'id',
              'avatar',
              'time',
              'replyCount',
              'score',
              'likes',
              'isLiked',
              'voteUp',
              'level',
              'frame',
              'slogan',
              'replies'
            }.contains(key))) {
      throw const FormatException('Invalid saved comment fields');
    }
    _text(value['content'], 100000);
    _text(value['userName'], 4096);
    for (final key in ['id', 'avatar', 'time', 'frame', 'slogan']) {
      if (value[key] != null) _text(value[key], 4096);
    }
    for (final key in ['replyCount', 'score', 'likes', 'level']) {
      if (value[key] != null &&
          (value[key] is! int || key != 'score' && value[key] < 0)) {
        throw const FormatException('Invalid saved comment number');
      }
    }
    for (final key in ['isLiked', 'voteUp']) {
      if (value[key] != null && value[key] is! bool) {
        throw const FormatException('Invalid saved comment flag');
      }
    }
    final replies = value['replies'] ?? const [];
    if (replies is! List) {
      throw const FormatException('Invalid saved comment replies');
    }
    return SavedComment(
      content: value['content'],
      userName: value['userName'],
      id: value['id'],
      avatar: value['avatar'],
      time: value['time'],
      replyCount: value['replyCount'],
      score: value['score'],
      likes: value['likes'],
      isLiked: value['isLiked'],
      voteUp: value['voteUp'],
      level: value['level'],
      frame: value['frame'],
      slogan: value['slogan'],
      replies: [for (final reply in replies) _decode(reply, budget, depth + 1)],
    );
  }
}

class CommentSnapshotPage {
  CommentSnapshotPage(this.page, Iterable<SavedComment> comments,
      {this.maxPage, this.endReached = false})
      : comments = List.unmodifiable(comments) {
    if (page < 1 ||
        maxPage != null && maxPage! < 0 ||
        maxPage == 0 && this.comments.isNotEmpty ||
        maxPage != null &&
            page > maxPage! &&
            !(page == 1 && maxPage == 0 && this.comments.isEmpty) ||
        endReached && maxPage != null && maxPage! > page) {
      throw const FormatException('Invalid comment snapshot pagination');
    }
  }

  static const maxEncodedBytes = 4 * 1024 * 1024;
  final int page;
  final int? maxPage;
  final bool endReached;
  final List<SavedComment> comments;
  bool get isTerminal =>
      endReached ||
      maxPage != null && page >= maxPage! ||
      maxPage == null && comments.isEmpty;

  Map<String, Object?> toJson() {
    final budget = _CommentBudget();
    return {
      'version': 1,
      'page': page,
      'maxPage': maxPage,
      'endReached': endReached,
      'comments': [for (final comment in comments) comment._encode(budget, 0)]
    };
  }

  String encode() {
    final value = jsonEncode(toJson());
    if (utf8.encode(value).length > maxEncodedBytes) {
      throw const FormatException('Comment snapshot page exceeds size limit');
    }
    return value;
  }

  factory CommentSnapshotPage.decode(String input) {
    if (utf8.encode(input).length > maxEncodedBytes) {
      throw const FormatException('Comment snapshot page exceeds size limit');
    }
    final value = jsonDecode(input);
    if (value is! Map ||
        value.keys.any((key) => !const {
              'version',
              'page',
              'maxPage',
              'endReached',
              'comments'
            }.contains(key)) ||
        value['version'] != 1 ||
        value['page'] is! int ||
        value['maxPage'] != null && value['maxPage'] is! int ||
        value['endReached'] is! bool ||
        value['comments'] is! List) {
      throw const FormatException('Invalid comment snapshot page');
    }
    final budget = _CommentBudget();
    return CommentSnapshotPage(
        value['page'],
        [
          for (final comment in value['comments'])
            SavedComment._decode(comment, budget, 0)
        ],
        maxPage: value['maxPage'],
        endReached: value['endReached']);
  }
}

class CommentSnapshot {
  const CommentSnapshot({
    required this.scope,
    required this.version,
    required this.title,
    required this.sourceName,
    required this.savedAt,
    required this.locked,
    required this.savedPageCount,
    required this.firstSavedPage,
    required this.lastSavedPage,
    this.chapterTitle,
    this.maxPage,
    this.terminalPage,
  });
  final CommentSnapshotScope scope;
  final String version, title, sourceName;
  final String? chapterTitle;
  final DateTime savedAt;
  final bool locked;
  final int savedPageCount;
  final int? firstSavedPage, lastSavedPage, maxPage, terminalPage;

  bool get isComplete {
    final expected = maxPage == 0 ? 1 : maxPage ?? terminalPage;
    return expected != null &&
        firstSavedPage == 1 &&
        lastSavedPage == expected &&
        savedPageCount == expected;
  }
}

class _CommentBudget {
  int remaining = 10000;
  void take(int depth) {
    if (depth > 16 || --remaining < 0) {
      throw const FormatException('Too many or deeply nested saved comments');
    }
  }
}

void _identity(String value) {
  _text(value, 4096);
  if (value.trim().isEmpty) {
    throw const FormatException('Empty comment snapshot identity');
  }
}

void _text(Object? value, int limit) {
  if (value is! String || value.length > limit) {
    throw const FormatException('Invalid comment snapshot text');
  }
}

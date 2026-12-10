import "package:pica_comic/foundation/history.dart";
import "package:pica_comic/network/base_comic.dart";

const defaultAvatarUrl = "DEFAULT AVATAR URL";

class Profile {
  String id;
  String title;
  String email;
  String name;
  int level;
  int exp;
  String avatarUrl;
  String? frameUrl;
  bool? isPunched;
  String? slogan;

  Profile(this.id, this.avatarUrl, this.email, this.exp, this.level, this.name,
      this.title, this.isPunched, this.slogan, this.frameUrl);

  Map<String, dynamic> toJson() => {
        "id": id,
        "title": title,
        "email": email,
        "name": name,
        "level": level,
        "exp": exp,
        "avatarUrl": avatarUrl,
        "frameUrl": frameUrl,
        "isPunched": isPunched,
        "slogan": slogan
      };

  Profile.fromJson(Map<String, dynamic> json)
      : id = json["id"],
        title = json["title"],
        email = json["email"],
        name = json["name"],
        level = json["level"],
        exp = json["exp"],
        avatarUrl = json["avatarUrl"],
        frameUrl = json["frameUrl"],
        isPunched = json["isPunched"],
        slogan = json["slogan"];
}

class CategoryItem {
  String title;
  String path;
  CategoryItem(this.title, this.path);
}

class InitData {
  String imageServer;
  String fileServer;
  var categories = <CategoryItem>[];
  InitData(this.imageServer, this.fileServer);
}

class ComicItemBrief extends BaseComic {
  @override
  String title;
  String author;
  int likes;
  String path;
  @override
  String id;
  @override
  List<String> tags;
  int? pages;

  ComicItemBrief(
      this.title, this.author, this.likes, this.path, this.id, this.tags,
      {this.pages});

  @override
  String get cover => path;

  @override
  String get description => "$likes pages";

  @override
  String get subTitle => author;
}

class PicaEpisode {
  const PicaEpisode(this.id, this.title, this.order);

  final String? id;
  final String title;
  final int? order;

  factory PicaEpisode.fromJson(Map<String, dynamic> json) {
    final id = json['_id'];
    final rawOrder = json['order'];
    final order = rawOrder is int
        ? rawOrder
        : rawOrder is String
            ? int.tryParse(rawOrder)
            : null;
    return PicaEpisode(
      id is String && id.trim().isNotEmpty ? id : null,
      json['title'] as String,
      order != null && order > 0 ? order : null,
    );
  }
}

List<String>? picacgChapterIds(List<PicaEpisode> episodes) {
  final ids = <String>{};
  if (episodes.isEmpty ||
      episodes.indexed.any((entry) =>
          entry.$2.id == null ||
          entry.$2.id!.trim().isEmpty ||
          entry.$2.order != entry.$1 + 1 ||
          !ids.add(entry.$2.id!))) {
    return null;
  }
  return List.unmodifiable(episodes.map((episode) => episode.id!));
}

class ComicItem with HistoryMixin {
  String id;
  Profile creator;
  @override
  String title;
  String description;
  String thumbUrl;
  String author;
  String chineseTeam;
  List<String> categories;
  List<String> tags;
  int likes;
  int comments;
  bool isLiked;
  bool isFavourite;
  int epsCount;
  int pagesCount;
  String time;
  List<String> eps;
  List<String>? chapterIds;
  List<ComicItemBrief> recommendation;
  ComicItem(
      this.creator,
      this.title,
      this.description,
      this.thumbUrl,
      this.author,
      this.chineseTeam,
      this.categories,
      this.tags,
      this.likes,
      this.comments,
      this.isFavourite,
      this.isLiked,
      this.epsCount,
      this.id,
      this.pagesCount,
      this.time,
      this.eps,
      this.recommendation,
      {this.chapterIds});

  List<String>? chapterIdsFor(List<String> chapters) {
    final ids = chapterIds;
    if (ids == null ||
        ids.length != chapters.length ||
        eps.length != chapters.length ||
        ids.any((id) => id.trim().isEmpty) ||
        ids.toSet().length != ids.length ||
        eps.indexed.any((entry) => entry.$2 != chapters[entry.$1])) {
      return null;
    }
    return List.unmodifiable(ids);
  }

  ComicItemBrief toBrief() {
    return ComicItemBrief(title, author, likes, thumbUrl, id, []);
  }

  Map<String, dynamic> toJson() => {
        "creator": creator.toJson(),
        "id": id,
        "title": title,
        "description": description,
        "thumbUrl": thumbUrl,
        "author": author,
        "chineseTeam": chineseTeam,
        "categories": categories,
        "tags": tags,
        "likes": likes,
        "comments": comments,
        "isLiked": isLiked,
        "isFavourite": isFavourite,
        "epsCount": epsCount,
        "time": time,
        "pagesCount": pagesCount,
        "eps": eps,
        if (chapterIds != null) "chapterIds": chapterIds,
      };

  ComicItem.fromJson(Map<String, dynamic> json)
      : creator = Profile.fromJson(json["creator"]),
        id = json["id"],
        title = json["title"],
        description = json["description"],
        thumbUrl = json["thumbUrl"],
        author = json["author"],
        chineseTeam = json["chineseTeam"],
        categories = json["categories"].cast<String>(),
        tags = json["tags"].cast<String>(),
        likes = json["likes"],
        comments = json["comments"],
        isLiked = json["isLiked"],
        isFavourite = json["isFavourite"],
        epsCount = json["epsCount"],
        time = json["time"],
        pagesCount = json["pagesCount"],
        eps = List<String>.from(json["eps"] ?? const []),
        chapterIds = json["chapterIds"] == null
            ? null
            : List<String>.from(json["chapterIds"]),
        recommendation = [];

  @override
  String get cover => thumbUrl;

  @override
  HistoryType get historyType => HistoryType.picacg;

  @override
  String get subTitle => author;

  @override
  String get target => id;
}

class Comment {
  String name;
  String avatarUrl;
  String userId;
  int level;
  String text;
  int reply;
  String id;
  bool isLiked;
  int likes;
  String? frame;
  String? slogan;
  String time;

  @override
  String toString() => "$name:$text";

  Comment(
      this.name,
      this.avatarUrl,
      this.userId,
      this.level,
      this.text,
      this.reply,
      this.id,
      this.isLiked,
      this.likes,
      this.frame,
      this.slogan,
      this.time);
}

class Comments {
  List<Comment> comments;
  String id;
  int pages;
  int loaded;

  Comments(this.comments, this.id, this.pages, this.loaded);
}

class Favorites {
  List<ComicItemBrief> comics;
  int pages;
  int loaded;

  Favorites(this.comics, this.pages, this.loaded);
}

class SearchResult {
  String keyWord;
  String sort;
  int pages;
  int loaded;
  List<ComicItemBrief> comics;
  SearchResult(this.keyWord, this.sort, this.comics, this.pages, this.loaded);
}

class Reply {
  String id;
  int loaded;
  int total;
  List<Comment> comments;
  Reply(this.id, this.loaded, this.total, this.comments);
}

class LeaveMessageItem {
  const LeaveMessageItem(this.comment, this.floor);

  final Comment comment;
  final int? floor;
}

class LeaveMessages {
  const LeaveMessages({
    required this.page,
    required this.pages,
    required this.total,
    required this.limit,
    required this.items,
  });

  final int page;
  final int pages;
  final int total;
  final int limit;
  final List<LeaveMessageItem> items;

  factory LeaveMessages.fromJson(Map<String, dynamic> json, int requestedPage) {
    Map<String, dynamic> asMap(dynamic value) {
      if (value is Map<String, dynamic>) return value;
      if (value is Map) return value.cast<String, dynamic>();
      throw const FormatException('Invalid leave message response');
    }

    int readInt(dynamic value, {required int minimum}) {
      final parsed = value is int ? value : int.tryParse('$value');
      if (parsed == null || parsed < minimum) {
        throw const FormatException('Invalid leave message pagination');
      }
      return parsed;
    }

    final data = asMap(json['data']);
    final comments = asMap(data['comments']);
    final pages = readInt(comments['pages'], minimum: 0);
    final total = readInt(comments['total'], minimum: 0);
    final limit = readInt(comments['limit'], minimum: 1);
    final docs = comments['docs'];
    final topComments = data['topComments'] ?? const [];
    if (docs is! List || topComments is! List || requestedPage < 1) {
      throw const FormatException('Invalid leave message response');
    }

    Comment parseComment(dynamic value) {
      final doc = asMap(value);
      final userValue = doc['_user'];
      final user = userValue == null ? null : asMap(userValue);
      final avatar = user?['avatar'];
      var avatarUrl = defaultAvatarUrl;
      if (avatar is Map) {
        final fileServer = avatar['fileServer'];
        final path = avatar['path'];
        if (fileServer is String && path is String) {
          avatarUrl = '$fileServer/static/$path';
        }
      }
      final id = doc['_id'];
      final content = doc['content'];
      final createdAt = doc['created_at'];
      if (id is! String ||
          id.trim().isEmpty ||
          content is! String ||
          createdAt is! String) {
        throw const FormatException('Invalid leave message item');
      }
      final replyCount = doc['commentsCount'];
      final likes = doc['likesCount'];
      final level = user?['level'];
      final frame = user?['character'];
      final slogan = user?['slogan'];
      return Comment(
        user?['name'] is String ? user!['name'] as String : 'Unknown',
        avatarUrl,
        user?['_id'] is String ? user!['_id'] as String : '',
        level is int ? level : 1,
        content,
        replyCount is int ? replyCount : 0,
        id,
        doc['isLiked'] == true,
        likes is int ? likes : 0,
        frame is String ? frame : null,
        slogan is String ? slogan : null,
        createdAt,
      );
    }

    final items = <LeaveMessageItem>[];
    final seen = <String>{};
    if (requestedPage == 1) {
      for (final value in topComments) {
        final comment = parseComment(value);
        if (seen.add(comment.id)) {
          items.add(LeaveMessageItem(comment, null));
        }
      }
    }
    for (var index = 0; index < docs.length; index++) {
      final comment = parseComment(docs[index]);
      final floor = total - ((requestedPage - 1) * limit + index);
      if (seen.add(comment.id)) {
        items.add(LeaveMessageItem(comment, floor));
      }
    }
    return LeaveMessages(
      page: requestedPage,
      pages: pages,
      total: total,
      limit: limit,
      items: List.unmodifiable(items),
    );
  }
}

class PicacgUserComment {
  const PicacgUserComment({
    required this.id,
    required this.content,
    required this.comicId,
    required this.comicTitle,
    required this.time,
    required this.likes,
    required this.replies,
    required this.isLiked,
  });

  final String id;
  final String content;
  final String comicId;
  final String comicTitle;
  final String time;
  final int likes;
  final int replies;
  final bool isLiked;

  factory PicacgUserComment.fromJson(dynamic value) {
    Map<String, dynamic> asMap(dynamic value) {
      if (value is Map<String, dynamic>) return value;
      if (value is Map) return value.cast<String, dynamic>();
      throw const FormatException('Invalid user comment');
    }

    final json = asMap(value);
    final comic = asMap(json['_comic']);
    final id = json['_id'];
    final content = json['content'];
    final comicId = comic['_id'];
    final comicTitle = comic['title'];
    final time = json['created_at'];
    if (id is! String ||
        id.isEmpty ||
        content is! String ||
        comicId is! String ||
        comicId.isEmpty ||
        comicTitle is! String ||
        time is! String) {
      throw const FormatException('Invalid user comment fields');
    }
    int readCount(String key) {
      final value = json[key];
      final parsed = value is int ? value : int.tryParse('$value');
      if (parsed == null || parsed < 0) {
        throw const FormatException('Invalid user comment count');
      }
      return parsed;
    }

    return PicacgUserComment(
      id: id,
      content: content,
      comicId: comicId,
      comicTitle: comicTitle,
      time: time,
      likes: readCount('likesCount'),
      replies: readCount('commentsCount'),
      isLiked: json['isLiked'] == true,
    );
  }

  Comment toComment(Profile? profile) => Comment(
        profile?.name ?? 'Unknown',
        profile?.avatarUrl ?? defaultAvatarUrl,
        profile?.id ?? '',
        profile?.level ?? 0,
        content,
        replies,
        id,
        isLiked,
        likes,
        profile?.frameUrl,
        profile?.slogan,
        time,
      );
}

class PicacgUserComments {
  const PicacgUserComments({
    required this.page,
    required this.pages,
    required this.items,
  });

  final int page;
  final int pages;
  final List<PicacgUserComment> items;

  factory PicacgUserComments.fromJson(
      Map<String, dynamic> json, int requestedPage) {
    final data = json['data'];
    final commentsValue = data is Map ? data['comments'] : null;
    if (commentsValue is! Map) {
      throw const FormatException('Invalid user comments response');
    }
    int readInt(String key, int fallback, {required int minimum}) {
      final value = commentsValue[key] ?? fallback;
      final parsed = value is int ? value : int.tryParse('$value');
      if (parsed == null || parsed < minimum) {
        throw const FormatException('Invalid user comments pagination');
      }
      return parsed;
    }

    final docs = commentsValue['docs'];
    if (docs is! List || requestedPage < 1) {
      throw const FormatException('Invalid user comments response');
    }
    return PicacgUserComments(
      page: readInt('page', requestedPage, minimum: 1),
      pages: readInt('pages', 0, minimum: 0),
      items: List.unmodifiable(docs.map(PicacgUserComment.fromJson)),
    );
  }
}

class GameItemBrief {
  String id;
  String iconUrl;
  String name;
  String publisher;
  bool adult;
  GameItemBrief(this.id, this.name, this.adult, this.iconUrl, this.publisher);
}

class Games {
  List<GameItemBrief> games;
  int total;
  int loaded;
  Games(this.games, this.loaded, this.total);
}

class GameInfo {
  String id;
  String name;
  String description;
  String icon;
  String publisher;
  List<String> screenshots;
  String link;
  bool isLiked;
  int likes;
  int comments;
  GameInfo(this.id, this.name, this.description, this.icon, this.publisher,
      this.screenshots, this.link, this.isLiked, this.likes, this.comments);
}

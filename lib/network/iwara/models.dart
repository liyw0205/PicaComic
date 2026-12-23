import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/video/playback_source.dart';

const iwaraKey = 'iwara';
const iwaraBaseUrl = 'https://www.iwara.tv';
const iwaraApiUrl = 'https://api.iwara.tv';
const iwaraApiQUrl = 'https://apiq.iwara.tv';
const iwaraMediaUrl = 'https://files.iwara.tv';

const iwaraImageHeaders = {
  'User-Agent': webUA,
  'Referer': '$iwaraBaseUrl/',
};

/// Iwara hosts the same catalogue on iwara.tv and iwara.ai; the shared API
/// selects content by the `X-Site` header. Only the primary site is supported.
const iwaraSiteHost = 'www.iwara.tv';

/// Video IDs are short lower-case alphanumerics, e.g. `k2ayoueezfkx6gvq`.
const _iwaraIdPattern = r'^[A-Za-z0-9]{6,64}$';

bool isIwaraId(String id) => RegExp(_iwaraIdPattern).hasMatch(id);

String? iwaraIdOf(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty || trimmed.length > 512) return null;
  if (isIwaraId(trimmed)) return trimmed;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery ||
      uri.scheme.isNotEmpty && uri.scheme != 'https') {
    return null;
  }
  if (uri.hasAuthority &&
      uri.host != 'iwara.tv' &&
      uri.host != 'www.iwara.tv' &&
      !uri.host.endsWith('.iwara.tv')) {
    return null;
  }
  final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
  if (segments.length != 2 || !const {'video', 'videos'}.contains(segments.first)) {
    return null;
  }
  return isIwaraId(segments.last) ? segments.last : null;
}

String iwaraVideoUrl(String id) {
  if (!isIwaraId(id)) throw const FormatException('Invalid Iwara ID');
  return '$iwaraBaseUrl/video/$id';
}

String? iwaraHistoryId(String target) {
  const prefix = '$iwaraKey:';
  if (!target.startsWith(prefix)) return null;
  final id = target.substring(prefix.length);
  return isIwaraId(id) ? id : null;
}

/// Covers and avatars are served by the media host; `file.id` plus the
/// first thumbnail index is the documented path shape.
String iwaraPoster(String? fileId) => fileId == null || fileId.isEmpty
    ? ''
    : '$iwaraMediaUrl/image/thumbnail/$fileId/thumbnail-00.jpg';

class IwaraVideoBrief extends CustomComic implements HistoryMixin {
  const IwaraVideoBrief({
    required String title,
    required String cover,
    required String id,
    this.duration = '',
    this.info = '',
    this.author = '',
    this.authorPath,
  }) : super(title, '', cover, id, const [], info, iwaraKey);

  final String duration;
  final String info;
  final String author;
  final String? authorPath;

  @override
  String get target => '$iwaraKey:$id';

  @override
  Object? get maxPage => null;

  @override
  HistoryType get historyType => const HistoryType(iwaraSourceId);
}

class IwaraLink {
  const IwaraLink(this.name, this.path);

  final String name;
  final String path;

  @override
  bool operator ==(Object other) =>
      other is IwaraLink && other.name == name && other.path == path;

  @override
  int get hashCode => Object.hash(name, path);
}

class IwaraVideo with HistoryMixin implements PlayableVideo {
  const IwaraVideo({
    required this.id,
    required this.title,
    required this.poster,
    required this.sources,
    this.duration = '',
    this.added = '',
    this.description = '',
    this.author = '',
    this.authorPath,
    this.views = '',
    this.likes = '',
    this.tags = const [],
    this.related = const [],
  });

  @override
  final String id;
  @override
  final String title;
  @override
  final String poster;
  @override
  final List<VideoStream> sources;
  final String duration;
  final String added;
  final String description;
  final String author;

  /// `/profile/<username>` path for the uploader, when the API supplied one.
  final String? authorPath;

  final String views;
  final String likes;
  final List<IwaraLink> tags;
  final List<IwaraVideoBrief> related;

  @override
  String? get subTitle {
    final parts = [author, duration].where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  String get cover => poster;

  @override
  String get target => '$iwaraKey:$id';

  @override
  HistoryType get historyType => const HistoryType(iwaraSourceId);

  @override
  String get sourceKey => iwaraKey;

  @override
  String get publicUrl => iwaraVideoUrl(id);

  @override
  Map<String, String> get imageHeaders => iwaraImageHeaders;

  @override
  VideoTimeline? get timeline => null;

  IwaraVideoBrief toBrief() => IwaraVideoBrief(
        title: title,
        cover: poster,
        id: id,
        duration: duration,
        info: added,
        author: author,
        authorPath: authorPath,
      );
}

/// Listing/sorting options. Values are the site's own query values.
enum IwaraSort {
  date('date', '最新'),
  trending('trending', '趋势'),
  popularity('popularity', '热门'),
  views('views', '播放最多'),
  likes('likes', '点赞最多');

  const IwaraSort(this.value, this.label);

  final String value;
  final String label;

  static IwaraSort fromValue(String? value) => values.firstWhere(
        (sort) => sort.value == value,
        orElse: () => IwaraSort.date,
      );
}

/// `/videos` only accepts these; `relevance` is reserved for `/search`.
enum IwaraSearchSort {
  relevance('relevance', '相关度'),
  date('date', '最新'),
  views('views', '播放最多'),
  likes('likes', '点赞最多');

  const IwaraSearchSort(this.value, this.label);

  final String value;
  final String label;

  static IwaraSearchSort fromValue(String? value) => values.firstWhere(
        (sort) => sort.value == value,
        orElse: () => IwaraSearchSort.relevance,
      );
}

import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/video/playback_source.dart';

const jableKey = 'jable';
const jableBaseUrl = 'https://jable.tv';

const jableImageHeaders = {
  'User-Agent': webUA,
  'Referer': '$jableBaseUrl/',
};

/// A Jable video is addressed by the slug in `/videos/<slug>/`.
///
/// The site stores slugs in lower case; identities are normalised so the same
/// video cannot enter history or playback twice under different casing.
const _jableIdPattern = r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$';

bool isJableId(String id) => RegExp(_jableIdPattern).hasMatch(id);

String normalizeJableId(String id) => id.trim().toLowerCase();

/// Accepts a bare slug or an absolute/relative Jable video URL.
String? jableIdOf(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty || trimmed.length > 512) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  if (!uri.hasAuthority && !uri.path.startsWith('/')) {
    final id = normalizeJableId(trimmed);
    return isJableId(id) && !id.contains('/') ? id : null;
  }
  if (uri.userInfo.isNotEmpty || uri.hasFragment || uri.hasQuery) return null;
  if (uri.scheme.isNotEmpty && uri.scheme != 'https') return null;
  if (uri.hasAuthority && uri.host != 'jable.tv' && !uri.host.endsWith('.jable.tv')) {
    return null;
  }
  final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
  if (segments.length != 2 || segments.first != 'videos') return null;
  final id = normalizeJableId(segments.last);
  return isJableId(id) ? id : null;
}

String jableVideoUrl(String id) {
  if (!isJableId(id)) throw const FormatException('Invalid Jable ID');
  return '$jableBaseUrl/videos/${normalizeJableId(id)}/';
}

String? jableHistoryId(String target) {
  const prefix = '$jableKey:';
  if (!target.startsWith(prefix)) return null;
  final id = normalizeJableId(target.substring(prefix.length));
  return isJableId(id) ? id : null;
}

class JableVideoBrief extends CustomComic implements HistoryMixin {
  const JableVideoBrief({
    required String title,
    required String cover,
    required String id,
    this.duration = '',
    this.info = '',
  }) : super(title, '', cover, id, const [], info, jableKey);

  final String duration;
  final String info;

  @override
  String get target => '$jableKey:$id';

  @override
  Object? get maxPage => null;

  @override
  HistoryType get historyType => const HistoryType(jableSourceId);
}

class JableLink {
  const JableLink(this.name, this.path);

  final String name;
  final String path;

  @override
  bool operator ==(Object other) =>
      other is JableLink && other.name == name && other.path == path;

  @override
  int get hashCode => Object.hash(name, path);
}

class JableVideo with HistoryMixin implements PlayableVideo {
  const JableVideo({
    required this.id,
    required this.title,
    required this.poster,
    required this.sources,
    this.duration = '',
    this.added = '',
    this.performers = const [],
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
  final List<JableLink> performers;
  final List<JableLink> tags;
  final List<JableVideoBrief> related;

  @override
  String? get subTitle => performers.isEmpty
      ? (duration.isEmpty ? null : duration)
      : performers.map((link) => link.name).join(', ');

  @override
  String get cover => poster;

  @override
  String get target => '$jableKey:$id';

  @override
  HistoryType get historyType => const HistoryType(jableSourceId);

  @override
  String get sourceKey => jableKey;

  @override
  String get publicUrl => jableVideoUrl(id);

  @override
  Map<String, String> get imageHeaders => jableImageHeaders;

  @override
  VideoTimeline? get timeline => null;

  JableVideoBrief toBrief() => JableVideoBrief(
        title: title,
        cover: poster,
        id: id,
        duration: duration,
        info: added,
      );
}

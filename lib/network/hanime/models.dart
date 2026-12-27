import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/video/playback_source.dart';

const hanimeKey = 'hanime';
const hanimeBaseUrl = 'https://hanime1.me';
const hanimeImageHeaders = {
  'User-Agent': webUA,
  'Referer': '$hanimeBaseUrl/',
};

bool isHanimeId(String id) => RegExp(r'^[1-9][0-9]{0,14}$').hasMatch(id);

String? hanimeIdOf(String value) {
  if (isHanimeId(value)) return value;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.scheme.isNotEmpty && uri.scheme != 'https' ||
      uri.hasAuthority && uri.host != 'hanime1.me' ||
      uri.path != '/watch') {
    return null;
  }
  final ids = uri.queryParametersAll['v'];
  return ids?.length == 1 && isHanimeId(ids!.single) ? ids.single : null;
}

String hanimeVideoUrl(String id) {
  if (!isHanimeId(id)) throw const FormatException('Invalid Hanime ID');
  return '$hanimeBaseUrl/watch?v=$id';
}

String? hanimeHistoryId(String target) {
  if (!target.startsWith('$hanimeKey:')) return null;
  final id = target.substring(hanimeKey.length + 1);
  return isHanimeId(id) ? id : null;
}

class HanimeVideoBrief extends CustomComic implements HistoryMixin {
  const HanimeVideoBrief(
      {required String id,
      required String title,
      required String cover,
      this.duration = '',
      this.info = ''})
      : super(title, '', cover, id, const [], info, hanimeKey);

  final String duration;
  final String info;
  @override
  String get target => '$hanimeKey:$id';
  @override
  Object? get maxPage => null;
  @override
  HistoryType get historyType => const HistoryType(hanimeSourceId);
}

class HanimeVideo with HistoryMixin implements PlayableVideo {
  const HanimeVideo(
      {required this.brief,
      this.sources = const [],
      this.isSaved = false,
      this.description = '',
      this.tags = const [],
      this.tagCounts = const {},
      this.related = const [],
      this.series = const [],
      this.playlist = const [],
      this.authorName = '',
      this.artistId,
      this.accountUserId,
      this.artistSubscribed});

  final HanimeVideoBrief brief;
  @override
  final List<VideoStream> sources;
  final bool isSaved;
  final String description;
  final List<String> tags;
  final Map<String, int> tagCounts;
  final List<HanimeVideoBrief> related;
  final List<HanimeVideoBrief> series;

  /// Includes the current episode in the site's playlist order. [series]
  /// remains the other episodes shown on the detail page.
  final List<HanimeVideoBrief> playlist;

  final String authorName;
  final String? artistId;
  final String? accountUserId;

  /// Null when the detail page omitted the subscribe form (status unknown).
  final bool? artistSubscribed;

  @override
  String get id => brief.id;
  @override
  String get title => brief.title;
  @override
  String get subTitle => brief.info;
  @override
  String get cover => brief.cover;
  @override
  String get poster => cover;
  @override
  String get target => brief.target;
  @override
  HistoryType get historyType => brief.historyType;
  @override
  String get sourceKey => hanimeKey;
  @override
  String get publicUrl => hanimeVideoUrl(id);
  @override
  Map<String, String> get imageHeaders => hanimeImageHeaders;
  @override
  VideoTimeline? get timeline => null;
}

// Request values are the site's labels; display text can be localized.
const hanimeGenres = {
  '': '全部',
  '裏番': '里番',
  '泡麵番': '泡面番',
  'Motion Anime': 'Motion Anime',
  '3DCG': '3D动画',
  '2.5D': '2.5D',
  '2D動畫': '2D动画',
  'AI生成': 'AI生成',
  'MMD': 'MMD',
  'Cosplay': 'Cosplay',
};
const hanimeSorts = {
  '最新上市': '最新上市',
  '最新上傳': '最新上传',
  '本日排行': '本日排行',
  '本週排行': '本周排行',
  '本月排行': '本月排行',
  '觀看次數': '观看次数',
  '讚好比例': '点赞比例',
  '他們在看': '他们在看',
  '時長最長': '时长最长',
};

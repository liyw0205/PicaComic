// Adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/base_comic.dart';

const rule34videoKey = 'rule34video';

bool isR34VideoId(String id) =>
    RegExp(r'^[1-9][0-9]*/[A-Za-z0-9_-]+$').hasMatch(id);

String? r34HistoryVideoId(String target) {
  final prefix = '$rule34videoKey:';
  if (!target.startsWith(prefix)) return null;
  final id = target.substring(prefix.length);
  return isR34VideoId(id) ? id : null;
}

class R34VideoBrief extends CustomComic {
  const R34VideoBrief({
    required String title,
    required String cover,
    required String id,
    required this.duration,
    required this.info,
    this.hd = false,
  }) : super(title, duration, cover, id, const [], info, rule34videoKey);

  final String duration;
  final String info;
  final bool hd;
}

class R34Link {
  const R34Link(this.name, this.path);

  final String name;
  final String path;

  @override
  bool operator ==(Object other) =>
      other is R34Link && other.name == name && other.path == path;

  @override
  int get hashCode => Object.hash(name, path);
}

class R34VideoSource {
  const R34VideoSource(this.label, this.url);

  final String label;
  final String url;

  int get height {
    final match = RegExp(r'(\d+)\s*([kKpP]?)').firstMatch(label);
    if (match == null) return 0;
    final number = int.parse(match[1]!);
    if (match[2]!.toLowerCase() != 'k') return number;
    return number == 2 ? 1440 : number * 540;
  }

  Map<String, dynamic> toJson() => {'label': label, 'url': url};

  R34VideoSource.fromJson(Map<String, dynamic> json)
      : label = json['label'] as String,
        url = json['url'] as String;
}

class R34Video with HistoryMixin {
  R34Video({
    required this.id,
    required this.title,
    required this.poster,
    required this.sources,
    this.duration = '',
    this.views = '',
    this.added = '',
    this.uploader,
    this.artists = const [],
    this.categories = const [],
    this.tags = const [],
    this.timeline,
  });

  final String id;

  @override
  final String title;

  final String poster;
  final List<R34VideoSource> sources;
  final String duration;
  final String views;
  final String added;
  final R34Link? uploader;
  final List<R34Link> artists;
  final List<R34Link> categories;
  final List<R34Link> tags;
  final R34Timeline? timeline;

  String get number => id.split('/').first;

  @override
  String? get subTitle => artists.isNotEmpty
      ? artists.map((artist) => artist.name).join(', ')
      : uploader?.name ?? '';

  @override
  String get cover => poster;

  @override
  String get target => '$rule34videoKey:$id';

  @override
  HistoryType get historyType => HistoryType(rule34videoKey.hashCode);

  R34VideoBrief toBrief() => R34VideoBrief(
        title: title,
        cover: poster,
        id: id,
        duration: duration,
        info: added,
      );

  /// Stream URLs are short-lived and are deliberately excluded from downloads.
  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'poster': poster,
        'duration': duration,
        'views': views,
        'added': added,
        'uploader': uploader == null ? null : _linkToJson(uploader!),
        'artists': artists.map(_linkToJson).toList(),
        'categories': categories.map(_linkToJson).toList(),
        'tags': tags.map(_linkToJson).toList(),
      };

  static Map<String, dynamic> _linkToJson(R34Link link) =>
      {'name': link.name, 'path': link.path};

  static R34Link _linkFromJson(Object? value) {
    if (value is! Map || value['name'] is! String || value['path'] is! String) {
      throw const FormatException('Invalid Rule34Video link metadata');
    }
    return R34Link(value['name'] as String, value['path'] as String);
  }

  factory R34Video.fromJson(Map<String, dynamic> json) {
    if (json['id'] is! String ||
        !isR34VideoId(json['id'] as String) ||
        json['title'] is! String ||
        (json['title'] as String).trim().isEmpty) {
      throw const FormatException('Invalid Rule34Video metadata');
    }
    List<R34Link> links(String key) {
      final value = json[key];
      if (value == null) return const [];
      if (value is! List) throw const FormatException('Invalid video links');
      return value.map(_linkFromJson).toList(growable: false);
    }

    return R34Video(
      id: json['id'] as String,
      title: json['title'] as String,
      poster: json['poster'] as String? ?? '',
      sources: const [],
      duration: json['duration'] as String? ?? '',
      views: json['views'] as String? ?? '',
      added: json['added'] as String? ?? '',
      uploader:
          json['uploader'] == null ? null : _linkFromJson(json['uploader']),
      artists: links('artists'),
      categories: links('categories'),
      tags: links('tags'),
    );
  }
}

class R34Timeline {
  const R34Timeline(this.urlTemplate, this.interval, this.count);

  final String urlTemplate;
  final int interval;
  final int count;

  String? at(Duration position) {
    if (interval <= 0 || count <= 0 || position.isNegative) return null;
    final index = (position.inSeconds ~/ interval + 1).clamp(1, count);
    return urlTemplate.replaceAll('{time}', '$index');
  }
}

class R34Category {
  const R34Category(this.name, this.path, this.image, this.count);

  final String name;
  final String path;
  final String image;
  final String count;
}

enum R34Sort {
  latest('post_date', '最新'),
  mostViewed('video_viewed', '最多观看'),
  topRated('rating', '最高评分'),
  longest('duration', '最长'),
  viewedToday('video_viewed_today', '今日热门'),
  viewedWeek('video_viewed_week', '本周热门'),
  viewedMonth('video_viewed_month', '本月热门');

  const R34Sort(this.value, this.label);

  final String value;
  final String label;

  static R34Sort fromValue(String? value) => values.firstWhere(
        (sort) => sort.value == value,
        orElse: () => R34Sort.latest,
      );
}

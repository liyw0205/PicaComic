import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';

import 'site.dart';

const missavKey = 'missav';

/// A video returned by MissAV list and favorite pages.
class MissAvVideoBrief extends CustomComic implements HistoryMixin {
  const MissAvVideoBrief({
    required String title,
    required String cover,
    required String id,
    this.duration = '',
    this.info = '',
    this.pageUrl,
    this.previewUrl,
    this.previewMimeType,
  }) : super(title, info, cover, id, const [], info, missavKey);

  final String duration;
  final String info;
  final String? pageUrl;
  final String? previewUrl;
  final String? previewMimeType;

  String get url => pageUrl ?? MissAvVideoUrl.urlFor(id);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'cover': cover,
        'duration': duration,
        'info': info,
        'pageUrl': pageUrl
      };

  factory MissAvVideoBrief.fromJson(Map<String, dynamic> json) =>
      MissAvVideoBrief(
          id: json['id'] as String,
          title: json['title'] as String,
          cover: json['cover'] as String,
          duration: json['duration'] as String? ?? '',
          info: json['info'] as String? ?? '',
          pageUrl: json['pageUrl'] as String?);

  @override
  String get target => 'missav:$id';

  @override
  Object? get maxPage => null;

  @override
  HistoryType get historyType => const HistoryType(missavSourceId);
}

String? missAvHistoryVideoId(String target) {
  final raw = target.trim();
  var id = raw.startsWith('missav:') ? raw.substring(7) : raw;
  final uri = Uri.tryParse(id);
  if (uri != null && (id.startsWith('/') || uri.hasAuthority)) {
    if (uri.hasAuthority &&
        (uri.scheme != 'https' ||
            uri.host != MissAvVideoUrl.baseUrl.replaceFirst('https://', '') ||
            uri.userInfo.isNotEmpty ||
            (uri.port != 443 && uri.port != 0))) {
      return null;
    }
    final parts = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if (parts.isNotEmpty && RegExp(r'^dm\d+$').hasMatch(parts.first)) {
      parts.removeAt(0);
    }
    if (parts.isNotEmpty && MissAvSite.languages.containsKey(parts.first)) {
      parts.removeAt(0);
    }
    if (parts.length != 1) return null;
    id = Uri.decodeComponent(parts.single);
  }
  return RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{2,80}$').hasMatch(id) ? id : null;
}

/// Keeps URL handling in one place. IDs are slugs rather than opaque URLs so
/// saved favorites remain stable if the site changes its language prefix.
class MissAvVideoUrl {
  MissAvVideoUrl._();

  static const baseUrl = 'https://missav.ai';

  static String urlFor(String id, {String language = 'cn'}) {
    final value = id.trim();
    final uri = Uri.tryParse(value);
    if (uri?.hasAuthority == true || value.startsWith('/')) {
      final resolved = Uri.parse(baseUrl).resolve(value);
      if (resolved.scheme != 'https' ||
          resolved.host != 'missav.ai' ||
          resolved.userInfo.isNotEmpty)
        throw ArgumentError('Invalid MissAV URL');
      return resolved.toString();
    }
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{2,80}$').hasMatch(value)) {
      throw ArgumentError('Invalid MissAV ID');
    }
    return '$baseUrl/${MissAvSite.languages.containsKey(language) ? language : 'cn'}/${Uri.encodeComponent(value)}';
  }
}

class MissAvLink {
  const MissAvLink(this.name, this.url,
      {this.kind = '', this.chineseName, this.englishName});
  final String name;
  final String url;
  final String kind;
  final String? chineseName;
  final String? englishName;

  String get bilingualName => {
        if (chineseName?.isNotEmpty == true) chineseName!,
        if (englishName?.isNotEmpty == true) englishName!,
        if (name.isNotEmpty) name,
      }.join(' / ');
}

class MissAvCatalog {
  const MissAvCatalog(this.links, {this.nextUrl});
  final List<MissAvLink> links;
  final String? nextUrl;
}

class MissAvVideo with HistoryMixin {
  const MissAvVideo(
      {required this.brief,
      required this.url,
      this.itemId,
      this.description = '',
      this.originalTitle = '',
      this.releaseDate = '',
      this.links = const [],
      this.recommendations = const []});
  final MissAvVideoBrief brief;
  final String url;
  final String? itemId;
  final String description;
  final String originalTitle;
  final String releaseDate;
  final List<MissAvLink> links;
  final List<MissAvVideoBrief> recommendations;

  @override
  String get title => brief.title;
  @override
  String? get subTitle => brief.info;
  @override
  String get cover => brief.cover;
  @override
  String get target => brief.target;
  @override
  HistoryType get historyType => const HistoryType(missavSourceId);

  Map<String, dynamic> toJson() => {
        'brief': brief.toJson(),
        'url': url,
        'itemId': itemId,
        'description': description,
        'originalTitle': originalTitle,
        'releaseDate': releaseDate,
        'links': [
          for (final link in links)
            {
              'name': link.name,
              'url': link.url,
              'kind': link.kind,
              'chineseName': link.chineseName,
              'englishName': link.englishName
            }
        ]
      };

  factory MissAvVideo.fromJson(Map<String, dynamic> json) => MissAvVideo(
          brief: MissAvVideoBrief.fromJson(
              Map<String, dynamic>.from(json['brief'] as Map)),
          url: json['url'] as String,
          itemId: json['itemId'] as String?,
          description: json['description'] as String? ?? '',
          originalTitle: json['originalTitle'] as String? ?? '',
          releaseDate: json['releaseDate'] as String? ?? '',
          links: [
            for (final value in json['links'] as List? ?? [])
              MissAvLink(value['name'] as String, value['url'] as String,
                  kind: value['kind'] as String? ?? '',
                  chineseName: value['chineseName'] as String?,
                  englishName: value['englishName'] as String?)
          ]);
}

class MissAvFavoriteState {
  const MissAvFavoriteState({required this.saved, required this.authenticated});
  final bool saved;
  final bool authenticated;
}

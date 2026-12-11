import 'package:pica_comic/network/base_comic.dart';

const missavKey = 'missav';

/// A video returned by MissAV list and favorite pages.
class MissAvVideoBrief extends CustomComic {
  const MissAvVideoBrief({
    required String title,
    required String cover,
    required String id,
    this.duration = '',
    this.info = '',
  }) : super(title, '', cover, id, const [], info, missavKey);

  final String duration;
  final String info;

  String get url => MissAvVideoUrl.urlFor(id);
}

/// Keeps URL handling in one place. IDs are slugs rather than opaque URLs so
/// saved favorites remain stable if the site changes its language prefix.
class MissAvVideoUrl {
  MissAvVideoUrl._();

  static const baseUrl = 'https://missav.ai';

  static String urlFor(String id) {
    final value = id.trim();
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
    return '$baseUrl/ja/${Uri.encodeComponent(value)}/';
  }
}

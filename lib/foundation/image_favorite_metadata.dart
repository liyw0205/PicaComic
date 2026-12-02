import 'dart:convert';

class ImageFavoriteIdentity {
  const ImageFavoriteIdentity(this.sourceKey, this.comicId);

  final String sourceKey;
  final String comicId;

  String get key => jsonEncode(['comic', sourceKey, comicId]);

  static ImageFavoriteIdentity? resolve(String storedId,
      Map<String, dynamic> otherInfo, Iterable<String> sourceKeys) {
    String normalized(String key) => key == 'htManga' ? 'htmanga' : key;
    final source = otherInfo['sourceKey'];
    final target = otherInfo['comicId'];
    if (source is String && source.isNotEmpty) {
      if (target is String && target.isNotEmpty) {
        return ImageFavoriteIdentity(normalized(source), target);
      }
      final aliases = {
        source,
        normalized(source),
        if (normalized(source) == 'htmanga') 'htManga',
      };
      for (final alias in aliases) {
        final prefix = '$alias-';
        if (storedId.startsWith(prefix) && storedId.length > prefix.length) {
          return ImageFavoriteIdentity(
              normalized(source), storedId.substring(prefix.length));
        }
      }
      return null;
    }
    final matches = <String, ImageFavoriteIdentity>{};
    for (final key in sourceKeys.toSet()) {
      if (key.isEmpty) continue;
      final prefix = '$key-';
      if (!storedId.startsWith(prefix) || storedId.length == prefix.length) {
        continue;
      }
      final identity = ImageFavoriteIdentity(
          normalized(key), storedId.substring(prefix.length));
      matches[identity.key] = identity;
    }
    return matches.length == 1 ? matches.values.single : null;
  }

  static String unknownKey(String id, int ep, int page) =>
      jsonEncode(['image', id, ep, page]);
}

DateTime? imageFavoriteTime(Map<String, dynamic> otherInfo) {
  final raw = otherInfo['favoriteTime'];
  return raw is String ? DateTime.tryParse(raw)?.toUtc() : null;
}

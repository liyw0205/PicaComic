import 'dart:convert';

/// A tag returned by Iwara's `/tags` endpoint.
class IwaraTag {
  const IwaraTag(this.id, {this.type, this.sensitive = false});

  final String id;
  final String? type;
  final bool sensitive;

  String get label => id.replaceAll('_', ' ');
}

class IwaraTagParser {
  IwaraTagParser._();

  static (List<IwaraTag>, int) parse(String source, int page, {int limit = 50}) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('Invalid Iwara tags payload');
    }
    final results = decoded['results'];
    if (results is! List) {
      throw const FormatException('Missing Iwara tag results');
    }
    final tags = <IwaraTag>[];
    final seen = <String>{};
    for (final item in results) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.trim().isEmpty || !seen.add(id)) continue;
      tags.add(IwaraTag(
        id,
        type: item['type'] is String ? item['type'] as String : null,
        sensitive: item['sensitive'] == true,
      ));
    }
    final count = decoded['count'];
    final hasMore = count is num && count > page * limit && tags.length >= limit;
    return (tags, hasMore ? page + 1 : page);
  }
}

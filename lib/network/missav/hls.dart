import 'dart:convert';
import 'package:crypto/crypto.dart';

Uri hlsUrl(Uri base, String value) {
  final uri = base.resolve(value.trim());
  if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.host.isEmpty) {
    throw const FormatException('Invalid HLS resource');
  }
  return uri;
}

Map<String, String> hlsAttributes(String line) => {
      for (final match
          in RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)').allMatches(line))
        match[1]!: match[2]!.startsWith('"')
            ? match[2]!.substring(1, match[2]!.length - 1)
            : match[2]!,
    };

class MissAvHlsVariant {
  const MissAvHlsVariant(this.url, this.height, this.bandwidth);
  final Uri url;
  final int height, bandwidth;
}

List<MissAvHlsVariant> hlsVariants(String text, Uri base) {
  final lines = const LineSplitter().convert(text);
  final result = <MissAvHlsVariant>[];
  if (lines.firstOrNull?.trim() != '#EXTM3U')
    throw const FormatException('Not HLS');
  for (var i = 0; i < lines.length; i++) {
    if (!lines[i].startsWith('#EXT-X-STREAM-INF:')) continue;
    final attributes = hlsAttributes(lines[i]);
    if (attributes.containsKey('AUDIO')) {
      throw const FormatException('Separate HLS audio is not supported');
    }
    var j = i + 1;
    while (j < lines.length && lines[j].trim().isEmpty) {
      j++;
    }
    if (j == lines.length || lines[j].startsWith('#')) {
      throw const FormatException('Missing HLS variant');
    }
    result.add(MissAvHlsVariant(
        hlsUrl(base, lines[j]),
        int.tryParse(attributes['RESOLUTION']?.split('x').last ?? '') ?? 0,
        int.tryParse(attributes['BANDWIDTH'] ?? '') ?? 0));
  }
  return result
    ..sort((a, b) => a.height != b.height
        ? a.height.compareTo(b.height)
        : a.bandwidth.compareTo(b.bandwidth));
}

class MissAvHlsResource {
  const MissAvHlsResource(this.url, this.name, {this.key = false});
  final Uri url;
  final String name;
  final bool key;
}

/// Preserves sequence, IV, discontinuity, map and byte-range metadata verbatim.
/// The bounded VOD subset rejects DRM/live inputs instead of producing bad files.
class MissAvHlsPlan {
  MissAvHlsPlan(String text, Uri base) {
    final lines = const LineSplitter().convert(text);
    if (lines.firstOrNull?.trim() != '#EXTM3U' ||
        !lines.contains('#EXT-X-ENDLIST')) {
      throw const FormatException('Expected a complete HLS VOD playlist');
    }
    if (hlsVariants(text, base).isNotEmpty)
      throw const FormatException('Expected media HLS');
    final names = <String, String>{};
    String add(String value, {bool key = false}) {
      final url = hlsUrl(base, value);
      final existing = names[url.toString()];
      if (existing != null) return existing;
      final name =
          'resource-${resources.length.toString().padLeft(6, '0')}.${key ? 'key' : 'bin'}';
      resources.add(MissAvHlsResource(url, name, key: key));
      names[url.toString()] = name;
      return name;
    }

    final output = <String>[];
    for (final raw in lines) {
      var line = raw.trim();
      if (line.isEmpty) continue;
      if (!line.startsWith('#')) {
        line = add(line);
        segments++;
      } else if (line.startsWith('#EXT-X-KEY:') ||
          line.startsWith('#EXT-X-MAP:')) {
        final attributes = hlsAttributes(line);
        final key = line.startsWith('#EXT-X-KEY:');
        if (key &&
            (attributes['KEYFORMAT'] != null &&
                    attributes['KEYFORMAT'] != 'identity' ||
                !const {'NONE', 'AES-128'}.contains(attributes['METHOD']))) {
          throw const FormatException('Unsupported HLS encryption');
        }
        final uri = attributes['URI'];
        if (uri != null)
          line = line.replaceFirst('URI="$uri"', 'URI="${add(uri, key: key)}"');
        else if (!key || attributes['METHOD'] != 'NONE')
          throw const FormatException('Missing HLS URI');
      } else if (line.startsWith('#EXT-X-SESSION-KEY:') ||
          line.startsWith('#EXT-X-PART:')) {
        throw const FormatException('Unsupported HLS playlist');
      }
      output.add(line);
    }
    if (segments == 0 || resources.length > 20000)
      throw const FormatException('Invalid HLS size');
    playlist = '${output.join('\n')}\n';
    fingerprint = sha256
        .convert(utf8.encode(jsonEncode([
          playlist,
          for (final resource in resources) resource.url.toString()
        ])))
        .toString();
  }
  final resources = <MissAvHlsResource>[];
  int segments = 0;
  late final String playlist, fingerprint;
}

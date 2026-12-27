import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';

/// Small typed view of an Iwara API response.
///
/// The API returns `{count, limit, page, results}` for listings and a plain
/// object for a single video. Errors arrive as `{"message": "errors.xxx"}`,
/// sometimes with a 4xx/5xx status, so both shapes are handled here.
class IwaraParser {
  IwaraParser._();

  /// Salt used to sign media file requests. Iwara rotates it occasionally; a
  /// stale salt makes the file request fail rather than return bad data.
  static const _mediaSalt = 'mSvL05GfEmeEmsEYfGCnVpEjYgTJraJN';

  static bool isChallengeOrHtml(String source) {
    final head = source.trimLeft();
    return !head.startsWith('{') && !head.startsWith('[');
  }

  static Map<String, dynamic> jsonObject(String source) {
    if (isChallengeOrHtml(source)) {
      throw const FormatException('Unexpected Iwara response');
    }
    final decoded = jsonDecode(source);
    if (decoded is! Map) throw const FormatException('Invalid Iwara payload');
    return Map<String, dynamic>.from(decoded);
  }

  /// Extracts the API error code, or null for a successful payload.
  static String? errorCode(Map<String, dynamic> json) {
    final message = json['message'];
    return message is String && message.isNotEmpty ? message : null;
  }

  static String describeError(String code) => switch (code) {
        'errors.privateVideo' => '该视频为私密视频，需要登录后观看',
        'errors.notFound' => '视频不存在或需要登录',
        'errors.badRequest' => 'Iwara 请求参数无效',
        'errors.unauthorized' => '需要登录 Iwara',
        'errors.forbidden' => '无权访问该视频',
        _ => 'Iwara 返回错误：$code',
      };

  static String text(Object? value) =>
      value is String ? value.replaceAll(RegExp(r'\s+'), ' ').trim() : '';

  static int number(Object? value) => value is int
      ? value
      : value is num
          ? value.toInt()
          : 0;

  static String _mediaUrl(Object? value) {
    final raw = text(value);
    if (raw.isEmpty) return '';
    final uri = Uri.tryParse(raw.startsWith('//') ? 'https:$raw' : raw);
    if (uri == null) return '';
    final resolved =
        uri.hasAuthority ? uri : Uri.parse(iwaraApiUrl).resolveUri(uri);
    return {'http', 'https'}.contains(resolved.scheme) &&
            resolved.host.isNotEmpty &&
            resolved.userInfo.isEmpty &&
            !resolved.hasFragment
        ? resolved.toString()
        : '';
  }

  static String formatDuration(Object? value) {
    if (value is! num || value <= 0) return '';
    final seconds = value.toInt();
    final hours = seconds ~/ 3600;
    final minutes = seconds ~/ 60 % 60;
    final remainder = seconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return hours > 0
        ? '$hours:${two(minutes)}:${two(remainder)}'
        : '$minutes:${two(remainder)}';
  }

  static String formatDate(Object? value) {
    final raw = text(value);
    if (raw.isEmpty) return '';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return '';
    final local = parsed.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }

  static String formatCount(Object? value) {
    final n = number(value);
    if (n <= 0) return '';
    if (n < 1000) return '$n';
    if (n < 1000000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '${(n / 1000000).toStringAsFixed(1)}M';
  }

  static String? _authorPath(Map<String, dynamic> user) {
    final username = text(user['username']);
    if (username.isEmpty) return null;
    if (!RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(username)) return null;
    return '/profile/$username';
  }

  static String _poster(
      Map<String, dynamic> json, Map<String, dynamic> fileMap) {
    final custom = json['customThumbnail'];
    if (custom is Map) {
      final cid = text(custom['id']);
      final cname = text(custom['name']);
      if (cid.isNotEmpty && cname.isNotEmpty) {
        return '$iwaraMediaUrl/image/thumbnail/$cid/$cname';
      }
    }
    final fid = text(fileMap['id']);
    if (fid.isEmpty) return '';
    final rawThumb = json['thumbnail'];
    final idx = rawThumb is num ? rawThumb.toInt() : 0;
    final padded = idx.clamp(0, 99).toString().padLeft(2, '0');
    return '$iwaraMediaUrl/image/thumbnail/$fid/thumbnail-$padded.jpg';
  }

  static IwaraVideoBrief brief(Map<String, dynamic> json) {
    final id = text(json['id']);
    if (!isIwaraId(id)) throw const FormatException('Invalid Iwara video id');
    final title = text(json['title']);
    if (title.isEmpty) throw const FormatException('Missing Iwara video title');
    final file = json['file'];
    final fileMap = file is Map
        ? Map<String, dynamic>.from(file)
        : const <String, dynamic>{};
    final user = json['user'];
    final userMap = user is Map
        ? Map<String, dynamic>.from(user)
        : const <String, dynamic>{};
    return IwaraVideoBrief(
      title: title,
      cover: _poster(json, fileMap),
      id: id,
      duration: formatDuration(fileMap['duration']),
      info: formatDate(json['createdAt']),
      author: text(userMap['name']),
      authorPath: _authorPath(userMap),
    );
  }

  /// Returns the parsed page and the last page number.
  ///
  /// `count` is a moving lower bound on the site, not a stable total, so the
  /// next-page decision uses the requested limit instead.
  static (List<IwaraVideoBrief>, int) list(String source, int page,
      {int limit = 32}) {
    final json = jsonObject(source);
    final error = errorCode(json);
    if (error != null) throw FormatException(error);
    final results = json['results'];
    if (results is! List) throw const FormatException('Missing Iwara results');
    final videos = <IwaraVideoBrief>[];
    final seen = <String>{};
    for (final item in results) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      try {
        final video = brief(map);
        if (seen.add(video.id)) videos.add(video);
      } on FormatException {
        // A single malformed entry must not discard the whole page.
        continue;
      }
    }
    final count = number(json['count']);
    final reachedEnd = videos.length < limit || count <= page * limit;
    return (videos, reachedEnd ? page : page + 1);
  }

  static List<IwaraVideoBrief> related(String source) {
    final json = jsonObject(source);
    if (errorCode(json) != null) return const [];
    final results = json['results'];
    if (results is! List) return const [];
    final videos = <IwaraVideoBrief>[];
    final seen = <String>{};
    for (final item in results) {
      final value =
          item is Map ? (item['video'] is Map ? item['video'] : item) : null;
      if (value is! Map) continue;
      try {
        final video = brief(Map<String, dynamic>.from(value));
        if (seen.add(video.id)) videos.add(video);
      } on FormatException {
        continue;
      }
    }
    return videos;
  }

  /// The `X-Version` signature for a media `fileUrl`.
  ///
  /// Shape: `sha1("${fileId}_${expires}_${salt}")`, where [fileId] is the last
  /// path segment and [expires] comes from the query string.
  static String? mediaVersion(String fileUrl) {
    final uri = Uri.tryParse(fileUrl);
    if (uri == null || !uri.hasAuthority || uri.userInfo.isNotEmpty) {
      return null;
    }
    final fileId = uri.pathSegments.where((part) => part.isNotEmpty).lastOrNull;
    final expires = uri.queryParameters['expires'];
    if (fileId == null ||
        fileId.isEmpty ||
        expires == null ||
        expires.isEmpty) {
      return null;
    }
    return sha1
        .convert(utf8.encode('${fileId}_${expires}_$_mediaSalt'))
        .toString();
  }

  /// Parses the source list returned by a signed `fileUrl` request.
  static List<VideoStream> streams(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! List) throw const FormatException('Invalid Iwara sources');
    final streams = <VideoStream>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final src = map['src'];
      final srcMap = src is Map
          ? Map<String, dynamic>.from(src)
          : const <String, dynamic>{};
      final url = _mediaUrl(srcMap['view'] ?? srcMap['download']);
      if (url.isEmpty) continue;
      final name = text(map['name']);
      final label = name.isEmpty ? 'Source' : name;
      streams.add(VideoStream(label, url));
    }
    if (streams.isEmpty)
      throw const FormatException('No playable Iwara stream');
    // The API orders variants from best to worst; keeping that order lets the
    // shared player pick a sane default without inventing a height for
    // non-numeric labels such as "Source".
    return streams;
  }

  static IwaraVideo video(String source, String id, List<VideoStream> streams) {
    final json = jsonObject(source);
    final error = errorCode(json);
    if (error != null) throw FormatException(error);
    final actualId = text(json['id']);
    if (!isIwaraId(actualId) || actualId != id) {
      throw const FormatException('Iwara video identity changed');
    }
    final title = text(json['title']);
    if (title.isEmpty) throw const FormatException('Missing Iwara video title');
    final file = json['file'];
    final fileMap = file is Map
        ? Map<String, dynamic>.from(file)
        : const <String, dynamic>{};
    final user = json['user'];
    final userMap = user is Map
        ? Map<String, dynamic>.from(user)
        : const <String, dynamic>{};
    final tags = <IwaraLink>[];
    final seenTags = <String>{};
    if (json['tags'] is List) {
      for (final tag in json['tags'] as List) {
        if (tag is! Map) continue;
        final tagMap = Map<String, dynamic>.from(tag);
        final name = text(tagMap['id'] ?? tagMap['name']);
        if (name.isEmpty || !seenTags.add(name)) continue;
        tags.add(IwaraLink(name, '/videos?tags=${Uri.encodeComponent(name)}'));
      }
    }
    return IwaraVideo(
      id: id,
      title: title,
      poster: iwaraPoster(text(fileMap['id'])),
      sources: streams,
      duration: formatDuration(fileMap['duration']),
      added: formatDate(json['createdAt']),
      description: text(json['body']),
      author: text(userMap['name']),
      authorPath: _authorPath(userMap),
      views: formatCount(json['numViews']),
      likes: formatCount(json['numLikes']),
      tags: tags,
    );
  }
}

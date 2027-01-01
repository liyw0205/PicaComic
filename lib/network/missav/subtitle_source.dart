import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/http_client.dart';

import 'subtitle.dart';
import 'subtitle_translation.dart';

class MissAvSubtitleFetchResult {
  const MissAvSubtitleFetchResult(this.subtitle, this.language);
  final MissAvSubtitle subtitle;
  final String? language;
}

class MissAvSubtitleTrackChoice {
  const MissAvSubtitleTrackChoice({
    required this.index,
    required this.label,
    required this.language,
    required this.fromEngine,
  });

  final int index;
  final String label;
  final String? language;
  final bool fromEngine;
}

/// Removes MissAV presentation suffixes to obtain the bare catalogue code.
String missAvSubtitleCode(String videoId) {
  var code = videoId.trim();
  final uri = Uri.tryParse(code);
  if (uri != null && uri.hasAuthority) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isNotEmpty) code = segments.last;
  } else if (code.contains('/')) {
    code = code.split('/').last;
  }
  for (var i = 0; i < 5; i++) {
    final next = code.replaceFirst(
        RegExp(
            r'-(?:chinese-subtitle|chinese-subtitles|chinese-leak|uncensored-leak|uncensored-leaked|uncensored|leaked|leak|ch-sub|c)$',
            caseSensitive: false),
        '');
    if (next == code) break;
    code = next;
  }
  return code;
}

String _normalizeCode(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

bool _hostIsPrivate(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' ||
      h == '::1' ||
      h == '0.0.0.0' ||
      h.endsWith('.local') ||
      h.endsWith('.localhost')) {
    return true;
  }
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final nums = parts.map(int.tryParse).toList();
  if (nums.any((n) => n == null || n < 0 || n > 255)) return false;
  final a = nums[0]!, b = nums[1]!;
  return a == 10 ||
      a == 127 ||
      (a == 169 && b == 254) ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      a == 0;
}

String _registeredDomain(String host) {
  final parts = host.toLowerCase().replaceAll(RegExp(r'\.+$'), '').split('.');
  return parts.length >= 2 ? parts.sublist(parts.length - 2).join('.') : host;
}

bool _hostAllowed(Uri url, Set<String> pinnedDomains) {
  if (!{'http', 'https'}.contains(url.scheme) ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      _hostIsPrivate(url.host)) {
    return false;
  }
  final host = url.host.toLowerCase();
  if (pinnedDomains.isEmpty) return false;
  for (final domain in pinnedDomains) {
    if (host == domain ||
        host.endsWith('.$domain') ||
        _registeredDomain(host) == domain) {
      return true;
    }
  }
  return false;
}

Set<String> _videoSourceDomains(Map<dynamic, dynamic> data) {
  final result = <String>{};
  final sources = data['videoSources'];
  if (sources is! List) return result;
  for (final source in sources) {
    if (source is! Map) continue;
    final raw = source['url'];
    if (raw is! String) continue;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        _hostIsPrivate(uri.host)) {
      continue;
    }
    result.add(_registeredDomain(uri.host));
  }
  return result;
}

int _languageRank(String? language, String? label, String? target) {
  if (target != null && subtitleLanguageMatchesTarget(language, label, target)) {
    return 1000;
  }
  final raw = (language ?? '').trim().toLowerCase().replaceAll('_', '-');
  final text = '${language ?? ''} ${label ?? ''}'.toLowerCase();
  if (raw.startsWith('zh') ||
      text.contains('中文') ||
      text.contains('中字') ||
      text.contains('chinese') ||
      text.contains('简') ||
      text.contains('繁')) {
    if (target == '繁體中文' || target == '简体中文') return 600;
    // No Chinese target: keep a stable order inside the Chinese family instead
    // of returning one equal score, so the winner does not depend on the order
    // an API happens to list the Chinese tracks in.
    final traditional = raw.contains('hant') ||
        raw.contains('-tw') ||
        raw.contains('-hk') ||
        raw.contains('-mo') ||
        text.contains('繁體') ||
        text.contains('繁体') ||
        text.contains('traditional');
    final simplified = raw.contains('hans') ||
        raw.contains('-cn') ||
        raw.contains('-sg') ||
        text.contains('简体') ||
        text.contains('簡體') ||
        text.contains('simplified');
    if (simplified && !traditional) return 620;
    if (traditional) return 560;
    return 600;
  }
  if (raw == 'en' || raw.startsWith('en-') || text.contains('english') || text.contains('英文')) {
    return 400;
  }
  if (raw == 'ja' || raw == 'jp' || text.contains('日本語') || text.contains('japanese')) {
    return 300;
  }
  if (raw == 'ko' || raw == 'kr' || text.contains('한국어') || text.contains('韩语')) {
    return 200;
  }
  return 100;
}

/// Picks the best textual subtitle track exposed by the embedded player.
MissAvSubtitleTrackChoice? pickMissAvSubtitleTrack(
    List<dynamic> tracks, {String? target}) {
  MissAvSubtitleTrackChoice? best;
  var bestScore = -1;
  var order = 0;
  for (final raw in tracks) {
    if (raw is! Map) {
      order++;
      continue;
    }
    final index = raw['index'];
    if (index is! int || index < 0 || index > 1000) {
      order++;
      continue;
    }
    final label = raw['label'] is String ? raw['label'] as String : '';
    final language = raw['language'] is String ? raw['language'] as String : null;
    final fromEngine = raw['fromEngine'] == true;
    final score = _languageRank(language, label, target) * 1000 - order;
    if (score > bestScore) {
      bestScore = score;
      best = MissAvSubtitleTrackChoice(
          index: index,
          label: label,
          language: language,
          fromEngine: fromEngine);
    }
    order++;
  }
  return best;
}

/// Fetches a translated/official subtitle from getav when the MissAV player
/// exposes no usable text track. Every failure is silent (null).
class MissAvSubtitleSource {
  MissAvSubtitleSource({
    Dio Function(BaseOptions)? dioFactory,
    this.apiHost = 'getav.net',
  }) : _dioFactory = dioFactory;

  final Dio Function(BaseOptions)? _dioFactory;
  final String apiHost;

  Future<MissAvSubtitleFetchResult?> fetchFromGetav(String videoId,
      {String? target, CancelToken? cancelToken}) async {
    final code = missAvSubtitleCode(videoId);
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{1,80}$').hasMatch(code)) {
      return null;
    }
    final base = BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 10),
      followRedirects: false,
      responseType: ResponseType.plain,
      headers: {'User-Agent': webUA, 'Referer': 'https://$apiHost/'},
    );
    final dio = _dioFactory?.call(base) ?? logDio(base);
    if (_dioFactory == null) {
      try {
        await setNetworkProxy();
      } catch (_) {}
    }
    try {
      final api = Uri.https(apiHost, '/api/movies/${Uri.encodeComponent(code)}');
      final response = await dio.getUri<Object?>(api,
          cancelToken: cancelToken,
          options: Options(followRedirects: false, responseType: ResponseType.plain));
      if (response.statusCode != 200) return null;
      final rawBody = response.data;
      Object? decoded = rawBody;
      if (decoded is String) {
        try {
          decoded = jsonDecode(decoded);
        } catch (_) {
          return null;
        }
      }
      if (decoded is! Map) return null;
      final data = Map<dynamic, dynamic>.from(decoded);
      if (!_matchesCode(data, code)) return null;
      final pinned = _videoSourceDomains(data);
      if (pinned.isEmpty) return null;
      final entries = _candidateSubtitles(data['subtitles'], target: target);
      for (final entry in entries) {
        final rawUrl = entry['filePath'];
        if (rawUrl is! String) continue;
        final uri = Uri.tryParse(rawUrl);
        if (uri == null || !_hostAllowed(uri, pinned)) continue;
        final format = '${entry['format'] ?? ''}'.toLowerCase();
        if (!{'vtt', 'srt', 'ass', 'ssa'}.contains(format)) continue;
        try {
          final bytes = await dio.getUri<List<int>>(uri,
              cancelToken: cancelToken,
              options: Options(
                  followRedirects: false,
                  responseType: ResponseType.bytes,
                  headers: {
                    'User-Agent': webUA,
                    'Referer': 'https://$apiHost/'
                  }));
          if (bytes.statusCode != 200) continue;
          final body = bytes.data;
          if (body == null || body.isEmpty) continue;
          final payload = Uint8List.fromList(body);
          if (payload.length > MissAvSubtitle.maxBytes) continue;
          var fileName = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '';
          if (!RegExp(r'\.(?:vtt|srt|ass|ssa)$', caseSensitive: false).hasMatch(fileName)) {
            fileName = '$code.$format';
          }
          final subtitle = MissAvSubtitle.parse(payload, fileName);
          final language =
              entry['language'] is String ? entry['language'] as String : null;
          return MissAvSubtitleFetchResult(subtitle, language);
        } catch (_) {
          continue;
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (_dioFactory == null) dio.close(force: true);
    }
  }

  bool _matchesCode(Map<dynamic, dynamic> data, String code) {
    final want = _normalizeCode(code);
    if (_normalizeCode('${data['id'] ?? ''}') == want) return true;
    final title = '${data['title'] ?? ''}'.toUpperCase();
    final token = RegExp(r'[A-Z][A-Z0-9]*-\d+').firstMatch(title)?.group(0);
    return token != null && _normalizeCode(token) == want;
  }

  List<Map<dynamic, dynamic>> _candidateSubtitles(Object? raw,
      {String? target}) {
    if (raw is! List) return const [];
    final entries = <(Map<dynamic, dynamic>, int)>[];
    for (final value in raw) {
      if (value is! Map) continue;
      final map = Map<dynamic, dynamic>.from(value);
      final format = '${map['format'] ?? ''}'.toLowerCase();
      if (!{'vtt', 'srt', 'ass', 'ssa'}.contains(format)) continue;
      if (map['filePath'] is! String) continue;
      final language =
          map['language'] is String ? map['language'] as String : null;
      final name = map['name'] is String ? map['name'] as String : null;
      final base = _languageRank(language, name, target);
      final verified = map['isVerified'] == true ? 100 : 0;
      final quality = map['qualityScore'] is num
          ? (map['qualityScore'] as num).toInt().clamp(0, 1000)
          : 0;
      entries.add((map, base * 100000 + verified * 1000 + quality));
    }
    entries.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final entry in entries) entry.$1];
  }
}

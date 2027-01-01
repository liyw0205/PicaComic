import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/http_client.dart';

import 'subtitle.dart';
import 'subtitle_source.dart';
import 'subtitle_translation.dart';

/// Which third-party subtitle sites participate in online subtitle search.
///
/// Site-owned subtitles (HLS text tracks / getav) are not gated by these flags
/// and always run first; only when they yield nothing does the player fall back
/// to [SubtitleSiteSearchService].
class SubtitleSiteSettings {
  const SubtitleSiteSettings({
    required this.enabled,
    required this.subtitleCat,
    required this.aiyi1,
    required this.javzimu,
  });

  final bool enabled;
  final bool subtitleCat;
  final bool aiyi1;
  final bool javzimu;

  static SubtitleSiteSettings fromAppData() {
    final s = appdata.settings;
    bool flag(int index, bool fallback) =>
        s.length <= index ? fallback : s[index] == '1';
    return SubtitleSiteSettings(
      enabled: flag(subtitleSitesEnabledSettingIndex, true),
      subtitleCat: flag(subtitleSiteSubtitleCatSettingIndex, true),
      aiyi1: flag(subtitleSiteAiyi1SettingIndex, true),
      javzimu: flag(subtitleSiteJavzimuSettingIndex, false),
    );
  }

  bool get anySiteEnabled =>
      enabled && (subtitleCat || aiyi1 || javzimu);
}

/// One downloadable subtitle entry from a third-party subtitle site.
class SubtitleSiteCandidate {
  const SubtitleSiteCandidate({
    required this.site,
    required this.siteLabel,
    required this.title,
    required this.detailUrl,
    required this.downloadUrl,
    this.language,
    this.sizeBytes = 0,
    this.referer,
  });

  final String site;
  final String siteLabel;
  final String title;

  /// Human page that hosts download links (subtitlecat detail, aiyi1 post).
  /// For javzimu this is the site root and [downloadUrl] is already complete.
  final String detailUrl;
  final String downloadUrl;
  final String? language;
  final int sizeBytes;
  final String? referer;

  String get displayLabel {
    final lang = subtitleSiteLanguageLabel(language);
    return '$siteLabel · $lang · $title';
  }
}

String subtitleSiteLanguageLabel(String? language) {
  switch (language) {
    case 'zh-hans':
      return '简体中文';
    case 'zh':
      return '中文';
    case 'zh-hant':
      return '繁體中文';
    case 'en':
      return '英文';
    case 'ja':
      return '日文';
    case 'ko':
      return '韩文';
    default:
      return '字幕';
  }
}

final _bareCodePattern =
    RegExp(r'^\d{0,5}[A-Z]{2,10}[-_ ]?\d{2,6}$', caseSensitive: false);
final _embeddedCodePattern = RegExp(
    r'(FC2[-_ ]?PPV[-_ ]?\d{4,8}|\d{0,4}[A-Z]{2,10}[-_]\d{2,6}|259LUXU[-_]?\d{2,6}|SIRO[-_]?\d{2,6}|HEYZO[-_]?\d{2,6}|[A-Z]{2,8}[-_]\d{3,6})',
    caseSensitive: false);

String _normalizeCodeKey(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// Extracts a normalized catalogue code (`SSIS-001`, `FC2-PPV-123456`) or null.
String? extractSubtitleSearchCode(String? videoId, [String? videoTitle]) {
  String? fromCandidate(String raw) {
    var cleaned = missAvSubtitleCode(raw).trim();
    cleaned = cleaned
        .replaceAll(RegExp(r'\.(?:mp4|mkv|avi|mov|m4v|ts)$', caseSensitive: false), '')
        .trim();
    if (_bareCodePattern.hasMatch(cleaned)) {
      return _formatBareCode(cleaned);
    }
    return null;
  }

  if (videoId != null && videoId.trim().isNotEmpty) {
    final direct = fromCandidate(videoId);
    if (direct != null) return direct;
  }
  for (final source in [videoId ?? '', videoTitle ?? '']) {
    final match = _embeddedCodePattern.firstMatch(source.toUpperCase());
    if (match != null) {
      final token = match.group(0)!.replaceAll(RegExp(r'[ _]'), '-');
      if (token.startsWith('FC2')) {
        return _formatBareCode(token);
      }
      return fromCandidate(token) ?? token;
    }
  }
  return null;
}

String _formatBareCode(String code) {
  final upper = code.toUpperCase().replaceAll('_', '-');
  if (upper.startsWith('FC2')) {
    final tail = upper.replaceFirst(RegExp(r'^FC2[-_]?PPV?[-_]?', caseSensitive: false), '');
    final digits = tail.replaceAll(RegExp(r'[^0-9]'), '');
    return 'FC2-PPV-$digits';
  }
  final match = RegExp(r'^(\d{0,5}[A-Z]{2,10})-?(\d{2,6})$').firstMatch(upper);
  if (match == null) return upper;
  return '${match.group(1)}-${match.group(2)}';
}

/// Rejects unrelated search results whose title does not carry the code.
bool subtitleTitleMatchesCode(String title, String code) {
  final normCode = _normalizeCodeKey(code);
  if (normCode.isEmpty) return false;
  return _normalizeCodeKey(title).contains(normCode);
}

/// Guesses language from filename / page metadata.
String? guessSubtitleLanguage(String text) {
  final lower = text.toLowerCase();
  if (RegExp(r'zh[-_]tw|zh[-_]hant|繁體|繁体|繁中|chinese \(traditional\)|cht')
      .hasMatch(lower)) {
    return 'zh-hant';
  }
  if (RegExp(r'zh[-_]cn|zh[-_]hans|简体|簡體|简中|中文简体|chinese \(simplified\)|chs|简字')
      .hasMatch(lower)) {
    return 'zh-hans';
  }
  if (RegExp(r'chinese|中文|中字|中文字幕|zh[-_]').hasMatch(lower) ||
      lower.endsWith('-zh') ||
      lower.contains('chinese-subtitle')) {
    return 'zh';
  }
  if (RegExp(r'english|英文|\beng\b|-en\.|_en\.|-en$').hasMatch(lower)) {
    return 'en';
  }
  if (RegExp(r'japanese|日文|日语|\bja\b|-ja\.').hasMatch(lower)) {
    return 'ja';
  }
  if (RegExp(r'korean|韩文|韩语|\bko\b|-ko\.').hasMatch(lower)) {
    return 'ko';
  }
  return null;
}

int _siteLanguageRank(String? language, String? label, String? target) {
  if (target != null &&
      subtitleLanguageMatchesTarget(language, label, target)) {
    return 1000;
  }
  switch (language) {
    case 'zh-hans':
      return 800;
    case 'zh':
      return 700;
    case 'zh-hant':
      return 650;
    case 'en':
      return 400;
    case 'ja':
      return 300;
    case 'ko':
      return 200;
  }
  return 100;
}

/// Parses and sorts candidates: target language first, then Chinese variants,
/// then other languages; larger files break ties for the same language.
List<SubtitleSiteCandidate> rankSubtitleSiteCandidates(
    List<SubtitleSiteCandidate> items, String? target) {
  final scored = <(SubtitleSiteCandidate, int, int)>[];
  for (var i = 0; i < items.length; i++) {
    final c = items[i];
    final rank = _siteLanguageRank(c.language, c.title, target);
    scored.add((c, rank, i));
  }
  scored.sort((a, b) {
    if (a.$2 != b.$2) return b.$2.compareTo(a.$2);
    if (a.$1.sizeBytes != b.$1.sizeBytes) {
      return b.$1.sizeBytes.compareTo(a.$1.sizeBytes);
    }
    return a.$3.compareTo(b.$3);
  });
  return [for (final entry in scored) entry.$1];
}

bool _isPrivateHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' ||
      h == '::1' ||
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

bool _urlAllowed(Uri? uri, {required String sameSiteAs}) {
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      _isPrivateHost(uri.host)) {
    return false;
  }
  final host = uri.host.toLowerCase();
  final baseHost = Uri.parse(sameSiteAs).host.toLowerCase();
  final baseReg = _registeredDomain(baseHost);
  return host == baseHost ||
      host.endsWith('.$baseHost') ||
      host == baseReg ||
      host.endsWith('.$baseReg') ||
      _registeredDomain(host) == baseReg;
}

String _registeredDomain(String host) {
  final parts = host.split('.');
  return parts.length >= 2 ? parts.sublist(parts.length - 2).join('.') : host;
}

/// Downloads URLs are allowed on the originating site's domain or its known
/// file-CDN partners (aiyi1 serves .srt files from a.hinimg.com).
bool _downloadUrlAllowed(Uri? uri, String detailUrl) {
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      _isPrivateHost(uri.host)) {
    return false;
  }
  final host = uri.host.toLowerCase();
  final siteReg = _registeredDomain(Uri.parse(detailUrl).host.toLowerCase());
  final hostReg = _registeredDomain(host);
  if (hostReg == siteReg ||
      host.endsWith('.$siteReg') ||
      host == siteReg) {
    return true;
  }
  if (siteReg == 'aiyi1.com' && hostReg == 'hinimg.com') return true;
  return false;
}

/// Normalizes messy SRT/VTT timing headers (fullwidth colons, `->` arrows,
/// 4-digit fractions, zero-width spaces) without touching dialogue text.
String normalizeSubtitleTimingText(String raw) {
  final cleaned = raw
      .replaceAll('﻿', '')
      .replaceAll('​', '')
      .replaceAll('：', ':')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  return cleaned.split('\n').map((line) {
    if (!line.contains('-->') &&
        !line.contains('->') &&
        !line.contains('—>')) {
      return line;
    }
    final m = RegExp(
            r'^\s*(?:\d+\s+)?(\d{1,3}:\d{1,2}:\d{1,2}(?:[.,:]\d+)?)\s*(?:-->|->|—>|=>)\s*(\d{1,3}:\d{1,2}:\d{1,2}(?:[.,:]\d+)?)(.*)$')
        .firstMatch(line);
    if (m == null) return line;
    String fix(String t) {
      final parts = RegExp(r'^(\d{1,3}:\d{1,2}:\d{1,2})[.,:](\d+)$').firstMatch(t);
      if (parts == null) return t;
      final rawFrac = parts.group(2)!;
      final frac = rawFrac.length > 3 ? rawFrac.substring(0, 3) : rawFrac;
      return '${parts.group(1)},${frac.padRight(3, '0')}';
    }

    return '${fix(m.group(1)!)} --> ${fix(m.group(2)!)}${m.group(3)}';
  }).join('\n');
}

/// Thrown when a third-party site demands human verification (javzimu).
class SubtitleSiteCaptchaException implements Exception {
  const SubtitleSiteCaptchaException(this.siteLabel);
  final String siteLabel;
  @override
  String toString() => '$siteLabel 需要人机验证，已跳过';
}

/// Third-party subtitle search & download client.
///
/// Pure Dart rewrite inspired by the workflow rules of subtitle-matcher
/// (code relevance check, Chinese-first ranking, bounded per-site timeouts and
/// candidate fallback). Never bypasses CAPTCHA or Cloudflare challenges.
class SubtitleSiteSearchService {
  SubtitleSiteSearchService({
    Dio Function(BaseOptions)? dioFactory,
    this.subtitleCatHost = 'www.subtitlecat.com',
    this.aiyi1Host = 'www.aiyi1.com',
    this.javzimuHost = 'javzimu.com',
    this.perSiteTimeout = const Duration(seconds: 15),
    this.overallTimeout = const Duration(seconds: 40),
  }) : _dioFactory = dioFactory;

  final Dio Function(BaseOptions)? _dioFactory;
  final String subtitleCatHost;
  final String aiyi1Host;
  final String javzimuHost;
  final Duration perSiteTimeout;
  final Duration overallTimeout;

  static const maxDownloadBytes = 4 * 1024 * 1024;

  Dio _makeDio(String referer,
      {Duration? connectTimeout, Duration? receiveTimeout}) {
    final base = BaseOptions(
      connectTimeout: connectTimeout ?? perSiteTimeout,
      receiveTimeout: receiveTimeout ?? perSiteTimeout,
      sendTimeout: const Duration(seconds: 10),
      followRedirects: true,
      maxRedirects: 3,
      responseType: ResponseType.plain,
      headers: {
        'User-Agent': webUA,
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        'Referer': referer,
      },
    );
    final dio = _dioFactory?.call(base) ?? logDio(base);
    if (_dioFactory == null) {
      // Best-effort proxy attach; failures surface per-request and are caught.
      unawaited(setNetworkProxy().catchError((_) {}));
    }
    return dio;
  }

  Future<List<SubtitleSiteCandidate>> search(
    String rawCode, {
    String? target,
    SubtitleSiteSettings? settings,
    CancelToken? cancelToken,
  }) async {
    final cfg = settings ?? SubtitleSiteSettings.fromAppData();
    if (!cfg.anySiteEnabled) return const [];
    final code = extractSubtitleSearchCode(rawCode) ?? rawCode.trim();
    if (code.isEmpty || code.length > 40) return const [];

    final tasks = <Future<List<SubtitleSiteCandidate>>>[];
    if (cfg.subtitleCat) {
      tasks.add(_guardSite(() => _searchSubtitleCat(code, cancelToken)));
    }
    if (cfg.aiyi1) {
      tasks.add(_guardSite(() => _searchAiyi1(code, cancelToken)));
    }
    if (cfg.javzimu) {
      tasks.add(_guardSite(() => _searchJavzimu(code, cancelToken)));
    }
    if (tasks.isEmpty) return const [];

    final collected = <SubtitleSiteCandidate>[];
    final completer = Completer<void>();
    var remaining = tasks.length;
    for (final future in tasks) {
      future.then((items) {
        collected.addAll(items);
      }).catchError((_) {}).whenComplete(() {
        remaining--;
        if (remaining == 0 && !completer.isCompleted) completer.complete();
      });
    }
    await Future.any([completer.future, Future<void>.delayed(overallTimeout)]);
    return rankSubtitleSiteCandidates(collected, target).take(12).toList();
  }

  Future<List<SubtitleSiteCandidate>> _guardSite(
      Future<List<SubtitleSiteCandidate>> Function() body) async {
    try {
      return await body().timeout(perSiteTimeout);
    } on TimeoutException {
      return const [];
    } on SubtitleSiteCaptchaException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _getText(Dio dio, Uri url,
      {CancelToken? cancelToken, String accept = '*/*'}) async {
    try {
      final res = await dio.getUri<Object?>(url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            followRedirects: true,
            headers: {'Accept': accept},
            validateStatus: (code) => code != null && code >= 200 && code < 400,
          ));
      final data = res.data;
      if (data is String) return data;
      if (data is List<int>) return utf8.decode(data, allowMalformed: true);
      return data?.toString();
    } catch (_) {
      return null;
    } finally {
      if (_dioFactory == null) dio.close(force: true);
    }
  }

  Future<List<SubtitleSiteCandidate>> _searchSubtitleCat(
      String code, CancelToken? cancelToken) async {
    final root = 'https://$subtitleCatHost/';
    final dio = _makeDio(root);
    final body = await _getText(
        dio,
        Uri.https(subtitleCatHost, '/index.php', {'search': code}),
        cancelToken: cancelToken);
    if (body == null || _looksLikeChallenge(body)) return const [];
    final doc = html.parse(body);
    final out = <SubtitleSiteCandidate>[];
    final seen = <String>{};
    for (final row in doc.querySelectorAll('tr')) {
      final anchor = row.querySelector('a[href*="/subs/"], a[href^="subs/"]');
      if (anchor == null) continue;
      final href = anchor.attributes['href'] ?? '';
      if (!href.contains('.html')) continue;
      final pageText = row.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final title = anchor.text.trim().isEmpty
          ? pageText.split(' Size ').first.trim()
          : anchor.text.trim();
      if (!subtitleTitleMatchesCode('$title $pageText', code)) continue;
      final uri = Uri.parse(root).resolve(href);
      if (!_urlAllowed(uri, sameSiteAs: root) || !seen.add(uri.toString())) {
        continue;
      }
      final size = _parseSizeBytes(pageText);
      out.add(SubtitleSiteCandidate(
        site: 'subtitlecat',
        siteLabel: 'subtitlecat',
        title: title.isEmpty ? code : title,
        detailUrl: uri.toString(),
        downloadUrl: '',
        // The anchor often has no language token (e.g. `CAWB-086-C(Transub.cc)`),
        // while the row text says "(translated from Chinese)". Without the row
        // fallback the candidate scores as unknown and loses to an entry whose
        // anchor does name its language.
        language: guessSubtitleLanguage(title) ??
            guessSubtitleLanguage(pageText),
        sizeBytes: size,
        referer: root,
      ));
      if (out.length >= 8) break;
    }
    return out;
  }

  Future<List<SubtitleSiteCandidate>> _searchAiyi1(
      String code, CancelToken? cancelToken) async {
    final root = 'https://$aiyi1Host/';
    final dio = _makeDio(root);
    final body = await _getText(
        dio, Uri.https(aiyi1Host, '/', {'s': code}),
        cancelToken: cancelToken);
    if (body == null || _looksLikeChallenge(body)) return const [];
    final doc = html.parse(body);
    final out = <SubtitleSiteCandidate>[];
    final seen = <String>{};
    for (final article in doc.querySelectorAll('article')) {
      final anchor = article.querySelector('h2 a[href], h3 a[href]') ??
          article.querySelector('a.title-animation-underline');
      if (anchor == null) continue;
      final href = anchor.attributes['href'] ?? '';
      final title = anchor.text.trim();
      if (title.isEmpty || !subtitleTitleMatchesCode(title, code)) continue;
      final uri = Uri.parse(href.startsWith('http') ? href : '').hasScheme
          ? Uri.parse(href)
          : Uri.parse(root).resolve(href);
      if (!_urlAllowed(uri, sameSiteAs: root) || !seen.add(uri.toString())) {
        continue;
      }
      final text = article.text.replaceAll(RegExp(r'\s+'), ' ');
      final excerpt = article.querySelector('.excerpt')?.text ?? text;
      final lang = guessSubtitleLanguage(excerpt) ?? guessSubtitleLanguage(title);
      final formatMatch =
          RegExp(r'字幕格式：\s*([A-Za-z]+)', caseSensitive: false).firstMatch(excerpt);
      final format = formatMatch?.group(1)?.toLowerCase() ?? 'srt';
      if (!{'srt', 'ass', 'ssa', 'vtt'}.contains(format)) continue;
      out.add(SubtitleSiteCandidate(
        site: 'aiyi1',
        siteLabel: 'aiyi1',
        title: title,
        detailUrl: uri.toString(),
        downloadUrl: '',
        language: lang,
        sizeBytes: 0,
        referer: uri.toString(),
      ));
      if (out.length >= 8) break;
    }
    return out;
  }

  Future<List<SubtitleSiteCandidate>> _searchJavzimu(
      String code, CancelToken? cancelToken) async {
    final root = 'https://$javzimuHost/';
    final dio = _makeDio(root);
    Response<Object?>? res;
    try {
      res = await dio.getUri<Object?>(
          Uri.https(javzimuHost, '/api/search', {'name': code}),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: {'Accept': 'application/json'},
          ));
    } on DioException catch (e) {
      final data = e.response?.data;
      if (e.response?.statusCode == 403 || data != null) {
        if (_javzimuCaptcha(data)) {
          throw const SubtitleSiteCaptchaException('javzimu');
        }
      }
      return const [];
    } finally {
      if (_dioFactory == null) dio.close(force: true);
    }
    final raw = res.data;
    final text = raw is String
        ? raw
        : raw is List<int>
            ? utf8.decode(raw, allowMalformed: true)
            : '';
    if (_javzimuCaptcha(text)) {
      throw const SubtitleSiteCaptchaException('javzimu');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const [];
    }
    if (decoded is! Map) return const [];
    final map = Map<dynamic, dynamic>.from(decoded);
    if (map['turnstile_required'] == true ||
        map['captcha_required'] == true ||
        map['captcha_blocked'] == true) {
      throw const SubtitleSiteCaptchaException('javzimu');
    }
    final data = map['data'];
    if (data is! List) return const [];
    final out = <SubtitleSiteCandidate>[];
    for (final item in data.take(10)) {
      if (item is! Map) continue;
      final m = Map<dynamic, dynamic>.from(item);
      final name = '${m['name'] ?? ''}'.trim();
      if (name.isEmpty || !subtitleTitleMatchesCode(name, code)) continue;
      final ext = '${m['ext'] ?? 'srt'}'.toLowerCase().replaceAll('.', '');
      if (!{'srt', 'ass', 'ssa', 'vtt'}.contains(ext)) continue;
      final cid = m['cid'];
      if (cid == null || '$cid'.isEmpty) continue;
      final q = <String, String>{
        'cid': '$cid',
        'ext': ext,
        'name': name,
        if (m['_ts'] != null && '${m['_ts']}' != '0') '_ts': '${m['_ts']}',
        if (m['_sig'] != null && '${m['_sig']}'.isNotEmpty)
          '_sig': '${m['_sig']}',
      };
      out.add(SubtitleSiteCandidate(
        site: 'javzimu',
        siteLabel: 'javzimu',
        title: name,
        detailUrl: root,
        downloadUrl:
            Uri.https(javzimuHost, '/api/download', q).toString(),
        language: guessSubtitleLanguage(name) ?? 'zh-hans',
        referer: root,
      ));
    }
    return out;
  }

  /// Searches enabled subtitle sites and tries downloading the top candidates
  /// in rank order until one parses cleanly. Returns null when disabled or none
  /// of the candidates succeed. Failures are silent and never block playback.
  Future<MissAvSubtitleFetchResult?> fetchBest(
    String code, {
    String? title,
    String? target,
    SubtitleSiteSettings? settings,
    CancelToken? cancelToken,
  }) async {
    final extracted = extractSubtitleSearchCode(code, title);
    if (extracted == null) return null;
    List<SubtitleSiteCandidate> candidates;
    try {
      candidates = await search(extracted,
          target: target, settings: settings, cancelToken: cancelToken);
    } catch (_) {
      return null;
    }
    for (final candidate in candidates.take(5)) {
      if (cancelToken?.isCancelled == true) return null;
      try {
        final fetched = await download(candidate,
            target: target, cancelToken: cancelToken);
        if (fetched != null) return fetched;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  bool _javzimuCaptcha(Object? data) {
    if (data is Map) {
      return data['turnstile_required'] == true ||
          data['captcha_required'] == true ||
          data['captcha_blocked'] == true;
    }
    final text = '$data';
    if (!text.contains('captcha_required') &&
        !text.contains('turnstile_required') &&
        !text.contains('captcha_blocked')) {
      return false;
    }
    try {
      final decoded = jsonDecode(text);
      return _javzimuCaptcha(decoded);
    } catch (_) {
      return false;
    }
  }

  bool _looksLikeChallenge(String body) {
    final head = body.length > 6000 ? body.substring(0, 6000) : body;
    return head.contains('Just a moment...') &&
        (head.contains('cf-chl') || head.contains('challenge-platform'));
  }

  int _parseSizeBytes(String text) {
    final match = RegExp(r'Size\s+([0-9.]+)\s*(KB|MB|B)', caseSensitive: false)
        .firstMatch(text);
    if (match == null) return 0;
    final n = double.tryParse(match.group(1)!) ?? 0;
    switch (match.group(2)!.toUpperCase()) {
      case 'MB':
        return (n * 1024 * 1024).round();
      case 'KB':
        return (n * 1024).round();
      default:
        return n.round();
    }
  }

  /// Downloads a candidate and returns parsed cues + detected language.
  ///
  /// For candidates without a direct URL ([SubtitleSiteCandidate.downloadUrl]
  /// empty), resolves the detail page and picks the best language `.srt`/`.ass`
  /// link for [target], trying up to 3 links if downloads fail.
  Future<MissAvSubtitleFetchResult?> download(
    SubtitleSiteCandidate candidate, {
    String? target,
    CancelToken? cancelToken,
  }) async {
    final detailUri = Uri.tryParse(candidate.detailUrl);
    if (detailUri == null ||
        !_urlAllowed(detailUri, sameSiteAs: candidate.detailUrl)) {
      return null;
    }
    final detailUriNonNull = detailUri;
    final links = <(Uri, String?)>[];
    if (candidate.downloadUrl.isNotEmpty) {
      final u = Uri.tryParse(candidate.downloadUrl);
      if (_downloadUrlAllowed(u, candidate.detailUrl)) {
        links.add((u!, candidate.language));
      }
    } else {
      links.addAll(await _resolveDetailLinks(candidate, detailUriNonNull, target,
          cancelToken: cancelToken));
    }
    if (links.isEmpty) return null;

    for (final (link, lang) in links.take(5)) {
      if (cancelToken?.isCancelled == true) return null;
      final result = await _downloadLink(link, detailUriNonNull, candidate.site,
          candidate.title, lang, cancelToken);
      if (result != null) return result;
    }
    return null;
  }

  Future<List<(Uri, String?)>> _resolveDetailLinks(
      SubtitleSiteCandidate candidate,
      Uri detailUri,
      String? target,
      {CancelToken? cancelToken}) async {
    final dio = _makeDio(candidate.detailUrl);
    final body = await _getText(dio, detailUri,
        cancelToken: cancelToken, accept: 'text/html,*/*');
    if (body == null || _looksLikeChallenge(body)) return const [];

    if (candidate.site == 'aiyi1') {
      // Verify post title still matches the code when possible.
      final doc = html.parse(body);
      final pageTitle = doc.querySelector('h1')?.text ?? '';
      if (pageTitle.isNotEmpty) {
        final code = extractSubtitleSearchCode(candidate.title);
        if (code != null && !subtitleTitleMatchesCode(pageTitle, code)) {
          return const [];
        }
      }
      final found = <(Uri, String?, int)>[];
      final seen = <String>{};
      for (final a in doc.querySelectorAll('a[href]')) {
        final href = a.attributes['href'] ?? '';
        final cleanHref = href.split('#').first.split('?').first.toLowerCase();
        final label = a.text.trim();
        final isDownloadLabel = label.contains('下载字幕') ||
            label.contains('下载') && cleanHref.contains('.');
        if (!isDownloadLabel) continue;
        final u = detailUri.resolve(href);
      if (!_downloadUrlAllowed(u, candidate.detailUrl)) continue;
        if (!RegExp(r'\.(srt|ass|ssa|vtt)$', caseSensitive: false)
            .hasMatch(u.path)) {
          continue;
        }
        final lang = guessSubtitleLanguage(u.pathSegments.last) ??
            guessSubtitleLanguage(label) ??
            candidate.language;
        final sizeMatch =
            RegExp(r'([0-9.]+)\s*(KB|MB)', caseSensitive: false).firstMatch(label);
        var size = 0;
        if (sizeMatch != null) {
          final n = double.tryParse(sizeMatch.group(1)!) ?? 0;
          size = (n * (sizeMatch.group(2)!.toUpperCase() == 'MB' ? 1048576 : 1024))
              .round();
        }
        if (seen.add(u.toString())) {
          found.add((u, lang, _siteLanguageRank(lang, label, target) + size ~/ 2048));
        }
      }
      found.sort((a, b) => b.$3.compareTo(a.$3));
      return [for (final e in found.take(3)) (e.$1, e.$2)];
    }

    // subtitlecat: language blocks `id="download_<code>"` or `-orig.srt`.
    final doc = html.parse(body);
    final found = <(Uri, String?, int)>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[href]')) {
      final id = a.attributes['id'] ?? '';
      final href = a.attributes['href'] ?? '';
      if (!id.startsWith('download_') && !href.endsWith('.srt')) continue;
      if (!href.toLowerCase().contains('.srt')) continue;
      final u = detailUri.resolve(href);
      if (!_urlAllowed(u, sameSiteAs: candidate.detailUrl)) continue;
      if (!seen.add(u.toString())) continue;
      String? lang;
      var explicitBoost = 0;
      if (id.startsWith('download_')) {
        final code = id.substring(9);
        switch (code.toLowerCase()) {
          case 'zh-cn':
            lang = 'zh-hans';
            break;
          case 'zh-tw':
            lang = 'zh-hant';
            break;
          case 'zh':
            lang = 'zh';
            break;
          case 'en':
            lang = 'en';
            break;
          case 'ja':
            lang = 'ja';
            break;
          case 'ko':
            lang = 'ko';
            break;
          default:
            lang = 'other';
        }
        explicitBoost = 40;
      } else if (u.path.toLowerCase().endsWith('-orig.srt')) {
        lang = candidate.language ?? 'orig';
      } else {
        continue;
      }
      // When a subtitlecat entry is named e.g. `...-en` and its original
      // language is English, prefer orig over machine-translated Chinese.
      final isMachineTranslatedToTarget = lang == 'zh-hans' &&
          candidate.language != null &&
          candidate.language != 'zh' &&
          !candidate.language!.startsWith('zh');
      final score = _siteLanguageRank(
                  lang == 'orig' ? candidate.language : lang,
                  candidate.title,
                  target) -
              (isMachineTranslatedToTarget ? 120 : 0) +
          explicitBoost -
          (lang == 'orig' ? 80 : 0);
      found.add((u, lang == 'orig' ? candidate.language : lang, score));
    }
    found.sort((a, b) => b.$3.compareTo(a.$3));
    return [for (final e in found.take(4)) (e.$1, e.$2)];
  }

  Future<MissAvSubtitleFetchResult?> _downloadLink(
      Uri link,
      Uri detailUri,
      String site,
      String title,
      String? language,
      CancelToken? cancelToken) async {
    final referer = detailUri.toString();
    final dio = _makeDio(referer,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 30));
    try {
      final res = await dio.getUri<Object?>(link,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.bytes,
            followRedirects: true,
            maxRedirects: 3,
            validateStatus: (code) => code != null && code >= 200 && code < 400,
          ));
      final body = res.data;
      Uint8List? bytes;
      if (body is Uint8List) {
        bytes = body;
      } else if (body is List<int>) {
        bytes = Uint8List.fromList(body);
      } else if (body is String) {
        bytes = Uint8List.fromList(utf8.encode(body));
      }
      if (bytes == null ||
          bytes.isEmpty ||
          bytes.length > maxDownloadBytes) {
        return null;
      }
      // Guard against HTML captcha / error pages served with HTTP 200.
      final prefix = utf8.decode(bytes.take(200).toList(), allowMalformed: true);
      if (prefix.trimLeft().toLowerCase().startsWith('<!doctype html') ||
          prefix.trimLeft().toLowerCase().startsWith('<html')) {
        return null;
      }
      var fileName = link.pathSegments.isNotEmpty ? link.pathSegments.last : '';
      fileName = Uri.decodeComponent(fileName);
      if (!RegExp(r'\.(srt|vtt|ass|ssa)$', caseSensitive: false)
          .hasMatch(fileName)) {
        fileName = '$title.srt';
      }
      final normalized = normalizeSubtitleTimingText(
          MissAvSubtitle.decodeTextForNormalize(bytes));
      final subtitle = MissAvSubtitle.parse(
          Uint8List.fromList(utf8.encode(normalized)), fileName);
      return MissAvSubtitleFetchResult(
          MissAvSubtitle(subtitle.name, subtitle.cues), language);
    } catch (_) {
      return null;
    } finally {
      if (_dioFactory == null) dio.close(force: true);
    }
  }
}

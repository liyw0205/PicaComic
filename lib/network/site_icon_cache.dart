import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../foundation/app.dart';
import '../foundation/def.dart';
import '../foundation/log.dart';

class SiteIconHttpResponse {
  const SiteIconHttpResponse(
      {required this.statusCode, required this.bytes, this.contentType = ''});

  final int statusCode;
  final List<int> bytes;
  final String contentType;
}

typedef SiteIconHttpGet = Future<SiteIconHttpResponse> Function(
    Uri url, CancelToken cancelToken);

/// Downloads and caches site icons for edge verification buttons.
///
/// Every candidate payload is checked with real image header decoders before
/// being written to disk, so HTML/Cloudflare error pages can never be cached as
/// icons. Failures simply return null so callers keep the shield placeholder.
class SiteIconCache {
  SiteIconCache({SiteIconHttpGet? httpGet, Directory? cacheDirectory})
      : _httpGet = httpGet ?? _dioGet,
        _cacheDirectory = cacheDirectory;

  static final shared = SiteIconCache();

  final SiteIconHttpGet _httpGet;
  final Directory? _cacheDirectory;
  final _memory = <String, Future<Uint8List?>>{};

  static const maxIconBytes = 1024 * 1024;

  static bool isValidIconBytes(List<int> bytes) {
    if (bytes.length < 32 || bytes.length > maxIconBytes) return false;
    bool starts(List<int> header) {
      if (bytes.length < header.length) return false;
      for (var i = 0; i < header.length; i++) {
        if (bytes[i] != header[i]) return false;
      }
      return true;
    }

    const png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    const jpeg = [0xFF, 0xD8, 0xFF];
    const gif87 = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61];
    const gif89 = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61];
    const ico = [0x00, 0x00, 0x01, 0x00];
    const bmp = [0x42, 0x4D];
    if (starts(png) ||
        starts(jpeg) ||
        starts(gif87) ||
        starts(gif89) ||
        starts(ico) ||
        starts(bmp)) {
      return true;
    }
    if (starts([0x52, 0x49, 0x46, 0x46]) &&
        bytes.length >= 12 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  Future<Uint8List?> load(String originOrUrl) {
    final uri = Uri.tryParse(originOrUrl.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return Future.value();
    }
    final origin = uri.origin;
    return _memory.putIfAbsent(origin, () => _load(origin));
  }

  Directory get _dir =>
      _cacheDirectory ?? Directory('${App.cachePath}/site_icons');

  File _cacheFile(String origin) {
    final name = origin.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File('${_dir.path}/$name.icon');
  }

  Future<Uint8List?> _load(String origin) async {
    try {
      final file = _cacheFile(origin);
      if (await file.exists()) {
        final cached = await file.readAsBytes();
        if (isValidIconBytes(cached)) return cached;
        try {
          await file.delete();
        } catch (_) {}
      }
    } catch (_) {
      // Disk cache is best-effort.
    }

    final base = Uri.parse('$origin/');
    final favicon = await _fetchValidated(base.resolve('favicon.ico'));
    if (favicon != null) {
      await _saveAtomically(origin, favicon);
      return favicon;
    }

    for (final candidate in await _homepageIconUrls(base)) {
      final bytes = await _fetchValidated(candidate);
      if (bytes != null) {
        await _saveAtomically(origin, bytes);
        return bytes;
      }
    }
    return null;
  }

  Future<Uint8List?> _fetchValidated(Uri url) async {
    if (url.scheme != 'http' && url.scheme != 'https') return null;
    try {
      final response = await _httpGet(url, CancelToken());
      if (response.statusCode != 200) return null;
      final bytes = response.bytes;
      if (!isValidIconBytes(bytes)) return null;
      return Uint8List.fromList(bytes);
    } catch (error) {
      Log.info('SiteIcon', 'Icon fetch failed: ${url.host}');
      return null;
    }
  }

  Future<List<Uri>> _homepageIconUrls(Uri base) async {
    try {
      final response = await _httpGet(base, CancelToken());
      if (response.statusCode != 200) return const [];
      final bytes = response.bytes;
      if (bytes.isEmpty || bytes.length > 512 * 1024) return const [];
      final body = utf8.decode(bytes, allowMalformed: true);
      if (!response.contentType.contains('html') &&
          !body.trimLeft().startsWith('<')) {
        return const [];
      }
      final urls = <Uri>[];
      final tags = RegExp(r'<link\b[^>]*>', caseSensitive: false)
          .allMatches(body)
          .map((m) => m.group(0)!);
      for (final tag in tags) {
        final rel = _attr(tag, 'rel')?.toLowerCase() ?? '';
        if (!rel.contains('icon')) continue;
        final href = _attr(tag, 'href')?.trim();
        if (href == null || href.isEmpty) continue;
        final uri = base.resolve(href);
        if ((uri.scheme == 'http' || uri.scheme == 'https') &&
            !urls.contains(uri)) {
          urls.add(uri);
          if (urls.length >= 2) break;
        }
      }
      return urls;
    } catch (_) {
      return const [];
    }
  }

  static String? _attr(String tag, String name) {
    final match = RegExp(
      '''\\b$name\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))''',
      caseSensitive: false,
    ).firstMatch(tag);
    return match?.group(1) ?? match?.group(2) ?? match?.group(3);
  }

  Future<void> _saveAtomically(String origin, List<int> bytes) async {
    try {
      await _dir.create(recursive: true);
      final target = _cacheFile(origin);
      final temp =
          File('${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);
    } catch (error) {
      Log.info('SiteIcon', 'Icon cache write failed');
    }
  }

  static Future<SiteIconHttpResponse> _dioGet(
      Uri url, CancelToken cancelToken) async {
    final dio = Dio(BaseOptions(
      responseType: ResponseType.bytes,
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      followRedirects: true,
      maxRedirects: 3,
      headers: {
        'User-Agent': webUA,
        'Accept': 'image/avif,image/webp,image/png,image/*,*/*;q=0.5',
      },
      validateStatus: (status) => status != null && status < 600,
    ));
    try {
      final response =
          await dio.get<List<int>>(url.toString(), cancelToken: cancelToken);
      final data = response.data ?? const <int>[];
      return SiteIconHttpResponse(
        statusCode: response.statusCode ?? 0,
        bytes: data,
        contentType: response.headers.value('content-type') ?? '',
      );
    } finally {
      dio.close(force: true);
    }
  }
}

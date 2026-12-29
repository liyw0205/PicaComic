import 'dart:async';

import 'package:dio/dio.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/source_network_policy.dart';

void rememberVerifiedUserAgent(Uri uri, String userAgent) {
  final value = userAgent.trim();
  if (value.isNotEmpty) {
    unawaited(saveCloudflareUserAgent(uri, value));
  }
}

String? verifiedUserAgentFor(Uri uri) => verifiedBrowserUserAgentInMemory(uri);

final _warmedOrigins = <String>{};

/// Warm the in-memory UA from preferences at most once per origin in a process.
Future<String?> loadVerifiedUserAgent(Uri uri) async {
  final cached = verifiedBrowserUserAgentInMemory(uri);
  if (cached != null) return cached;
  if (!_warmedOrigins.add(uri.origin)) return null;
  return savedCloudflareUserAgent(uri);
}

/// Error raised for media transport failures with a short, credential-free
/// reason suitable for logs and the download page.
class VideoTransportException implements Exception {
  const VideoTransportException(this.summary,
      {this.statusCode, this.cloudflare = false});

  final String summary;
  final int? statusCode;
  final bool cloudflare;

  @override
  String toString() => 'VideoTransportException($summary)';
}

String describeVideoDownloadFailure(Object? error, {String fallback = '下载失败'}) {
  if (error is VideoTransportException) {
    return error.cloudflare ? '需 CF 验证后重试' : error.summary;
  }
  if (error is CloudflareException) return '需 CF 验证后重试';
  if (error is DioException) {
    if (error.type == DioExceptionType.cancel) return '下载已取消';
    final status = error.response?.statusCode;
    final isChallenge =
        error.response?.headers.value('cf-mitigated') == 'challenge';
    if (status != null) {
      return isChallenge ? '需 CF 验证后重试' : 'HTTP $status 失败';
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return '网络请求超时';
    }
    return '网络连接失败';
  }
  if (error is FormatException) {
    final msg = error.message;
    if (msg.length <= 24 && !msg.contains('http')) return msg;
  }
  return fallback;
}

/// Shared CookieJar + verified-UA interceptors for HLS playlists and segments.
/// Browser-compatible CORS headers for HLS cross-site subresource requests.
/// Surrit's WAF blocks direct-navigation requests (`Sec-Fetch-Site: none`) that
/// lack `Origin` and `Sec-Fetch-*`, even when Referer is present.
Map<String, String> hlsCrossSiteHeaders({
  required String sourceOrigin,
  String? userAgent,
  String? targetUrl,
}) {
  final originUri = Uri.tryParse(sourceOrigin);
  final cleanOrigin = originUri == null
      ? sourceOrigin.replaceAll(RegExp(r'/+$'), '')
      : originUri.origin;
  final targetUri = targetUrl == null ? null : Uri.tryParse(targetUrl);
  final isCrossSite = targetUri == null ||
      targetUri.scheme != 'https' ||
      targetUri.host != originUri?.host;
  final headers = <String, String>{
    'Origin': cleanOrigin,
    'Referer': '$cleanOrigin/',
    'Accept': '*/*',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Sec-Fetch-Dest': 'empty',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Site': isCrossSite ? 'cross-site' : 'same-origin',
  };
  if (userAgent != null && userAgent.trim().isNotEmpty) {
    headers['User-Agent'] = userAgent.trim();
  }
  return headers;
}

void attachVideoSessionInterceptors(Dio dio,
    {Set<String> challengeHosts = const {}}) {
  final jar = SingleInstanceCookieJar.instance;
  if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
  dio.interceptors.add(_VideoSessionHeaderInterceptor());
  dio.interceptors.add(CloudflareInterceptor(challengeHosts: challengeHosts));
}

class _VideoSessionHeaderInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (options.extra['videoCleanCookies'] == true) {
      options.headers.removeWhere((key, _) => key.toLowerCase() == 'cookie');
    }
    var verified = verifiedUserAgentFor(options.uri);
    if (verified == null) {
      final referer = options.headers.entries
          .where((e) => e.key.toLowerCase() == 'referer')
          .map((e) => e.value.toString())
          .firstOrNull;
      final refUri = referer == null ? null : Uri.tryParse(referer);
      if (refUri != null && refUri.scheme == 'https') {
        verified = verifiedUserAgentFor(refUri);
      }
    }
    if (verified != null) {
      options.headers
          .removeWhere((key, _) => key.toLowerCase() == 'user-agent');
      options.headers['User-Agent'] = verified;
    } else {
      // Warm lazily from preferences (for CDN URLs, warm the site origin).
      unawaited(loadVerifiedUserAgent(options.uri).catchError((_) => null));
    }
    handler.next(options);
  }
}

Future<Dio> createVideoSessionDio({
  required Map<String, String> headers,
  Set<String> challengeHosts = const {},
  Duration connectTimeout = const Duration(seconds: 15),
  Duration receiveTimeout = const Duration(seconds: 25),
}) async {
  final merged = Map<String, String>.from(headers);
  final explicitUA = merged.entries
      .where((e) => e.key.toLowerCase() == 'user-agent')
      .map((e) => e.value)
      .firstOrNull;
  if (explicitUA != null && explicitUA.trim().isNotEmpty) {
    merged.removeWhere((key, _) => key.toLowerCase() == 'user-agent');
    merged['User-Agent'] = explicitUA.trim();
  }
  final dio = logDio(BaseOptions(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      responseType: ResponseType.plain,
      headers: merged));
  attachVideoSessionInterceptors(dio, challengeHosts: challengeHosts);
  return dio;
}

List<Uri> surritPlaylistCandidates(Uri url) {
  final host = url.host.toLowerCase();
  if (host != 'surrit.com' && host != 'c.surrit.com') return [url];
  final altHost = host == 'surrit.com' ? 'c.surrit.com' : 'surrit.com';
  return [url, url.replace(host: altHost)];
}

/// Fetch a text playlist with session cookies, verified UA and shared tiered retry.
Future<String> fetchVideoPlaylist({
  required Uri url,
  required Map<String, String> headers,
  required CancelToken cancelToken,
  Set<String> challengeHosts = const {},
  String? sourceKey,
  String? sourceOrigin,
  Future<String?> Function()? browserFallback,
  Future<void> Function(Duration)? delay,
}) async {
  final policy = SourceNetworkPolicy.instance;
  final dio = await createVideoSessionDio(
      headers: headers, challengeHosts: challengeHosts);
  final candidates = surritPlaylistCandidates(url);
  try {
    for (var candidateIndex = 0;
        candidateIndex < candidates.length;
        candidateIndex++) {
      final candidate = candidates[candidateIndex];
      for (var attempt = 0;; attempt++) {
        if (cancelToken.isCancelled) {
          throw DioException(
              requestOptions: RequestOptions(path: candidate.toString()),
              type: DioExceptionType.cancel);
        }
        // WAF防盗链 often rejects stale or irrelevant cookies on cross-site CDN
        // requests; once an attempt fails, retry a clean header-only request.
        final cleanCookies = sourceOrigin != null && attempt >= 1;
        try {
          final response = await dio.get<String>(candidate.toString(),
              cancelToken: cancelToken,
              options: Options(responseType: ResponseType.plain, extra: {
                'requestCategory': 'play',
                if (sourceKey != null) 'sourceKey': sourceKey,
                if (cleanCookies) 'videoCleanCookies': true,
              }, headers: {
                ...headers,
                if (cleanCookies) 'Cookie': '',
              }));
          final body = response.data ?? '';
          if (body.length > 8 * 1024 * 1024) {
            throw const VideoTransportException('播放列表内容异常');
          }
          if (isCloudflareChallengePage(body, response.statusCode) ||
              response.headers.value('cf-mitigated') == 'challenge') {
            final decision = policy.classifyPageRetry(
              statusCode: response.statusCode ?? 403,
              challengeHeader: true,
              attempt: attempt,
            );
            if (decision.retry && !cancelToken.isCancelled) {
              await (delay ?? Future<void>.delayed)(decision.delay);
              continue;
            }
            throw const VideoTransportException('Cloudflare 验证未通过，请在详情页完成验证后重试',
                statusCode: 403, cloudflare: true);
          }
          return body;
        } on DioException catch (error) {
          final status = error.response?.statusCode;
          final headerChallenge =
              error.response?.headers.value('cf-mitigated') == 'challenge';
          final decision = policy.classifyPageRetry(
            statusCode: status ?? (error is CloudflareException ? 403 : null),
            error: (status == null && error is! CloudflareException)
                ? error
                : null,
            body: error.response?.data is String
                ? error.response!.data as String
                : null,
            challengeHeader: headerChallenge || error is CloudflareException,
            attempt: attempt,
          );
          if (!decision.retry || cancelToken.isCancelled) {
            final nextCandidate = candidateIndex + 1 < candidates.length;
            if (nextCandidate) break;
            if (browserFallback != null && !cancelToken.isCancelled) {
              try {
                final fallbackBody = await browserFallback();
                if (fallbackBody != null && fallbackBody.trim().isNotEmpty) {
                  return fallbackBody;
                }
              } catch (_) {}
            }
            if (headerChallenge || error is CloudflareException) {
              throw const VideoTransportException(
                  'Cloudflare 验证未通过，请在详情页完成验证后重试',
                  statusCode: 403,
                  cloudflare: true);
            }
            rethrow;
          }
          await (delay ?? Future<void>.delayed)(decision.delay);
        }
      }
    }
    throw const VideoTransportException('播放列表请求失败');
  } finally {
    dio.close(force: true);
  }
}

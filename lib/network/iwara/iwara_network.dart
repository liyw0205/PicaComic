import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'browser_fetch.dart';
import 'models.dart';
import 'parser.dart';
import 'tags.dart';

typedef IwaraJsonLoader = Future<Res<String>> Function(
    Uri uri, Map<String, String> headers, CancelToken? cancelToken);

/// Public browsing and playback for iwara.tv.
///
/// Listing and detail requests use the JSON API; playback needs a second,
/// signed request to the returned `fileUrl` before any stream URL exists.
class IwaraNetwork implements VideoPlaybackSource {
  IwaraNetwork()
      : _source = ComicSource.find(iwaraKey),
        _epoch = ComicSource.find(iwaraKey)?.requestEpoch.value,
        _guarded = true,
        _loader = _loadJson;

  @visibleForTesting
  IwaraNetwork.withLoader(IwaraJsonLoader loader)
      : _source = null,
        _epoch = null,
        _guarded = false,
        _loader = loader;

  final IwaraJsonLoader _loader;
  final ComicSource? _source;
  final int? _epoch;
  final bool _guarded;

  static const apiUrl = iwaraApiUrl;
  static const unavailableMessage = '漫画源已关闭或已变更';
  static const pageSize = 32;

  ComicSource? get source => _source;

  @override
  Listenable? get availabilityChanges => _source?.requestEpoch;

  @override
  bool get isAvailable =>
      !_guarded ||
      _source != null &&
          _source.key == iwaraKey &&
          appdata.appSettings.isComicSourceEnabled(iwaraKey) &&
          identical(ComicSource.find(iwaraKey), _source) &&
          _source.requestEpoch.value == _epoch;

  @override
  String get referer => '$iwaraBaseUrl/';

  @override
  bool acceptsVideoId(String id) => isIwaraId(id);

  @override
  String playbackIdentity(String id) => id;

  static String? _defaultUserAgent;

  /// Match the WebView UA so a Cloudflare clearance issued in the verification
  /// page also applies to Dio requests. Using a desktop Chrome UA here while
  /// the verification page reports an Android WebView UA leaves the two sides
  /// with different fingerprints, so the clearance never helps.
  static Future<String> _userAgent() async {
    final cached = _defaultUserAgent;
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final value = await InAppWebViewController.getDefaultUserAgent();
      if (value.trim().isNotEmpty) return _defaultUserAgent = value.trim();
    } catch (_) {
      // Non-WebView hosts and tests fall back to the shared browser UA.
    }
    return _defaultUserAgent = webUA;
  }

  static Future<Map<String, String>> _apiHeaders() async => {
        'User-Agent': await _userAgent(),
        'Accept': 'application/json, text/plain, */*',
        'Origin': iwaraBaseUrl,
        'Referer': '$iwaraBaseUrl/',
        'X-Site': iwaraSiteHost,
      };

  /// Retry a challenge-shaped response once through a plain HTTP request.
  ///
  /// Iwara's edge occasionally reports `cf-mitigated: challenge` or a bare
  /// 403 for a request that succeeds right after; those are transient rate
  /// limits, not real challenges, so a quick retry avoids a pointless
  /// verification page. Real challenges keep failing and fall through.
  static Future<Res<String>?> _retryChallenge(
      Uri uri, Map<String, String> headers, CancelToken? cancelToken) async {
    if (cancelToken?.isCancelled == true) return null;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final dio = logDio(BaseOptions(
      responseType: ResponseType.plain,
      extra: {
        'sourceKey': iwaraKey,
        CookieManagerSql.responseGuardKey: () => cancelToken?.isCancelled != true,
      },
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      validateStatus: (status) => status != null && status < 600,
      headers: headers,
    ));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    try {
      final response = await dio.get<String>(uri.toString(),
          cancelToken: cancelToken);
      final status = response.statusCode ?? 0;
      final body = response.data ?? '';
      final mitigated = response.headers['cf-mitigated']?.any(
              (value) => value.toLowerCase().contains('challenge')) ==
          true;
      if (status >= 200 &&
          status < 300 &&
          !mitigated &&
          !IwaraParser.isChallengeOrHtml(body)) {
        Log.info('Iwara', 'Challenge retry succeeded for ${uri.path}');
        return Res(body);
      }
      return null;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) return null;
      return null;
    } catch (_) {
      return null;
    } finally {
      dio.close(force: true);
    }
  }

  static Future<Res<String>> _loadJson(
      Uri uri, Map<String, String> headers, CancelToken? cancelToken) async {
    final dio = logDio(BaseOptions(
      responseType: ResponseType.plain,
      extra: {
        'sourceKey': iwaraKey,
        CookieManagerSql.responseGuardKey: () => cancelToken?.isCancelled != true,
      },
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      validateStatus: (status) => status != null && status < 600,
      headers: headers,
    ));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors
        .add(CloudflareInterceptor(challengeHosts: const {'iwara.tv'}));
    try {
      final response = await dio.get<String>(uri.toString(),
          cancelToken: cancelToken);
      final status = response.statusCode ?? 0;
      final body = response.data ?? '';
      final mitigated = response.headers['cf-mitigated']?.any(
              (value) => value.toLowerCase().contains('challenge')) ==
          true;
      final documentedApiError = _isDocumentedApiError(body);
      // Some responses carry the challenge as HTML with a 200/403 status
      // instead of the cf-mitigated header.
      if (mitigated ||
          (status == 403 && !documentedApiError) ||
          (IwaraParser.isChallengeOrHtml(body) &&
              const {'403', '429', '503'}.contains('$status'))) {
        // The API may still be perfectly readable in the browser WebView even
        // though the raw HTTP response reports a challenge. Prefer that real
        // document over showing a verification page that has nothing to solve.
        Log.info('Iwara', 'Cloudflare challenge reported; reading $uri via WebView');
        final retried = await _retryChallenge(uri, headers, cancelToken);
        if (retried != null) return retried;
        final rendered = await IwaraBrowserDocument.fetch(
          uri: uri,
          userAgent: headers['User-Agent'] ?? webUA,
          cancelToken: cancelToken,
        );
        if (cancelToken?.isCancelled == true) {
          return const Res.error('Cancelled');
        }
        if (IwaraBrowserDocument.isUsable(rendered)) {
          Log.info('Iwara', 'WebView returned readable document');
          return Res(rendered.body!);
        }
        Log.warning('Iwara', 'WebView showed a real challenge');
        return Res.error(CloudflareException(uri.toString()).toString());
      }
      // The API reports failures as JSON with 4xx/5xx; keep the body so the
      // parser can surface the documented error code.
      if (status >= 500 && IwaraParser.isChallengeOrHtml(body)) {
        return const Res.error('Iwara 服务暂时不可用，请稍后重试');
      }
      if (status == 429) {
        return const Res(null,
            errorMessage: 'Iwara 请求过于频繁，请稍后重试',
            subData: SourceNetworkErrorKind.rateLimited);
      }
      return Res(body);
    } on CloudflareException catch (error) {
      Log.info('Iwara', 'Cloudflare exception; reading $uri via WebView');
      final rendered = await IwaraBrowserDocument.fetch(
        uri: uri,
        userAgent: headers['User-Agent'] ?? webUA,
        cancelToken: cancelToken,
      );
      if (IwaraBrowserDocument.isUsable(rendered)) {
        return Res(rendered.body!);
      }
      return Res.error(error.toString());
    } on DioException catch (error) {
      if (error.error is CloudflareException) {
        final rendered = await IwaraBrowserDocument.fetch(
          uri: uri,
          userAgent: headers['User-Agent'] ?? webUA,
          cancelToken: cancelToken,
        );
        if (IwaraBrowserDocument.isUsable(rendered)) {
          return Res(rendered.body!);
        }
        return Res.error(error.error.toString());
      }
      if (error.type == DioExceptionType.cancel) {
        return const Res.error('Cancelled');
      }
      return Res(null,
          errorMessage: 'Iwara 网络请求失败',
          subData: SourceNetworkPolicy.instance.classify(error));
    } catch (error) {
      return Res.error(error.runtimeType.toString());
    } finally {
      dio.close(force: true);
    }
  }

  static bool _isDocumentedApiError(String body) {
    final value = body.trimLeft();
    if (!value.startsWith('{')) return false;
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) return false;
      final message = decoded['message'];
      return message is String && message.startsWith('errors.');
    } catch (_) {
      return false;
    }
  }

  Future<Res<String>> _request(Uri uri, Map<String, String> headers,
      CancelToken? token) async {
    if (!isAvailable) return const Res.error(unavailableMessage);
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    final result = await _loader(uri, headers, token);
    if (!isAvailable) return const Res.error(unavailableMessage);
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    return result;
  }

  static Uri listUri(int page, IwaraSort sort, {String? tag}) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    return Uri.parse('$apiUrl/videos').replace(queryParameters: {
      'page': '${page - 1}',
      'limit': '$pageSize',
      'sort': sort.value,
      'rating': 'all',
      if (tag != null && tag.trim().isNotEmpty) 'tags': tag.trim(),
    });
  }

  static Uri searchUri(String keyword, int page, IwaraSearchSort sort) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    final terms = keyword.trim();
    if (terms.isEmpty) throw ArgumentError.value(keyword, 'keyword');
    return Uri.parse('$apiUrl/search').replace(queryParameters: {
      'type': 'videos',
      'query': terms,
      'page': '${page - 1}',
      'limit': '$pageSize',
      'sort': sort.value,
    });
  }

  /// The API's `filter` accepts exactly one character ('A'..'Z', '0'..'9');
  /// multi-character values such as "A-Z0-9" return an empty result.
  static Uri tagsUri(int page, {required String filter}) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    if (filter.length != 1 || !RegExp(r'[A-Z0-9]').hasMatch(filter)) {
      throw ArgumentError.value(filter, 'filter');
    }
    return Uri.parse('$iwaraApiQUrl/tags').replace(queryParameters: {
      'page': '${page - 1}',
      'limit': '50',
      'filter': filter,
    });
  }

  Future<Res<List<IwaraTag>>> getTags(int page,
      {String filter = 'A', CancelToken? cancelToken}) async {
    try {
      final result = await _request(
          tagsUri(page, filter: filter), await _apiHeaders(), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (tags, lastPage) = IwaraTagParser.parse(result.data, page);
      return Res(tags, subData: lastPage);
    } on FormatException catch (error) {
      Log.warning('Iwara', 'Tag parsing failed: ${error.message}');
      return const Res.error('Iwara 标签数据异常，请刷新重试');
    } catch (error) {
      return Res.error('Failed to parse tags: ${error.runtimeType}');
    }
  }

  Future<Res<List<IwaraVideoBrief>>> getList(int page,
      {IwaraSort sort = IwaraSort.date,
      String? tag,
      CancelToken? cancelToken}) async {
    try {
      final result =
          await _request(listUri(page, sort, tag: tag), await _apiHeaders(), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = IwaraParser.list(result.data, page, limit: pageSize);
      return Res(videos, subData: pages);
    } on FormatException catch (error) {
      Log.warning('Iwara', 'List parsing failed: ${error.message}');
      return Res.error(IwaraParser.describeError(error.message));
    } catch (error) {
      return Res.error('Failed to parse the list: ${error.runtimeType}');
    }
  }

  Future<Res<List<IwaraVideoBrief>>> search(String keyword, int page,
      {IwaraSearchSort sort = IwaraSearchSort.relevance,
      CancelToken? cancelToken}) async {
    try {
      final result =
          await _request(searchUri(keyword, page, sort), await _apiHeaders(), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = IwaraParser.list(result.data, page, limit: pageSize);
      return Res(videos, subData: pages);
    } on FormatException catch (error) {
      Log.warning('Iwara', 'Search parsing failed: ${error.message}');
      return Res.error(IwaraParser.describeError(error.message));
    } catch (error) {
      return Res.error('Failed to parse the search page: ${error.runtimeType}');
    }
  }

  @override
  Future<Res<IwaraVideo>> getVideo(String id,
      {CancelToken? cancelToken}) async {
    if (!isIwaraId(id)) return const Res.error('Invalid Iwara ID');
    try {
      final detail = await _request(
          Uri.parse('$apiUrl/video/$id'), await _apiHeaders(), cancelToken);
      if (detail.error) {
        return Res.fromErrorRes(detail, subData: detail.subData);
      }
      final json = IwaraParser.jsonObject(detail.data);
      final error = IwaraParser.errorCode(json);
      if (error != null) return Res.error(IwaraParser.describeError(error));
      final fileUrl = json['fileUrl'];
      if (fileUrl is! String || fileUrl.trim().isEmpty) {
        if (json['embedUrl'] is String) {
          return const Res.error('该视频为外部嵌入，暂不支持在应用内播放');
        }
        return const Res.error('该视频没有可播放的文件');
      }
      final version = IwaraParser.mediaVersion(fileUrl);
      if (version == null) {
        return const Res.error('Iwara 播放签名参数异常');
      }
      final sources = await _request(
          Uri.parse(fileUrl),
          {...(await _apiHeaders()), 'X-Version': version},
          cancelToken);
      if (sources.error) {
        return Res.fromErrorRes(sources, subData: sources.subData);
      }
      final streams = IwaraParser.streams(sources.data);
      final video = IwaraParser.video(detail.data, id, streams);
      final relatedResult = await _request(
          Uri.parse('$apiUrl/video/$id/related?limit=12'),
          await _apiHeaders(),
          cancelToken);
      if (relatedResult.error || cancelToken?.isCancelled == true) {
        return Res(video);
      }
      try {
        return Res(IwaraVideo(
          id: video.id,
          title: video.title,
          poster: video.poster,
          sources: video.sources,
          duration: video.duration,
          added: video.added,
          description: video.description,
          author: video.author,
          authorPath: video.authorPath,
          views: video.views,
          likes: video.likes,
          tags: video.tags,
          related: IwaraParser.related(relatedResult.data),
        ));
      } on FormatException {
        return Res(video);
      }
    } on FormatException catch (error) {
      Log.warning('Iwara', 'Video parsing failed: ${error.message}');
      return Res.error(IwaraParser.describeError(error.message));
    } catch (error) {
      return Res.error('Failed to parse the video page: ${error.runtimeType}');
    }
  }
}

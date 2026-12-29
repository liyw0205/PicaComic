import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_dio_factory.dart';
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
  /// User agent shared by Dio, the hidden bridge and Cloudflare verification.
  /// A clearance cookie is bound to this browser fingerprint.
  static Future<String> userAgent() async {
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
        'User-Agent': await userAgent(),
        'Accept': 'application/json, text/plain, */*',
        'Origin': iwaraBaseUrl,
        'Referer': '$iwaraBaseUrl/',
        'X-Site': iwaraSiteHost,
      };

  @visibleForTesting
  static Res<String> resolveDocument(CloudflareException error,
      IwaraBrowserResult rendered, CloudflareChallengeCenter center) {
    if (IwaraBrowserDocument.isUsable(rendered)) {
      return Res(rendered.body!);
    }
    if (!rendered.challenge) return const Res.error('Iwara 页面加载失败，请重试');
    // Iwara's edge 403 challenge is a pseudo-verification: the bridge and
    // retry paths keep the source usable, so never surface a CF shield or the
    // "click the edge shield" prompt for it.
    return const Res.error('Iwara 网络请求受阻，请稍后重试');
  }

  static Future<Res<String>> _readDocument(CloudflareException error, Uri uri,
      Map<String, String> headers, CancelToken? token) async {
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    final rendered = await IwaraBrowserDocument.fetch(
        uri: uri,
        userAgent: headers['User-Agent'] ?? webUA,
        cancelToken: token,
        sessionRevision: ComicSource.find(iwaraKey)?.requestEpoch.value ?? 0);
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    if (rendered.budgetBusy) {
      return const Res.error('Iwara 验证浏览器繁忙，请稍后重试');
    }
    Log.info('Iwara',
        'WebView ${uri.path} json=${rendered.body != null} challenge=${rendered.challenge}');
    return resolveDocument(error, rendered, CloudflareChallengeCenter.instance);
  }

  static Future<Res<String>> _loadJson(
      Uri uri, Map<String, String> headers, CancelToken? cancelToken) async {
    final dio = SourceDioFactory.create(SourceDioConfig(
      sourceKey: iwaraKey,
      responseType: ResponseType.plain,
      extra: {
        CookieManagerSql.responseGuardKey: () =>
            cancelToken?.isCancelled != true,
      },
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      validateStatus: (status) => status != null && status < 600,
      headers: headers,
      challengeHosts: const {'iwara.tv'},
      enqueueChallenge: false,
    ));
    try {
      final response =
          await dio.get<String>(uri.toString(), cancelToken: cancelToken);
      final status = response.statusCode ?? 0;
      final body = response.data ?? '';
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
      return _readDocument(error, uri, headers, cancelToken);
    } on DioException catch (error) {
      final cause = error.error;
      if (cause is CloudflareException) {
        return _readDocument(cause, uri, headers, cancelToken);
      }
      if (error.type == DioExceptionType.cancel) {
        return const Res.error('Cancelled');
      }
      return Res(null,
          errorMessage: 'Iwara 网络请求失败',
          subData: SourceNetworkPolicy.instance.classify(error),
          errorCause: error);
    } catch (error) {
      return Res.error(error.runtimeType.toString(), errorCause: error);
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<String>> _request(
      Uri uri, Map<String, String> headers, CancelToken? token) async {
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
      final result = await _request(
          listUri(page, sort, tag: tag), await _apiHeaders(), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) =
          IwaraParser.list(result.data, page, limit: pageSize);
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
      final result = await _request(
          searchUri(keyword, page, sort), await _apiHeaders(), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) =
          IwaraParser.list(result.data, page, limit: pageSize);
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
      final sources = await _request(Uri.parse(fileUrl),
          {...(await _apiHeaders()), 'X-Version': version}, cancelToken);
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

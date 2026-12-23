import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';
import 'parser.dart';

typedef JablePageLoader = Future<Res<String>> Function(
    Uri uri, CancelToken? cancelToken);

/// Public browsing and playback for jable.tv.
///
/// The site is HTML only, so every operation parses a page. Listing paths are
/// `/latest-updates/`, `/hot/`, `/new-release/` and `/search/<keyword>/`; page
/// numbers are a trailing path segment rather than a query parameter.
class JableNetwork implements VideoPlaybackSource {
  JableNetwork()
      : _source = ComicSource.find(jableKey),
        _epoch = ComicSource.find(jableKey)?.requestEpoch.value,
        _guarded = true,
        _loader = _loadPage;

  @visibleForTesting
  JableNetwork.withLoader(JablePageLoader loader)
      : _source = null,
        _epoch = null,
        _guarded = false,
        _loader = loader;

  final JablePageLoader _loader;
  final ComicSource? _source;
  final int? _epoch;
  final bool _guarded;

  static const baseUrl = jableBaseUrl;
  static const latestPath = '/latest-updates/';
  static const hotPath = '/hot/';
  static const newReleasePath = '/new-release/';
  static const unavailableMessage = '漫画源已关闭或已变更';

  ComicSource? get source => _source;

  @override
  Listenable? get availabilityChanges => _source?.requestEpoch;

  @override
  bool get isAvailable =>
      !_guarded ||
      _source != null &&
          _source.key == jableKey &&
          appdata.appSettings.isComicSourceEnabled(jableKey) &&
          identical(ComicSource.find(jableKey), _source) &&
          _source.requestEpoch.value == _epoch;

  @override
  String get referer => '$baseUrl/';

  @override
  bool acceptsVideoId(String id) => isJableId(normalizeJableId(id));

  @override
  String playbackIdentity(String id) => normalizeJableId(id);

  static Future<Res<String>> _loadPage(
      Uri uri, CancelToken? cancelToken) async {
    final dio = logDio(BaseOptions(
      responseType: ResponseType.plain,
      extra: {
        'sourceKey': jableKey,
        CookieManagerSql.responseGuardKey: () => cancelToken?.isCancelled != true,
      },
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      headers: {
        'User-Agent': webUA,
        'Referer': '$baseUrl/',
        'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
        'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
      },
    ));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors
        .add(CloudflareInterceptor(challengeHosts: const {'jable.tv'}));
    try {
      final response = await dio.get<String>(uri.toString(),
          cancelToken: cancelToken);
      if (response.realUri.origin != uri.origin) {
        return const Res.error('Unexpected Jable redirect');
      }
      return Res(response.data ?? '');
    } on CloudflareException catch (error) {
      return Res.error(error.toString());
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        return const Res.error('Cancelled');
      }
      if (error.response?.statusCode == 404) {
        return const Res.error('Not found');
      }
      return Res(null,
          errorMessage: 'Jable 网络请求失败',
          subData: SourceNetworkPolicy.instance.classify(error));
    } catch (error) {
      return Res.error(error.runtimeType.toString());
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<String>> _request(Uri uri, CancelToken? token) async {
    if (!isAvailable) return const Res.error(unavailableMessage);
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    final result = await _loader(uri, token);
    if (!isAvailable) return const Res.error(unavailableMessage);
    if (token?.isCancelled == true) return const Res.error('Cancelled');
    return result;
  }

  /// Builds a listing address. [path] must be one of the known sections or a
  /// `/search/<keyword>/` path; unknown paths are rejected by [JableParser].
  static Uri listUri(String path, int page) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    final normalized = path.endsWith('/') ? path : '$path/';
    if (!normalized.startsWith('/') || normalized.contains('//')) {
      throw ArgumentError.value(path, 'path');
    }
    final paged = page > 1 ? '$normalized$page/' : normalized;
    return Uri.parse('$baseUrl$paged');
  }

  static Uri searchUri(String keyword, int page) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    final terms = keyword.trim();
    if (terms.isEmpty) throw ArgumentError.value(keyword, 'keyword');
    final encoded = Uri.encodeComponent(terms);
    return Uri.parse(page > 1
        ? '$baseUrl/search/$encoded/$page/'
        : '$baseUrl/search/$encoded/');
  }

  Future<Res<List<JableVideoBrief>>> getList(String path, int page,
      {CancelToken? cancelToken}) async {
    try {
      final result = await _request(listUri(path, page), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = JableParser.list(result.data, page);
      return Res(videos, subData: pages);
    } on FormatException catch (error) {
      Log.warning('Jable', 'List parsing failed: ${error.message}');
      return const Res.error('Jable 页面数据异常，请刷新重试');
    } catch (error) {
      return Res.error('Failed to parse the list: ${error.runtimeType}');
    }
  }

  Future<Res<List<JableVideoBrief>>> search(String keyword, int page,
      {CancelToken? cancelToken}) async {
    try {
      final result = await _request(searchUri(keyword, page), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = JableParser.list(result.data, page);
      return Res(videos, subData: pages);
    } on FormatException catch (error) {
      Log.warning('Jable', 'Search parsing failed: ${error.message}');
      return const Res.error('Jable 搜索页数据异常，请刷新重试');
    } catch (error) {
      return Res.error('Failed to parse the search page: ${error.runtimeType}');
    }
  }

  @override
  Future<Res<JableVideo>> getVideo(String id,
      {CancelToken? cancelToken}) async {
    final normalized = normalizeJableId(id);
    if (!isJableId(normalized)) {
      return const Res.error('Invalid Jable ID');
    }
    try {
      final result =
          await _request(Uri.parse(jableVideoUrl(normalized)), cancelToken);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final video = JableParser.video(result.data, normalized);
      return Res(video);
    } on FormatException catch (error) {
      Log.warning('Jable', 'Video parsing failed: ${error.message}');
      return const Res.error('Jable 视频不可用（可能已删除或页面已改版）');
    } catch (error) {
      return Res.error('Failed to parse the video page: ${error.runtimeType}');
    }
  }
}

// Adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';
import 'parser.dart';

typedef R34PageLoader = Future<Res<String>> Function(
    String url, CancelToken? cancelToken);

class Rule34VideoNetwork implements VideoPlaybackSource {
  Rule34VideoNetwork()
      : _source = ComicSource.find(rule34videoKey),
        _epoch = ComicSource.find(rule34videoKey)?.requestEpoch.value,
        _guarded = true,
        _pageLoader = _loadPage;

  Rule34VideoNetwork.forSource(ComicSource source, {R34PageLoader? pageLoader})
      : _source = source,
        _epoch = source.requestEpoch.value,
        _guarded = true,
        _pageLoader = pageLoader ?? _loadPage;

  @visibleForTesting
  Rule34VideoNetwork.withLoader(R34PageLoader pageLoader)
      : _source = null,
        _epoch = null,
        _guarded = false,
        _pageLoader = pageLoader;

  final R34PageLoader _pageLoader;
  final ComicSource? _source;
  final int? _epoch;
  final bool _guarded;

  Listenable? get availabilityChanges => _source?.requestEpoch;

  bool get isAvailable =>
      !_guarded ||
      _source != null &&
          _source.key == rule34videoKey &&
          appdata.appSettings.isComicSourceEnabled(rule34videoKey) &&
          identical(ComicSource.find(rule34videoKey), _source) &&
          _source.requestEpoch.value == _epoch;

  Future<Res<String>> _requestPage(
      String url, CancelToken? cancellation) async {
    if (!isAvailable) return const Res.error(unavailableMessage);
    final token = cancellation ?? CancelToken();
    void changed() {
      if (!isAvailable) token.cancel('Comic source activation changed');
    }

    availabilityChanges?.addListener(changed);
    try {
      final result = await _pageLoader(url, token);
      if (!isAvailable) return const Res.error(unavailableMessage);
      return result;
    } finally {
      availabilityChanges?.removeListener(changed);
    }
  }

  static const baseUrl = R34Parser.baseUrl;
  static const latestPath = '/latest-updates/';
  static const popularPath = '/most-popular/';
  static const topRatedPath = '/top-rated/';
  static const unavailableMessage = '漫画源已关闭或已变更';

  @override
  String get referer => '$baseUrl/';
  @override
  bool acceptsVideoId(String id) => isR34VideoId(id);
  @override
  String playbackIdentity(String id) => id.split('/').first;

  static Future<Res<String>> _loadPage(
      String url, CancelToken? cancelToken) async {
    try {
      final response = await CachedNetwork().get(
        url,
        BaseOptions(extra: {
          'sourceKey': rule34videoKey
        }, headers: {
          'User-Agent': webUA,
          'Referer': '$baseUrl/',
        }),
        cookieJar: SingleInstanceCookieJar.instance,
        expiredTime: CacheExpiredTime.no,
        cancelToken: cancelToken,
      );
      return Res(response.data);
    } on CloudflareException catch (error) {
      return Res.error(error.toString());
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) {
        return const Res.error('Not found');
      }
      return Res(null,
          errorMessage: 'Network request failed',
          subData: SourceNetworkPolicy.instance.classify(error));
    } catch (error) {
      return Res.error(error.runtimeType.toString());
    }
  }

  static String listUrl(String path, int page, R34Sort sort) {
    if (page < 1) throw ArgumentError.value(page, 'page');
    final normalized = R34Parser.pathOf(path);
    if (normalized == null) throw ArgumentError.value(path, 'path');
    final pagePath = page > 1 ? '$normalized$page/' : normalized;
    return '$baseUrl$pagePath?sort_by=${Uri.encodeQueryComponent(sort.value)}';
  }

  Future<Res<List<R34VideoBrief>>> getList(String path, int page,
      {R34Sort sort = R34Sort.latest, CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    try {
      final result = await _requestPage(listUrl(path, page, sort), cancelToken);
      if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = R34Parser.videoList(result.data);
      return Res(videos, subData: pages);
    } catch (error) {
      return Res.error('Failed to parse the list: ${error.runtimeType}');
    }
  }

  Future<Res<List<R34VideoBrief>>> search(String keyword, int page,
      {R34Sort sort = R34Sort.latest, CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    final terms = keyword.trim().replaceAll(RegExp(r'\s+'), '-');
    if (terms.isEmpty || page < 1) return const Res.error('Invalid search');
    try {
      final path = '/search/${Uri.encodeComponent(terms)}/'
          '${page > 1 ? '$page/' : ''}?sort_by=${sort.value}';
      final result = await _requestPage('$baseUrl$path', cancelToken);
      if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (videos, pages) = R34Parser.videoList(result.data);
      return Res(videos, subData: pages);
    } catch (error) {
      return Res.error('Failed to parse the list: ${error.runtimeType}');
    }
  }

  Future<Res<List<R34Category>>> getCategories(int page,
      {CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    if (page < 1) return const Res.error('Invalid page');
    final path = '/categories/${page > 1 ? '$page/' : ''}';
    try {
      final result =
          await _requestPage('$baseUrl$path?sort_by=total_videos', cancelToken);
      if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      final (categories, pages) = R34Parser.categoryList(result.data);
      return Res(categories, subData: pages);
    } catch (error) {
      return Res.error('Failed to parse categories: ${error.runtimeType}');
    }
  }

  Future<Res<R34Video>> getVideo(String id, {CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    if (!isR34VideoId(id)) {
      return const Res.error('Invalid video identity');
    }
    try {
      final result = await _requestPage('$baseUrl/video/$id/', cancelToken);
      if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      return Res(R34Parser.video(result.data, id));
    } on FormatException {
      return const Res.error(
          'This video cannot be played (removed or private)');
    } catch (error) {
      return Res.error('Failed to parse video page: ${error.runtimeType}');
    }
  }
}

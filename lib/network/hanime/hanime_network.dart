import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';
import 'parser.dart';
import 'browser_session.dart';

typedef HanimePageLoader = Future<Res<String>> Function(Uri, CancelToken);

class HanimeNetwork implements VideoPlaybackSource {
  HanimeNetwork(
      {ComicSource? source,
      HanimePageLoader? loader,
      HanimeBrowserSessions? browserSessions})
      : _source = source ?? ComicSource.find(hanimeKey),
        _epoch = (source ?? ComicSource.find(hanimeKey))?.requestEpoch.value,
        _loader = loader ?? _loadPage,
        browserSessions = loader == null
            ? browserSessions ??
                (!kIsWeb &&
                        {TargetPlatform.android, TargetPlatform.iOS}
                            .contains(defaultTargetPlatform)
                    ? HanimeBrowserSessions.shared
                    : null)
            : browserSessions;

  final ComicSource? _source;
  final int? _epoch;
  final HanimePageLoader _loader;
  final HanimeBrowserSessions? browserSessions;
  ComicSource? get source => _source;

  @override
  bool get isAvailable =>
      _source != null &&
      _source.key == hanimeKey &&
      appdata.appSettings.isComicSourceEnabled(hanimeKey) &&
      identical(ComicSource.find(hanimeKey), _source) &&
      _epoch == _source.requestEpoch.value;
  @override
  Listenable? get availabilityChanges => _source?.requestEpoch;
  @override
  String get referer => '$hanimeBaseUrl/';
  @override
  bool acceptsVideoId(String id) => isHanimeId(id);
  @override
  String playbackIdentity(String id) => id;

  static Future<Res<String>> _loadPage(Uri uri, CancelToken token) async {
    final dio = logDio(BaseOptions(
        extra: {
          'sourceKey': hanimeKey,
          CookieManagerSql.responseGuardKey: () => !token.isCancelled,
        },
        responseType: ResponseType.plain,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 25),
        headers: {
          'User-Agent': webUA,
          'Referer': '$hanimeBaseUrl/',
          'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8'
        }));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors
        .add(CloudflareInterceptor(challengeHosts: const {'hanime1.me'}));
    try {
      final response =
          await dio.get<String>(uri.toString(), cancelToken: token);
      if (response.realUri.origin != uri.origin ||
          response.realUri.path != uri.path ||
          uri.path == '/watch' &&
              response.realUri.queryParameters['v'] !=
                  uri.queryParameters['v']) {
        return const Res.error('Hanime 页面跳转异常，请重试');
      }
      return Res(response.data ?? '');
    } on CloudflareException catch (error) {
      return Res.error(error.toString());
    } on DioException catch (error) {
      return Res.error(error.type == DioExceptionType.cancel
          ? 'Cancelled'
          : error.response?.statusCode == null
              ? 'Hanime 网络请求失败'
              : 'HTTP ${error.response!.statusCode}');
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<T>> _read<T>(
      Uri uri, T Function(String) parse, CancelToken? cancelToken) async {
    if (!isAvailable) return const Res.error('漫画源已关闭或已变更');
    final token = cancelToken ?? CancelToken();
    void changed() {
      if (!isAvailable) token.cancel('Source changed');
    }

    availabilityChanges?.addListener(changed);
    String? document;
    try {
      if (token.isCancelled) return const Res.error('Cancelled');
      final browser =
          _source == null ? null : browserSessions?.forSource(_source);
      final response = await (browser?.load ?? _loader)(uri, token);
      if (!isAvailable || token.isCancelled) {
        return const Res.error('Cancelled');
      }
      if (response.error) return Res.fromErrorRes(response);
      document = response.data;
      if (isCloudflareChallengePage(response.data, 200)) {
        return Res.error(CloudflareException(uri.toString()).toString());
      }
      return Res(parse(response.data));
    } on FormatException catch (error) {
      final reason = const {
        'Unexpected Hanime document',
        'Missing Hanime list',
        'Missing Hanime video',
        'Invalid Hanime ID',
      }.contains(error.message)
          ? error.message
          : 'Malformed Hanime data';
      Log.warning('Hanime',
          'Page parsing failed: path=${uri.path}; reason=$reason; htmlLength=${document?.length ?? 0}');
      return const Res.error('Hanime 页面数据异常，请刷新重试');
    } catch (error) {
      Log.warning('Hanime',
          'Page request failed: path=${uri.path}; type=${error.runtimeType}');
      return const Res.error('Hanime 网络请求失败');
    } finally {
      availabilityChanges?.removeListener(changed);
    }
  }

  Future<Res<List<HanimeVideoBrief>>> getList(int page,
      {String keyword = '',
      String genre = '',
      String sort = '',
      String? tag,
      CancelToken? cancelToken}) async {
    if (page < 1 ||
        !hanimeGenres.containsKey(genre) ||
        sort.isNotEmpty && !hanimeSorts.containsKey(sort)) {
      return const Res.error('Invalid Hanime query');
    }
    final home =
        keyword.isEmpty && genre.isEmpty && sort.isEmpty && tag == null;
    final parameters = <String, String>{
      if (page > 1) 'page': '$page',
      if (keyword.isNotEmpty) 'query': keyword.trim(),
      if (genre.isNotEmpty) 'genre': genre,
      if (sort.isNotEmpty) 'sort': sort,
      if (tag != null) 'tags[]': tag
    };
    final uri = Uri.parse('$hanimeBaseUrl/${home ? '' : 'search'}')
        .replace(queryParameters: parameters.isEmpty ? null : parameters);
    final response =
        await _read(uri, (body) => HanimeParser.list(body, uri), cancelToken);
    return response.error
        ? Res.fromErrorRes(response)
        : Res(response.data.$1, subData: response.data.$2);
  }

  @override
  Future<Res<HanimeVideo>> getVideo(String id, {CancelToken? cancelToken}) {
    if (!isHanimeId(id)) {
      return Future.value(const Res.error('Invalid Hanime ID'));
    }
    return _read(Uri.parse(hanimeVideoUrl(id)),
        (body) => HanimeParser.video(body, id), cancelToken);
  }
}

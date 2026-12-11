import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';

import 'models.dart';
import 'parser.dart';
import 'web_session.dart';

class MissAvNetwork {
  MissAvNetwork({ComicSource? source})
      : source = source ?? ComicSource.find(missavKey),
        _epoch = (source ?? ComicSource.find(missavKey))?.requestEpoch.value,
        _createDio = logDio;

  MissAvNetwork.forTesting(
      {required ComicSource source,
      required Dio Function(BaseOptions) dioFactory})
      : source = source,
        _epoch = source.requestEpoch.value,
        _createDio = dioFactory;

  final ComicSource? source;
  final int? _epoch;
  final Dio Function(BaseOptions) _createDio;
  static const baseUrl = MissAvParser.baseUrl;
  static const latestPath = '/ja/new-releases';
  static const popularPath = '/ja/most-popular';
  static const favoritePath = '/ja/favorites';

  bool get available =>
      source != null &&
      identical(ComicSource.find(missavKey), source) &&
      appdata.appSettings.isComicSourceEnabled(missavKey) &&
      source!.requestEpoch.value == _epoch;

  BaseOptions _options({String? referer}) => BaseOptions(
        responseType: ResponseType.plain,
        extra: {'sourceKey': missavKey},
        headers: {
          'User-Agent': source?.data['userAgent'] is String
              ? source!.data['userAgent'] as String
              : webUA,
          'Accept-Language': 'ja,en;q=0.8',
          if (referer != null) 'Referer': referer,
        },
      );

  Future<Res<Response<T>>> _request<T>(String method, String path,
      {Object? data,
      bool form = false,
      Map<String, String> headers = const {}}) async {
    if (!available) return const Res.error('漫画源已关闭或已变更');
    final url = path.startsWith('http') ? path : '$baseUrl$path';
    final options = _options(referer: '$baseUrl/')..headers.addAll(headers);
    final dio = _createDio(options);
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors.add(CloudflareInterceptor(
      challengeHosts: const {'missav.ai'},
      userAgent: options.headers['User-Agent'] as String?,
    ));
    try {
      final response = await dio.request<T>(url,
          options: Options(
            method: method,
            contentType: form ? Headers.formUrlEncodedContentType : null,
          ),
          data: data);
      if (!available) return const Res.error('漫画源已关闭或已变更');
      final status = response.statusCode ?? 0;
      if (status == 401 || status == 419) {
        return const Res.error('Login expired');
      }
      if (status >= 400) return Res.error('HTTP $status');
      return Res(response);
    } on CloudflareException catch (error) {
      if (!available) return const Res.error('漫画源已关闭或已变更');
      return Res.error(error.toString());
    } on DioException catch (error) {
      if (error.response?.statusCode == 401 ||
          error.response?.statusCode == 419) {
        return const Res.error('Login expired');
      }
      return Res(null,
          errorMessage: 'Network request failed',
          subData: SourceNetworkPolicy.instance.classify(error));
    } catch (error) {
      return Res.error(error.runtimeType.toString());
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<List<MissAvVideoBrief>>> _list(String path, int page,
      {Map<String, String> query = const {}}) async {
    if (page < 1) return const Res.error('Invalid page');
    final result = await _request<String>('GET',
        '$path?${Uri(queryParameters: {...query, 'page': '$page'}).query}');
    if (result.error) return Res.fromErrorRes(result, subData: result.subData);
    if (path == favoritePath && result.data.realUri.path.endsWith('/login')) {
      return const Res.error('Login expired');
    }
    final body = result.data.data is String
        ? result.data.data as String
        : utf8.decode(result.data.data as List<int>, allowMalformed: true);
    try {
      return Res(MissAvParser.videoList(body),
          subData: MissAvParser.lastPage(body));
    } catch (error) {
      return Res.error('Failed to parse MissAV list: ${error.runtimeType}');
    }
  }

  Future<Res<List<MissAvVideoBrief>>> getLatest(int page) =>
      _list(latestPath, page);

  Future<Res<List<MissAvVideoBrief>>> getPopular(int page) =>
      _list(popularPath, page);

  Future<Res<List<MissAvVideoBrief>>> search(String keyword, int page) async {
    final value = keyword.trim();
    if (value.isEmpty) return const Res.error('Invalid search');
    return _list('/ja/search', page, query: {'q': value});
  }

  Future<Res<List<MissAvVideoBrief>>> getFavorites(int page) =>
      _list(favoritePath, page);

  Future<Res<String?>> _csrf() async {
    final result = await _request<String>('GET', '/ja/login');
    if (result.error) return Res.fromErrorRes(result);
    final body = result.data.data.toString();
    final document = html.parse(body);
    return Res(document
            .querySelector('meta[name="csrf-token"]')
            ?.attributes['content'] ??
        document.querySelector('input[name="_token"]')?.attributes['value']);
  }

  Future<Res<bool>> mutateFavorite(String id, bool add) async {
    final csrf = await _csrf();
    if (csrf.error) return Res.fromErrorRes(csrf);
    final token = csrf.dataOrNull;
    final payload = <String, dynamic>{
      'video_id': id,
      'id': id,
      if (token != null) '_token': token,
    };
    final result = await _request<dynamic>('POST', '/ajax/favorite',
        data: payload,
        form: true,
        headers: {
          'X-Requested-With': 'XMLHttpRequest',
          if (token != null) 'X-CSRF-TOKEN': token,
        });
    if (result.error) return Res.fromErrorRes(result);
    final status = result.data.statusCode ?? 0;
    final body = result.data.data;
    if (status >= 200 && status < 300 && body is String) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map &&
            (decoded['success'] == true ||
                decoded['status'] == 'success' ||
                decoded['favorited'] == add)) {
          return const Res(true);
        }
      } on FormatException {
        // HTML responses are not proof that the favorite mutation succeeded.
      }
    }
    return Res.error('Favorite ${add ? 'failed' : 'remove failed'}');
  }

  void logout() {
    SingleInstanceCookieJar.instance?.deleteUri(Uri.parse(baseUrl));
    final current = source;
    if (current != null) {
      current.data['account'] = null;
    }
  }

  static bool captureCookieList(Iterable<Cookie> values) {
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null) return false;
    final now = DateTime.now();
    final cookies = <Cookie>[];
    for (final cookie in values) {
      var domain = cookie.domain?.toLowerCase() ?? 'missav.ai';
      if (domain.startsWith('.')) domain = domain.substring(1);
      if (domain != 'missav.ai' ||
          cookie.value.isEmpty ||
          (cookie.expires != null && !cookie.expires!.isAfter(now))) {
        continue;
      }
      cookies.add(Cookie(cookie.name, cookie.value)
        ..domain = cookie.domain ?? 'missav.ai'
        ..path = cookie.path?.isNotEmpty == true ? cookie.path! : '/'
        ..expires = cookie.expires
        ..secure = cookie.secure
        ..httpOnly = cookie.httpOnly);
    }
    if (cookies.isEmpty) return false;
    jar.saveVerifiedCookies(Uri.parse(baseUrl), cookies,
        replaceNames: cookies.map((cookie) => cookie.name).toSet());
    return true;
  }

  static Future<bool> publishWebSession({
    required ComicSource source,
    required List<Cookie> cookies,
    required String userAgent,
    required bool Function() isCurrent,
  }) async {
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null || !isCurrent() || !hasMissAvSessionCookies(cookies)) {
      return false;
    }
    final data = source.data;
    final previous = {
      for (final key in const ['account', 'userAgent'])
        if (data.containsKey(key)) key: data[key],
    };
    final resume =
        jar.pauseResponseCookiesForDomains(const ['missav.ai', '.missav.ai']);
    var committed = false;
    try {
      data['account'] = 'web';
      data['userAgent'] = userAgent.trim();
      await source.saveData();
      if (!isCurrent() || !identical(source.data, data)) return false;
      committed = captureCookieList(cookies);
      return committed;
    } finally {
      try {
        if (!committed && identical(source.data, data)) {
          for (final key in const ['account', 'userAgent']) {
            if (previous.containsKey(key)) {
              data[key] = previous[key];
            } else {
              data.remove(key);
            }
          }
          await source.saveData();
        }
      } finally {
        resume();
      }
    }
  }

  static bool captureCookies(Map<String, String> values) => captureCookieList(
      values.entries.map((entry) => Cookie(entry.key, entry.value)
        ..domain = '.missav.ai'
        ..path = '/'));
}

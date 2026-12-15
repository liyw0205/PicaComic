// Adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/site_account_session.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';

import 'models.dart';
import 'parser.dart';

typedef R34PageLoader = Future<Res<String>> Function(
    String url, CancelToken? cancelToken);

class Rule34VideoNetwork implements VideoPlaybackSource {
  static final ValueNotifier<int> accountChanges = ValueNotifier<int>(0);
  static int _accountSessionRevision = 0;
  static bool _changingAccount = false;

  static int get accountSessionRevision => _accountSessionRevision;

  static int? beginAccountSessionChange() {
    if (_changingAccount) return null;
    _changingAccount = true;
    return ++_accountSessionRevision;
  }

  static void endAccountSessionChange(int revision) {
    if (revision != _accountSessionRevision) return;
    _changingAccount = false;
    ++_accountSessionRevision;
  }

  static void _clearRequestAccountCookies() {
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) _clearRule34CookiesFromRequestJar(jar);
  }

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

  @override
  Listenable? get availabilityChanges => _source?.requestEpoch;

  @override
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
    final accountRevision = _accountSessionRevision;
    final token = cancellation ?? CancelToken();
    void changed() {
      if (!isAvailable) token.cancel('Comic source activation changed');
    }

    availabilityChanges?.addListener(changed);
    try {
      final result = await _pageLoader(url, token);
      if (!isAvailable) return const Res.error(unavailableMessage);
      if (token.isCancelled || accountRevision != _accountSessionRevision) {
        return const Res.error('Cancelled');
      }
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
    final accountRevision = _accountSessionRevision;
    final dio = logDio(BaseOptions(
      responseType: ResponseType.plain,
      extra: {
        'sourceKey': rule34videoKey,
        CookieManagerSql.responseGuardKey: () =>
            cancelToken?.isCancelled != true &&
            accountRevision == _accountSessionRevision,
      },
      headers: {'User-Agent': webUA, 'Referer': '$baseUrl/'},
    ));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors
        .add(CloudflareInterceptor(challengeHosts: const {'rule34video.com'}));
    try {
      final response = await dio.get<String>(url, cancelToken: cancelToken);
      final requestedUri = Uri.parse(url);
      final responseUri = response.realUri;
      String normalizedPath(Uri uri) =>
          uri.path.endsWith('/') ? uri.path : '${uri.path}/';
      if (responseUri.origin != requestedUri.origin ||
          normalizedPath(responseUri) != normalizedPath(requestedUri)) {
        final loginRedirect = responseUri.origin == requestedUri.origin &&
            (const {'/login', '/login/', '/login-required', '/login-required/'}
                    .contains(responseUri.path) ||
                responseUri.path == '/' &&
                    responseUri.queryParameters.containsKey('login'));
        if (loginRedirect) {
          return const Res.error('Login expired');
        }
        return const Res.error('Unexpected Rule34Video page redirect');
      }
      return Res(response.data ?? '');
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
    } finally {
      dio.close(force: true);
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

  @override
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

  Future<Res<List<R34VideoBrief>>> getFavorites(int page,
      {CancelToken? cancelToken}) async {
    if (page < 1) return const Res.error('Invalid page');
    if (_changingAccount) return const Res.error('Login state changed');
    if (_source?.isLogin != true) return const Res.error('Login required');
    final path =
        page > 1 ? '/my/favourites/videos/$page/' : '/my/favourites/videos/';
    final accountRevision = _accountSessionRevision;
    final response = await _requestPage('$baseUrl$path', cancelToken);
    if (response.error) {
      if (response.errorMessageWithoutNull == 'Login expired') {
        await _markLoggedOut(accountRevision);
      }
      return Res.fromErrorRes(response);
    }
    if (R34Parser.isLoginPage(response.data) ||
        R34Parser.isLoggedOut(response.data)) {
      await _markLoggedOut(accountRevision);
      return const Res.error('Login expired');
    }
    try {
      final (items, lastPage) = R34Parser.favoriteList(response.data,
          expectedUserId: _source?.data['account']?.toString());
      return Res(items, subData: lastPage);
    } on FormatException catch (error) {
      Log.warning('Rule34Video',
          'Favorites parsing failed: reason=${error.message}; htmlLength=${response.data.length}');
      return const Res.error('Rule34Video 收藏列表暂时无法读取，请刷新重试');
    } catch (error) {
      Log.warning('Rule34Video',
          'Favorites parsing failed: type=${error.runtimeType}; htmlLength=${response.data.length}');
      return const Res.error('Rule34Video 收藏列表暂时无法读取，请刷新重试');
    }
  }

  Future<Res<bool>> setFavorite(String id, {required bool add}) async {
    if (!isR34VideoId(id)) return const Res.error('Invalid video ID');
    if (_changingAccount) return const Res.error('Login state changed');
    if (_source?.isLogin != true) return const Res.error('Login required');
    final accountRevision = _accountSessionRevision;
    final dio = _accountDio();
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final security = await dio.get<String>('/playlist_security.php',
            queryParameters: {'_': '${DateTime.now().millisecondsSinceEpoch}'},
            options: Options(headers: const {
              'Accept': 'application/json',
              'Origin': baseUrl,
            }));
        if (!isAvailable) return const Res.error(unavailableMessage);
        if (accountRevision != _accountSessionRevision) {
          return const Res.error('Login state changed');
        }
        if ((security.statusCode ?? 0) != 200) {
          return const Res.error('无法获取 Rule34Video 收藏操作令牌');
        }
        if (security.realUri.queryParameters.containsKey('login') ||
            R34Parser.isLoginPage(security.data ?? '') ||
            R34Parser.isLoggedOut(security.data ?? '')) {
          await _markLoggedOut(accountRevision);
          return const Res.error('Login expired');
        }
        final decoded = jsonDecode(security.data ?? '');
        final token = decoded is Map ? decoded['csrf_token'] : null;
        if (token is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(token)) {
          return const Res.error('无法获取 Rule34Video 收藏操作令牌');
        }
        final response = await dio.post<String>(
          '/video/$id/',
          data: <String, String>{
            'action': add ? 'add_to_favourites' : 'delete_from_favourites',
            'video_id': id.split('/').first,
            'fav_type': '0',
            'playlist_id': '0',
            'mode': 'async',
            'format': 'json',
          },
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            followRedirects: false,
            headers: {
              'Origin': baseUrl,
              'Referer': '$baseUrl/video/$id/',
              'X-Requested-With': 'XMLHttpRequest',
              'X-Playlist-CSRF': token,
            },
          ),
        );
        if (!isAvailable) return const Res.error(unavailableMessage);
        if (accountRevision != _accountSessionRevision) {
          return const Res.error('Login state changed');
        }
        final status = response.statusCode ?? 0;
        if (status == 403 && attempt == 0) continue;
        final location = response.headers.value('location') ?? '';
        if (location.toLowerCase().contains('login') ||
            status == 401 ||
            R34Parser.isLoginPage(response.data ?? '')) {
          await _markLoggedOut(accountRevision);
          return const Res.error('Login expired');
        }
        if (status >= 300) return Res.error('HTTP $status');
        final error = R34Parser.asyncActionError(response.data ?? '');
        if (error != null) return Res.error(error);
        final result = jsonDecode(response.data ?? '');
        if (result is! Map || result['status'] != 'success') {
          return const Res.error('Rule34Video 未确认收藏操作成功，请刷新后重试');
        }
        return Res(add);
      }
      return const Res.error('Rule34Video 收藏操作失败，请重试');
    } on FormatException {
      return const Res.error('Rule34Video 收藏接口返回异常，请重试');
    } on DioException catch (error) {
      return Res.error(error.message ?? 'Rule34Video 收藏操作失败');
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<bool>> login({
    required String username,
    required String password,
  }) async {
    final source = _source ?? ComicSource.find(rule34videoKey);
    if (source == null || !isAvailable) {
      return const Res.error(unavailableMessage);
    }
    if (_changingAccount) return const Res.error('账号操作进行中，请稍后重试');
    _changingAccount = true;
    final accountRevision = ++_accountSessionRevision;
    final jar = SingleInstanceCookieJar.instance;
    Dio? dio;
    try {
      source.data['account'] = null;
      await source.saveData();
      if (jar != null) _clearRequestAccountCookies();
      if (accountRevision != _accountSessionRevision || !isAvailable) {
        return const Res.error(unavailableMessage);
      }
      dio = _accountDio();
      final response = await dio.post<String>(
        '/login/',
        data: <String, String>{
          'username': username.trim(),
          'pass': password,
          'action': 'login',
          'email_link': 'https://rule34video.com/email/',
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          validateStatus: (status) => status != null && status < 600,
        ),
      );
      if ((response.statusCode ?? 0) >= 400) {
        return const Res.error('登录请求被拒绝，请检查账号和密码');
      }
      final home = await _requestPage('$baseUrl/', null);
      if (accountRevision != _accountSessionRevision || !isAvailable) {
        return const Res.error(unavailableMessage);
      }
      if (home.error) return Res.fromErrorRes(home);
      final userId = R34Parser.userId(home.data);
      if (userId == null) {
        final message = R34Parser.asyncActionError(response.data ?? '');
        return Res.error(message ?? '登录失败，请检查账号、密码或站点验证');
      }
      source.data['account'] = userId;
      await source.saveData();
      return const Res(true);
    } on DioException catch (error) {
      return Res.error(error.message ?? 'Rule34Video 登录请求失败');
    } catch (error) {
      return Res.error(error.runtimeType.toString());
    } finally {
      dio?.close(force: true);
      _changingAccount = false;
      ++_accountSessionRevision;
      accountChanges.value++;
    }
  }

  Future<void> _markLoggedOut(int expectedRevision) async {
    final source = _source;
    if (expectedRevision != _accountSessionRevision ||
        source == null ||
        !identical(ComicSource.find(rule34videoKey), source) ||
        !source.isLogin) {
      return;
    }
    ++_accountSessionRevision;
    source.data['account'] = null;
    await source.saveData();
    accountChanges.value++;
  }

  Future<void> refreshAccount() async {
    if (_changingAccount) return;
    final source = _source;
    if (source == null ||
        !identical(ComicSource.find(rule34videoKey), source)) {
      return;
    }
    final jar = SingleInstanceCookieJar.instance;
    final origin = Uri.parse('$baseUrl/');
    if (jar?.loadForRequest(origin).isEmpty == true && !source.isLogin) return;
    final accountRevision = _accountSessionRevision;
    final response = await _requestPage(origin.toString(), null);
    if (response.error ||
        accountRevision != _accountSessionRevision ||
        !identical(ComicSource.find(rule34videoKey), source)) {
      return;
    }
    final userId = R34Parser.userId(response.data);
    if (userId == null && !R34Parser.isLoggedOut(response.data)) return;
    if (userId == source.data['account']) return;
    ++_accountSessionRevision;
    source.data['account'] = userId;
    await source.saveData();
    accountChanges.value++;
  }

  Future<void> logout() async {
    if (_changingAccount) throw StateError('Account operation in progress');
    _changingAccount = true;
    ++_accountSessionRevision;
    final source = _source ?? ComicSource.find(rule34videoKey);
    final jar = SingleInstanceCookieJar.instance;
    Object? cleanupFailure;
    try {
      if (jar != null) {
        await clearSiteAccountCookies(jar, Uri.parse('$baseUrl/'),
            strict: false);
      }
    } on Object catch (error) {
      cleanupFailure = error;
    } finally {
      try {
        if (source != null) {
          source.data['account'] = null;
          await source.saveData();
        }
      } finally {
        _changingAccount = false;
        ++_accountSessionRevision;
        accountChanges.value++;
      }
    }
    if (cleanupFailure != null) {
      Log.warning('Rule34Video',
          'Logout cookie cleanup failed: ${safeNetworkError(cleanupFailure)}');
    }
  }

  Dio _accountDio() {
    final accountRevision = _accountSessionRevision;
    final dio = logDio(BaseOptions(
      baseUrl: baseUrl,
      responseType: ResponseType.plain,
      extra: {
        'sourceKey': rule34videoKey,
        CookieManagerSql.responseGuardKey: () =>
            isAvailable && accountRevision == _accountSessionRevision,
      },
      headers: {
        'User-Agent': webUA,
        'Referer': '$baseUrl/',
        'Accept': 'text/html,application/json,*/*;q=0.8',
      },
      validateStatus: (status) => status != null && status < 600,
    ));
    final jar = SingleInstanceCookieJar.instance;
    if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    dio.interceptors
        .add(CloudflareInterceptor(challengeHosts: const {'rule34video.com'}));
    return dio;
  }
}

void _clearRule34CookiesFromRequestJar(CookieJarSql jar) {
  final domains = <String>{'rule34video.com', '.rule34video.com'};
  final retained = jar.loadCookiesForDomains(domains).where((cookie) =>
      const {'cf_clearance', '__cf_bm', '_cfuvid'}.contains(cookie.name) &&
      cookie.value.isNotEmpty &&
      cookie.expires?.isBefore(DateTime.now()) != true);
  jar.replaceCookiesForDomains(domains, retained);
}

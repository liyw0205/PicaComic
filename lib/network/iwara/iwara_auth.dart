import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/iwara/iwara_web_bridge.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/parser.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/res.dart';

/// Low-level transport for Iwara authenticated endpoints.
/// Returns raw HTTP status code and decoded JSON body (when valid JSON).
typedef IwaraAuthTransport = Future<(int, Map<String, dynamic>)> Function(
  String method,
  Uri uri,
  Map<String, String> headers,
  Object? body,
);

/// Iwara account session manager.
///
/// Iwara uses a two-step token flow:
/// 1. POST /user/login {email, password} -> {token: refreshToken}
/// 2. POST /user/token with Authorization: Bearer <refreshToken> -> {accessToken}
/// Business requests carry `Authorization: Bearer <accessToken>`.
class IwaraAuth {
  IwaraAuth._();

  static final IwaraAuth instance = IwaraAuth._();

  /// Global notifier for login state changes (consumed by AccountConfig).
  static final ValueNotifier<int> accountChanges = ValueNotifier<int>(0);

  @visibleForTesting
  static IwaraAuthTransport transport = _smartTransport;

  String? _accessToken;
  DateTime? _accessExpiry;
  String? _refreshToken;
  Future<String?>? _refreshing;

  static Future<(int, Map<String, dynamic>)> _smartTransport(
      String method, Uri uri, Map<String, String> headers, Object? body) async {
    // Reuse CF cookies already obtained in the shared WebView (cf_clearance is
    // bound to the WebView UA used below). Avoid sending them to /user/login
    // where a stale clearance can trigger a fresh challenge.
    if (uri.path != '/user/login') {
      final jar = SingleInstanceCookieJar.instance;
      if (jar != null) {
        final cookies = jar.loadForRequest(uri);
        final cf = cookies
            .where((c) =>
                const {'cf_clearance', '__cf_bm', '_cfuvid'}.contains(c.name))
            .map((c) => '${c.name}=${c.value}')
            .join('; ');
        if (cf.isNotEmpty) {
          headers = {...headers, 'Cookie': cf};
        }
      }
    }
    // Prefer ordinary authenticated HTTP. The hidden WebView bridge is slower
    // and is only needed when the edge actually blocks a request.
    final isAuthOrPrivate = uri.path == '/user/token' ||
        uri.path == '/favorites/videos' ||
        uri.path.startsWith('/video/') ||
        (uri.path == '/videos' &&
            uri.queryParameters['subscribed'] == 'true') ||
        uri.path == '/user';
    final started = DateTime.now();
    (int, Map<String, dynamic>) direct;
    try {
      direct = await _dioTransport(method, uri, headers, body);
    } on DioException catch (error) {
      if (isAuthOrPrivate && error.type == DioExceptionType.cancel) rethrow;
      if (isAuthOrPrivate && error.type != DioExceptionType.cancel) {
        Log.info('IwaraAuth',
            'Dio $method ${uri.path} -> ${error.type.name} in ${DateTime.now().difference(started).inMilliseconds}ms; falling back to bridge');
        await IwaraWebBridge.instance.refreshBridgeCookies();
        final fallback =
            await IwaraWebBridge.instance.fetchJson(method, uri, headers, body);
        return fallback;
      }
      rethrow;
    }
    final status = direct.$1;
    final map = direct.$2;
    final raw = map['raw']?.toString() ?? '';
    final isCloudflareHtml = raw.toLowerCase().contains('cf-chl-') ||
        raw.toLowerCase().contains('/cdn-cgi/challenge-platform/');
    final isCloudflareResponse =
        isCloudflareHtml || map['_cfMitigated'] == true;
    if (isAuthOrPrivate && isCloudflareResponse) {
      Log.info('IwaraAuth',
          'Dio $method ${uri.path} -> $status in ${DateTime.now().difference(started).inMilliseconds}ms; falling back to bridge');
      await IwaraWebBridge.instance.refreshBridgeCookies();
      final fallbackStarted = DateTime.now();
      final fallback =
          await IwaraWebBridge.instance.fetchJson(method, uri, headers, body);
      Log.info('IwaraAuth',
          'bridge $method ${uri.path} -> ${fallback.$1} in ${DateTime.now().difference(fallbackStarted).inMilliseconds}ms');
      return fallback;
    }
    Log.info('IwaraAuth',
        'Dio $method ${uri.path} -> $status in ${DateTime.now().difference(started).inMilliseconds}ms');
    return direct;
  }

  static Future<(int, Map<String, dynamic>)> _dioTransport(
      String method, Uri uri, Map<String, String> headers, Object? body) async {
    final dio = logDio(BaseOptions(
      responseType: ResponseType.plain,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 15),
      validateStatus: (status) => status != null && status < 600,
      headers: headers,
    ));
    try {
      final response = await dio.request<String>(
        uri.toString(),
        data: body == null ? null : jsonEncode(body),
        options: Options(method: method),
      );
      final raw = response.data ?? '';
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return (
            response.statusCode ?? 0,
            <String, dynamic>{
              ...Map<String, dynamic>.from(decoded),
              'raw': raw,
              '_cfMitigated': response.headers['cf-mitigated']?.any(
                      (value) => value.toLowerCase().contains('challenge')) ==
                  true,
            },
          );
        }
      } catch (_) {}
      return (
        response.statusCode ?? 0,
        <String, dynamic>{
          'raw': raw,
          '_cfMitigated': response.headers['cf-mitigated']
                  ?.any((value) => value.toLowerCase().contains('challenge')) ==
              true,
        },
      );
    } finally {
      dio.close(force: true);
    }
  }

  static Future<Map<String, String>> _headers({String? bearer}) async {
    final token = bearer;
    return {
      'User-Agent': await IwaraNetwork.userAgent(),
      'Accept': 'application/json, text/plain, */*',
      'Content-Type': 'application/json',
      'Origin': iwaraBaseUrl,
      'Referer': '$iwaraBaseUrl/',
      'X-Site': iwaraSiteHost,
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  static DateTime? _jwtExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return null;
      final normalized = base64Url.normalize(parts[1]);
      final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (payload is Map && payload['exp'] is num) {
        return DateTime.fromMillisecondsSinceEpoch(
            (payload['exp'] as num).toInt() * 1000,
            isUtc: true);
      }
    } catch (_) {}
    return null;
  }

  static ComicSource? get _source => ComicSource.find(iwaraKey);

  String? get currentRefreshToken => _refreshToken;

  bool get isLoggedIn {
    final source = _source;
    if (source == null) return false;
    final account = source.data['account'];
    if (account is List && account.isNotEmpty) return true;
    return (source.data['iwaraRefreshToken'] as String?)?.isNotEmpty == true;
  }

  String? get displayName {
    final source = _source;
    if (source == null) return null;
    final saved = source.data['iwaraUsername']?.toString() ?? '';
    if (saved.isNotEmpty && !saved.contains('{}') && saved != 'null') {
      return saved;
    }
    final acc = source.data['account'];
    if (acc is List &&
        acc.length > 1 &&
        const {'web-login', 'web-session'}.contains(acc.first)) {
      final second = acc[1]?.toString() ?? '';
      if (second.isNotEmpty && !second.contains('{}')) return second;
    }
    final first =
        acc is List && acc.isNotEmpty ? acc.first?.toString() ?? '' : '';
    if (first.contains('@')) return first;
    return null;
  }

  /// Log in with email and password; returns true on success.
  Future<bool> login(String email, String password) async {
    final trimmedEmail = email.trim();
    if (trimmedEmail.isEmpty || password.isEmpty) return false;
    try {
      final (status, data) = await transport(
          'POST',
          Uri.parse('$iwaraApiUrl/user/login'),
          await _headers(),
          {'email': trimmedEmail, 'password': password});
      final refresh = data['token'];
      if (status != 200 || refresh is! String || refresh.isEmpty) {
        return false;
      }
      _refreshToken = refresh;
      final access = await _exchangeAccessToken(refresh);
      if (access == null) return false;

      // Fetch profile nickname for display.
      String username = trimmedEmail;
      try {
        final (uStatus, uData) = await transport(
            'GET',
            Uri.parse('$iwaraApiUrl/user'),
            await _headers(bearer: access),
            null);
        if (uStatus == 200 && uData['user'] is Map) {
          final user = Map<String, dynamic>.from(uData['user'] as Map);
          username =
              (user['name'] ?? user['username'] ?? trimmedEmail).toString();
        }
      } catch (_) {}

      _accessToken = access;
      _accessExpiry = _jwtExpiry(access);
      _refreshToken = refresh;

      final source = _source;
      if (source != null) {
        source.data['account'] = [trimmedEmail, password];
        source.data['iwaraRefreshToken'] = refresh;
        source.data['iwaraUsername'] = username;
        try {
          await source.saveData();
        } catch (_) {
          // Persistence failure must not undo an in-memory authenticated session.
        }
      }
      accountChanges.value++;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Persist an already verified session obtained inside a WebView context.
  Future<bool> completeSession({
    required String refreshToken,
    required String accessToken,
    required String username,
  }) async {
    final refresh = refreshToken.trim();
    final access = accessToken.trim();
    if (refresh.isEmpty || access.isEmpty) return false;
    _refreshToken = refresh;
    _accessToken = access;
    _accessExpiry = _jwtExpiry(access);
    final source = _source;
    if (source != null) {
      source.data['account'] = [
        'web-session',
        username.isEmpty ? 'Iwara' : username
      ];
      source.data['iwaraRefreshToken'] = refresh;
      source.data['iwaraUsername'] = username.isEmpty ? 'Iwara' : username;
      try {
        await source.saveData();
      } catch (_) {}
    }
    accountChanges.value++;
    return true;
  }

  /// Completes login from a refresh token obtained via WebView login.
  /// Returns the user's display name on success, or null on failure.
  Future<String?> loginWithRefreshToken(String refreshToken) async {
    final trimmed = refreshToken.trim();
    if (trimmed.isEmpty) return null;
    // Validate it is a non-expired refresh_token JWT when decodable.
    final expiry = _jwtExpiry(trimmed);
    if (expiry != null && expiry.isBefore(DateTime.now().toUtc())) return null;
    try {
      final access = await _exchangeAccessToken(trimmed);
      if (access == null) return null;
      var username = '';
      try {
        final (uStatus, uData) = await transport(
            'GET',
            Uri.parse('$iwaraApiUrl/user'),
            await _headers(bearer: access),
            null);
        if (uStatus == 200 && uData['user'] is Map) {
          final user = Map<String, dynamic>.from(uData['user'] as Map);
          username = (user['name'] ?? user['username'] ?? '').toString();
        }
      } catch (_) {}
      _accessToken = access;
      _accessExpiry = _jwtExpiry(access);
      _refreshToken = trimmed;

      final source = _source;
      if (source != null) {
        // Store ['token', refreshToken] marker so isLogin is true, while
        // _refreshAccess prefers iwaraRefreshToken.
        source.data['account'] = [
          'web-login',
          username.isEmpty ? 'Iwara' : username
        ];
        source.data['iwaraRefreshToken'] = trimmed;
        source.data['iwaraUsername'] = username.isEmpty ? 'Iwara' : username;
        try {
          await source.saveData();
        } catch (_) {}
      }
      accountChanges.value++;
      return username.isEmpty ? 'Iwara' : username;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _exchangeAccessToken(String refreshToken) async {
    final (status, data) = await transport(
        'POST',
        Uri.parse('$iwaraApiUrl/user/token'),
        await _headers(bearer: refreshToken),
        null);
    if (status != 200) return null;
    final access = data['accessToken'];
    return access is String && access.isNotEmpty ? access : null;
  }

  /// Returns a valid access token, refreshing when expired or expired 401 retry.
  Future<String?> getAccessToken({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _accessToken != null &&
        (_accessExpiry == null ||
            _accessExpiry!.isAfter(
                DateTime.now().toUtc().add(const Duration(minutes: 1))))) {
      return _accessToken;
    }
    return _refreshing ??=
        _refreshAccess().whenComplete(() => _refreshing = null);
  }

  Future<String?> _refreshAccess() async {
    var refresh =
        _refreshToken ?? _source?.data['iwaraRefreshToken'] as String?;
    final source = _source;

    // Restore saved credentials from source.data when app restarted.
    final acc = source?.data['account'];
    final isPasswordAccount = acc is List &&
        acc.isNotEmpty &&
        acc.first.toString() != 'web-login' &&
        acc.first.toString() != 'web-session';
    if (refresh == null && isPasswordAccount) {
      final list = source!.data['account'] as List;
      if (list.length >= 2) {
        final ok = await login(list[0].toString(), list[1].toString());
        if (ok) return _accessToken;
        return null;
      }
    }
    if (refresh == null) return null;
    try {
      final token = await _exchangeAccessToken(refresh);
      if (token != null) {
        _accessToken = token;
        _accessExpiry = _jwtExpiry(token);
        _refreshToken = refresh;
        return token;
      }
      // Refresh token rejected -> try full re-login with saved credentials.
      if (isPasswordAccount) {
        final list = source!.data['account'] as List;
        if (list.length >= 2) {
          final ok = await login(list[0].toString(), list[1].toString());
          return ok ? _accessToken : null;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> logout() async {
    IwaraAccountApi._invalidate();
    _accessToken = null;
    _accessExpiry = null;
    _refreshToken = null;
    final source = _source;
    if (source != null) {
      source.data.remove('account');
      source.data.remove('iwaraRefreshToken');
      source.data.remove('iwaraUsername');
      try {
        await source.saveData();
      } catch (_) {}
    }
    accountChanges.value++;
  }

  /// Authenticated API call returning JSON map or null. Auto-retries once with
  /// a refreshed access token on HTTP 401/403.
  Future<Map<String, dynamic>?> authedRequest(String method, Uri uri,
      {Object? body}) async {
    var token = await getAccessToken();
    if (token == null) return null;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final (status, data) =
            await transport(method, uri, await _headers(bearer: token), body);
        if (status == 401 || status == 403) {
          if (attempt == 0) {
            token = await getAccessToken(forceRefresh: true);
            if (token == null) return null;
            continue;
          }
          return null;
        }
        if (status >= 200 && status < 300) return data;
        return null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}

/// Iwara authenticated listing & favorite methods (favorites, likes, follow feed).
class IwaraAccountApi {
  final IwaraAuth auth;
  IwaraAccountApi({IwaraAuth? auth}) : auth = auth ?? IwaraAuth.instance;

  // Only share the first page within a single account and request epoch.
  static (ComicSource, int, int, int)? _owner;
  static Future<Res<List<IwaraVideoBrief>>>? _inFlight;
  static Res<List<IwaraVideoBrief>>? _firstPage;
  static final _age = Stopwatch();

  static void _invalidate() {
    _owner = null;
    _firstPage = null;
    _inFlight = null;
  }

  /// Favorites/liked videos (`GET /favorites/videos`).
  /// [page] is 1-based for PicaComic conventions.
  Future<Res<List<IwaraVideoBrief>>> getFavorites(int page,
      {int limit = 32, bool allowCached = false}) async {
    final source = ComicSource.find(iwaraKey);
    if (page > 1 || source == null || !source.isLogin) {
      return _fetchFavorites(page, limit);
    }
    final owner = (
      source,
      source.requestEpoch.value,
      IwaraAuth.accountChanges.value,
      limit
    );
    if (owner != _owner) {
      _invalidate();
      _owner = owner;
    }
    if (allowCached &&
        _firstPage != null &&
        _age.elapsed < const Duration(seconds: 45)) {
      Log.info('Iwara', 'Favorites first page cache hit');
      return _firstPage!;
    }
    final pending = _inFlight;
    if (pending != null) return pending;
    final request = _inFlight = _fetchFavorites(1, limit);
    try {
      final result = await request;
      if (identical(_inFlight, request) &&
          !result.error &&
          owner.$3 == IwaraAuth.accountChanges.value &&
          source.isLogin) {
        _firstPage = result;
        _age
          ..reset()
          ..start();
      }
      return result;
    } finally {
      if (identical(_inFlight, request)) _inFlight = null;
    }
  }

  Future<Res<List<IwaraVideoBrief>>> _fetchFavorites(
      int page, int limit) async {
    if (page < 1) page = 1;
    final uri = Uri.parse('$iwaraApiUrl/favorites/videos')
        .replace(queryParameters: {'page': '${page - 1}', 'limit': '$limit'});
    final data = await auth.authedRequest('GET', uri);
    if (data == null) {
      return const Res.error('Iwara 收藏加载失败，请检查登录状态或网络后重试');
    }
    return _parseBriefList(data, page, limit, unwrapVideo: true);
  }

  /// Followed authors' latest videos feed (`GET /videos?subscribed=true`).
  Future<Res<List<IwaraVideoBrief>>> getSubscribedFeed(int page,
      {int limit = 32}) async {
    if (page < 1) page = 1;
    final uri = Uri.parse('$iwaraApiUrl/videos').replace(queryParameters: {
      'subscribed': 'true',
      'sort': 'date',
      'rating': 'all',
      'page': '${page - 1}',
      'limit': '$limit',
    });
    final data = await auth.authedRequest('GET', uri);
    if (data == null) {
      return const Res.error('Iwara 关注推送加载失败，请检查登录状态或网络后重试');
    }
    return _parseBriefList(data, page, limit, unwrapVideo: false);
  }

  /// Like/unlike a video (also adds/removes from network favorites).
  Future<Res<bool>> setLiked(String videoId, {required bool liked}) async {
    if (videoId.trim().isEmpty) return const Res.error('Invalid video id');
    final uri =
        Uri.parse('$iwaraApiUrl/video/${Uri.encodeComponent(videoId)}/like');
    final data = await auth.authedRequest(liked ? 'POST' : 'DELETE', uri);
    if (data == null) {
      return const Res.error('操作失败，请检查登录状态或网络');
    }
    _invalidate();
    return Res(true);
  }

  /// Reads whether the current account has liked this video.
  Future<Res<bool>> getLiked(String videoId) async {
    if (videoId.trim().isEmpty) return const Res.error('Invalid video id');
    final uri = Uri.parse('$iwaraApiUrl/video/${Uri.encodeComponent(videoId)}');
    final data = await auth.authedRequest('GET', uri);
    if (data == null || data['liked'] is! bool) {
      return const Res.error('无法读取 Iwara 收藏状态，请检查登录状态或网络');
    }
    return Res(data['liked'] as bool);
  }

  static Res<List<IwaraVideoBrief>> _parseBriefList(
      Map<String, dynamic> data, int page, int limit,
      {required bool unwrapVideo}) {
    final results = data['results'];
    if (results is! List || IwaraParser.errorCode(data) != null) {
      return const Res.error('Iwara 列表数据异常，请重试');
    }
    if (results.isEmpty) return Res([], subData: page);
    final items = <IwaraVideoBrief>[];
    final seen = <String>{};
    for (final entry in results) {
      if (entry is! Map) continue;
      Map<String, dynamic> map = Map<String, dynamic>.from(entry);
      if (unwrapVideo && map['video'] is Map) {
        map = Map<String, dynamic>.from(map['video'] as Map);
      }
      try {
        final brief = IwaraParser.brief(map);
        if (seen.add(brief.id)) items.add(brief);
      } on FormatException {
        continue;
      }
    }
    if (items.isEmpty) return const Res.error('Iwara 视频数据异常，请重试');
    final hasMore = data['count'] is num
        ? page * limit < (data['count'] as num).toInt()
        : items.length >= limit;
    return Res(items, subData: hasMore ? page + 1 : page);
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';

import 'models.dart';
import 'parser.dart';
import 'web_session.dart';
import 'site.dart';
import 'browser_session.dart';
import 'native_session.dart';
import 'catalog_cache.dart';
import 'login_cookies.dart';

export 'site.dart';

class MissAvNetwork {
  MissAvNetwork({ComicSource? source})
      : source = source ?? ComicSource.find(missavKey),
        _epoch = (source ?? ComicSource.find(missavKey))?.requestEpoch.value,
        _createDio = logDio,
        browserSessions = MissAvBrowserSessions.shared;

  MissAvNetwork.forTesting(
      {required ComicSource source,
      required Dio Function(BaseOptions) dioFactory,
      this.browserSessions})
      : source = source,
        _epoch = source.requestEpoch.value,
        _createDio = dioFactory;

  MissAvNetwork._renew(this.source, this._createDio, this.browserSessions)
      : _epoch = source?.requestEpoch.value;

  MissAvNetwork renewedSession() =>
      MissAvNetwork._renew(source, _createDio, browserSessions)
        .._sessionEpoch = sessionEpoch;

  static final sessionChanges = ValueNotifier<int>(0);
  static final accountChanges = ValueNotifier<int>(0);
  static final missedSessionChanges = <int>[];
  static final _logouts = <ComicSource, Future<void>>{};
  static final _cookieImports = <ComicSource>{};
  bool get sessionResetting => _logouts.containsKey(source);
  bool get canRenewSession =>
      source != null &&
      identical(ComicSource.find(missavKey), source) &&
      appdata.appSettings.isComicSourceEnabled(missavKey) &&
      !sessionResetting;

  final ComicSource? source;
  final int? _epoch;
  final Dio Function(BaseOptions) _createDio;
  final MissAvBrowserSessions? browserSessions;
  int _sessionEpoch = 0;
  int get sessionEpoch => _sessionEpoch;
  static const baseUrl = MissAvParser.baseUrl;
  static const homePath = MissAvSite.homePath;
  static const favoritePath = MissAvSite.favoritePath;
  static const sortOptions = {
    'released_at': '发行日期',
    'published_at': '更新日期',
    'saved': '收藏数',
    'today_views': '今日观看',
    'weekly_views': '本周观看',
    'monthly_views': '本月观看',
    'views': '总观看',
  };
  static const filterOptions = {
    'individual': '单人',
    'multiple': '多人',
    'english-subtitle': '英文字幕',
  };
  List<MissAvLink>? _navigation;
  String? _navigationLanguage;
  final _csrfTokens = <String, String>{};
  static Future<void>? _favoriteWrites;
  static final _favoriteReads =
      <(ComicSource, int, String), _MissAvFavoriteRead>{};

  String get language {
    final value = source?.data['siteLanguage'];
    return value is String && MissAvSite.languages.containsKey(value)
        ? value
        : 'cn';
  }

  String sitePath(String path) => MissAvSite.localize(path, language);

  Future<void> setLanguage(String value) async {
    if (!available || !MissAvSite.languages.containsKey(value)) return;
    source!.data['siteLanguage'] = value;
    _navigation = null;
    await source!.saveData();
  }

  Future<String?> browserUserAgent() async {
    final uri = Uri.parse(baseUrl);
    final cookies = SingleInstanceCookieJar.instance?.loadForRequest(uri);
    if (cookies?.any((c) => c.name == 'cf_clearance' && c.value.isNotEmpty) ==
        true) {
      final verified = await savedCloudflareUserAgent(uri);
      if (verified != null) return verified;
    }
    final value = source?.data['userAgent'];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  bool get available =>
      source != null &&
      identical(ComicSource.find(missavKey), source) &&
      appdata.appSettings.isComicSourceEnabled(missavKey) &&
      !sessionResetting &&
      source!.requestEpoch.value == _epoch;

  BaseOptions _options({String? referer}) => BaseOptions(
        responseType: ResponseType.plain,
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 20),
        extra: {'sourceKey': missavKey},
        headers: {
          'User-Agent': source?.data['userAgent'] is String
              ? source!.data['userAgent'] as String
              : webUA,
          'Accept-Language': language == 'cn'
              ? 'zh-CN,zh;q=0.9,en;q=0.8'
              : '$language,en;q=0.8',
          if (referer != null) 'Referer': referer,
        },
      );

  Future<Res<Response<T>>> _request<T>(String method, String path,
      {Object? data,
      bool form = false,
      Map<String, String> headers = const {},
      Duration? timeout,
      bool isolatedCookies = false,
      CookieJarSql? loginJar,
      CancelToken? cancelToken}) async {
    if (!available) return const Res.error('漫画源已关闭或已变更');
    if (cancelToken?.isCancelled == true)
      return const Res.error('Request cancelled');
    final url = MissAvParser.siteUrl(path);
    if (url == null) return const Res.error('Invalid MissAV URL');
    final useBrowser = !isolatedCookies && loginJar == null;
    final blocked =
        useBrowser ? browserSessions?.blockedResponse(source!, url) : null;
    if (blocked != null) return _browserResponse<T>(blocked);
    final browser = useBrowser ? browserSessions?.forSource(source!) : null;
    if (browser != null) {
      return _browserRequest<T>(browser, method, url,
          data: data,
          form: form,
          headers: headers,
          timeout: timeout,
          cancelToken: cancelToken);
    }
    final options = _options(referer: '$baseUrl/')..headers.addAll(headers);
    if (loginJar != null) {
      options.followRedirects = false;
      if (method == 'POST' && RegExp(r'^/[a-z]{2}/api/login$').hasMatch(path)) {
        // Localized login returns JSON on success, but may still redirect on
        // edge/session failures; verify account state afterwards.
        options.validateStatus = (status) =>
            status != null &&
            ((status >= 200 && status < 300) || status == 302);
      }
    }
    if (timeout != null) {
      options.connectTimeout = options.receiveTimeout = timeout;
    }
    final dio = _createDio(options);
    final cancellation = cancelToken ?? CancelToken();
    void invalidate() {
      if (!available) cancellation.cancel('Source changed');
    }

    source?.requestEpoch.addListener(invalidate);
    final jar = loginJar ?? SingleInstanceCookieJar.instance;
    if (jar != null && !isolatedCookies) {
      dio.interceptors.add(CookieManagerSql(jar));
    }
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
          data: data,
          cancelToken: cancellation);
      if (!available) return const Res.error('漫画源已关闭或已变更');
      final status = response.statusCode ?? 0;
      if (status == 401 || status == 419) {
        return Res(null, errorMessage: 'Login expired', subData: status);
      }
      if (status >= 400) {
        return Res(null,
            errorMessage: 'HTTP $status', subData: status, errorCause: null);
      }
      return Res(response);
    } on CloudflareException catch (error) {
      if (!available) return const Res.error('漫画源已关闭或已变更');
      return Res.error(error.toString(), errorCause: error);
    } on DioException catch (error) {
      if (!available) return const Res.error('漫画源已关闭或已变更');
      if (error.response?.statusCode == 401 ||
          error.response?.statusCode == 419) {
        return Res(null,
            errorMessage: 'Login expired',
            subData: error.response?.statusCode,
            errorCause: error);
      }
      if (error.response?.statusCode != null) {
        return Res.error('HTTP ${error.response!.statusCode}',
            errorCause: error);
      }
      return Res(null,
          errorMessage: 'Network request failed',
          subData: SourceNetworkPolicy.instance.classify(error),
          errorCause: error);
    } catch (error) {
      return Res.error(error.runtimeType.toString(), errorCause: error);
    } finally {
      source?.requestEpoch.removeListener(invalidate);
      dio.close(force: true);
    }
  }

  Future<Res<Response<T>>> _browserRequest<T>(
      MissAvBrowserConnection browser, String method, String url,
      {Object? data,
      bool form = false,
      Map<String, String> headers = const {},
      Duration? timeout,
      CancelToken? cancelToken}) async {
    final cancellation = cancelToken ?? CancelToken();
    void invalidate() {
      if (!available) cancellation.cancel('Source changed');
    }

    source!.requestEpoch.addListener(invalidate);
    try {
      if (cancellation.isCancelled) return const Res.error('Request cancelled');
      final result = await browserSessions!.fetch(
          browser,
          MissAvBrowserRequest(
              url: url,
              method: method,
              data: data,
              form: form,
              headers: headers,
              cancelToken: cancellation,
              timeout: timeout ?? const Duration(seconds: 20)));
      if (!available) return const Res.error('漫画源已关闭或已变更');
      if (cancellation.isCancelled) return const Res.error('Request cancelled');
      if (!browser.isCurrent())
        return const Res.error('Browser session changed');
      return _browserResponse<T>(result);
    } catch (error) {
      if (!available) return const Res.error('漫画源已关闭或已变更');
      if (cancellation.isCancelled) return const Res.error('Request cancelled');
      if (error is SourceNetworkException &&
          error.kind == SourceNetworkErrorKind.circuitOpen) {
        return const Res.error('请求暂时冷却，请稍后重试');
      }
      // A sent browser write must never be replayed through a second transport.
      return const Res.error('Browser request failed');
    } finally {
      source!.requestEpoch.removeListener(invalidate);
    }
  }

  Res<Response<T>> _browserResponse<T>(MissAvBrowserResponse result) {
    final realUrl = MissAvParser.siteUrl(result.url);
    if (realUrl == null) return const Res.error('Invalid MissAV response URL');
    if (result.challenge ||
        isCloudflareChallengePage(result.body, result.status)) {
      return Res.error(CloudflareException(realUrl).toString());
    }
    if (result.status == 401 || result.status == 419)
      return Res(null, errorMessage: 'Login expired', subData: result.status);
    if (result.blocked && result.status == 409) {
      return const Res.error('网页内验证尚未完成，请在当前页面完成验证');
    }
    if (result.status == 429) {
      return Res(null,
          errorMessage: 'HTTP 429：请求过于频繁，请稍后重试', subData: result.retryAfter);
    }
    if (result.status >= 400) return Res.error('HTTP ${result.status}');
    if (result.status < 200 || result.status >= 300)
      return const Res.error('Invalid HTTP response');
    return Res(Response<T>(
        requestOptions: RequestOptions(path: realUrl),
        statusCode: result.status,
        data: result.body as T));
  }

  Future<Res<Response<String>>> getDocument(String path,
          {CancelToken? cancelToken, Duration? timeout}) =>
      _request<String>('GET', path, cancelToken: cancelToken, timeout: timeout);

  Future<Res<List<MissAvVideoBrief>>> getList(String path, int page,
      {Map<String, String> query = const {}, CancelToken? cancelToken}) async {
    if (!available) return const Res.error('漫画源已关闭或已变更');
    if (MissAvSite.routeKey(path) != 'saved') {
      return _getList(path, page, query: query, cancelToken: cancelToken);
    }
    if (cancelToken?.isCancelled == true)
      return const Res.error('Request cancelled');
    final keys = query.keys.toList()..sort();
    final key = (
      source!,
      _epoch!,
      jsonEncode([
        sitePath(path),
        page,
        {for (final key in keys) key: query[key]}
      ])
    );
    var shared = _favoriteReads[key];
    if (shared == null) {
      shared = _MissAvFavoriteRead();
      _favoriteReads[key] = shared;
      final read = shared;
      read.result = _getList(path, page, query: query, cancelToken: read.cancel)
          .then<Res<List<MissAvVideoBrief>>>((result) => result,
              onError: (Object _) => const Res<List<MissAvVideoBrief>>.error(
                  'Favorite request failed'))
          .whenComplete(() {
        read.finished = true;
        if (identical(_favoriteReads[key], read)) _favoriteReads.remove(key);
      });
    }
    final owner = Object(), read = shared;
    read.owners.add(owner);
    try {
      final result = cancelToken == null
          ? await read.result
          : await Future.any([
              read.result,
              cancelToken.whenCancel.then((_) =>
                  const Res<List<MissAvVideoBrief>>.error('Request cancelled'))
            ]);
      return available && cancelToken?.isCancelled != true
          ? result
          : const Res.error('Request cancelled');
    } finally {
      read.owners.remove(owner);
      if (read.owners.isEmpty && !read.finished) {
        read.cancel.cancel('No active favorite readers');
        if (identical(_favoriteReads[key], read)) _favoriteReads.remove(key);
      }
    }
  }

  Future<Res<List<MissAvVideoBrief>>> _getList(String path, int page,
      {Map<String, String> query = const {}, CancelToken? cancelToken}) async {
    if (page < 1) return const Res.error('Invalid page');
    final url = MissAvParser.siteUrl(sitePath(path));
    if (url == null) return const Res.error('Invalid MissAV URL');
    final uri = Uri.parse(url);
    final result = await getDocument(
        uri.replace(queryParameters: {
          ...uri.queryParameters,
          ...query,
          'page': '$page',
        }).toString(),
        cancelToken: cancelToken);
    if (result.error) return Res.fromErrorRes(result, subData: result.subData);
    if (result.data.realUri.path.endsWith('/login')) {
      return const Res.error('Login expired');
    }
    final body = result.data.data ?? '';
    try {
      return Res(
          MissAvParser.videoList(body, pageUrl: result.data.realUri.toString()),
          subData: MissAvParser.lastPage(body,
              pageUrl: result.data.realUri.toString()));
    } catch (error) {
      return MissAvSite.routeKey(result.data.realUri.toString()) == 'saved'
          ? const Res.error('MissAV 收藏列表暂时无法读取，请刷新重试')
          : Res.error('Failed to parse MissAV list: ${error.runtimeType}');
    }
  }

  Future<Res<List<MissAvLink>>> getNavigation() async {
    if (!available) return const Res.error('漫画源已关闭或已变更');
    if (_navigation != null && _navigationLanguage == language)
      return Res(_navigation!);
    final result = await getDocument(sitePath(homePath));
    if (result.error) return Res.fromErrorRes(result);
    _navigation = MissAvParser.navigation(result.data.data ?? '',
        pageUrl: result.data.realUri.toString());
    _navigationLanguage = language;
    return Res(_navigation!);
  }

  Future<Res<List<MissAvVideoBrief>>> _section(String kind, int page) async {
    final navigation = await getNavigation();
    if (navigation.error) return Res.fromErrorRes(navigation);
    final link = navigation.data.where((l) => l.kind == kind).firstOrNull;
    if (link == null) return const Res.error('MissAV 分区入口未找到');
    return getList(link.url, page);
  }

  Future<Res<List<MissAvVideoBrief>>> getLatest(int page) =>
      _section('new', page);

  Future<Res<List<MissAvVideoBrief>>> getPopular(int page) =>
      _section('today-hot', page);

  Future<Res<List<MissAvVideoBrief>>> search(String keyword, int page) async {
    final value = keyword.trim();
    if (value.isEmpty) return const Res.error('Invalid search');
    final browser = source == null ? null : browserSessions?.forSource(source!);
    if (browser != null) {
      // Inside a live first-party WebView session the normal search route works
      // and matches what the dedicated search page renders.
      return getList('/cn/search/${Uri.encodeComponent(value)}', page);
    }
    return getList(sitePath('/cn/legacy'), page, query: {'keyword': value});
  }

  Future<Res<List<MissAvVideoBrief>>> getFavorites(int page) =>
      getList(favoritePath, page);

  Future<Res<MissAvCatalog>> getCatalog(String kind,
      {String? url, CancelToken? cancelToken}) async {
    if (!{'genres', 'makers', 'actresses'}.contains(kind))
      return const Res.error('Invalid category');
    final selectedLanguage = language;
    final result = await getDocument(sitePath(url ?? '/cn/$kind'),
        cancelToken: cancelToken);
    if (result.error) return Res.fromErrorRes(result);
    final parsed = MissAvParser.catalog(
        result.data.data ?? '', result.data.realUri.toString(), kind);
    if (parsed.links.isEmpty ||
        MissAvSite.routeKey(result.data.realUri.toString()) != kind) {
      return const Res.error('分类目录未加载成功，已保留本地数据');
    }
    final actualLanguage =
        MissAvSite.languageOf(result.data.realUri.toString()) ??
            selectedLanguage;
    final otherLanguage = actualLanguage == 'en' ? 'cn' : 'en';
    final cache = MissAvCatalogCache(source!);
    final other = cache.read(kind, otherLanguage,
        page: int.tryParse(Uri.parse(result.data.realUri.toString())
                    .queryParameters['page'] ??
                '1') ??
            1);
    final catalog = MissAvCatalog(
        other == null
            ? parsed.links
            : MissAvParser.bilingualLinks(parsed.links, actualLanguage,
                other.catalog.links, otherLanguage),
        nextUrl: parsed.nextUrl);
    if (!available || cancelToken?.isCancelled == true) {
      return const Res.error('Request cancelled');
    }
    final page = int.tryParse(
            Uri.parse(result.data.realUri.toString()).queryParameters['page'] ??
                '1') ??
        1;
    try {
      await cache.write(kind, actualLanguage, page, catalog);
    } catch (_) {
      Log.warning('MissAV', 'Catalog snapshot could not be persisted');
    }
    return Res(catalog);
  }

  Future<Res<MissAvVideo>> getDetail(String id,
      {CancelToken? cancelToken, bool alternateNames = false}) async {
    final selectedLanguage = language;
    final videoId = missAvHistoryVideoId(id);
    if (videoId == null) return const Res.error('Invalid MissAV ID');
    String url;
    try {
      url = sitePath(MissAvVideoUrl.urlFor(videoId, language: language));
    } on ArgumentError {
      return const Res.error('Invalid MissAV ID');
    }
    final result = await getDocument(url, cancelToken: cancelToken);
    if (result.error) return Res.fromErrorRes(result);
    if (result.data.realUri.path.endsWith('/login')) {
      return const Res.error('Login expired');
    }
    try {
      final body = result.data.data ?? '';
      final video = parseDetailDocument(body, result.data.realUri.toString());
      if (!alternateNames || video.links.isEmpty) return Res(video);
      final otherLanguage = selectedLanguage == 'en' ? 'cn' : 'en';
      final counterpart = await getDocument(
          MissAvSite.localize(video.url, otherLanguage),
          cancelToken: cancelToken,
          timeout: const Duration(seconds: 5));
      if (!available || cancelToken?.isCancelled == true)
        return const Res.error('Request cancelled');
      var other = <MissAvLink>[];
      if (!counterpart.error &&
          MissAvSite.languageOf(counterpart.data.realUri.toString()) ==
              otherLanguage) {
        try {
          final alternate = MissAvParser.detail(
              counterpart.data.data ?? '', counterpart.data.realUri.toString());
          if (alternate.brief.id == video.brief.id) other = alternate.links;
        } on FormatException {
          // Optional names do not invalidate the verified primary detail.
        }
      }
      return Res(MissAvVideo(
          brief: video.brief,
          url: video.url,
          itemId: video.itemId,
          description: video.description,
          originalTitle: video.originalTitle,
          releaseDate: video.releaseDate,
          recommendations: video.recommendations,
          links: MissAvParser.bilingualLinks(video.links,
              MissAvSite.languageOf(video.url) ?? '', other, otherLanguage)));
    } on FormatException {
      return const Res.error('无法解析 MissAV 影片详情');
    }
  }

  MissAvVideo parseDetailDocument(String body, String url) {
    final video = MissAvParser.detail(body, url);
    final token = MissAvParser.csrf(body);
    if (video.itemId != null && available) {
      source!.data['missavAccountProbePath'] =
          '/api/items/${video.itemId}/view';
      _csrfTokens.remove(video.itemId);
      if (_csrfTokens.length >= 32) _csrfTokens.clear();
      if (token?.isNotEmpty == true) _csrfTokens[video.itemId!] = token!;
    }
    return video;
  }

  Future<Res<MissAvFavoriteState>> getFavoriteState(String itemId,
      {CancelToken? cancelToken}) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(itemId))
      return const Res.error('Invalid item ID');
    final result = await _request<String>('GET', '/api/items/$itemId/view',
        headers: const {'Accept': 'application/json'},
        cancelToken: cancelToken);
    if (result.error) return Res.fromErrorRes(result);
    try {
      final body = jsonDecode(result.data.data ?? '');
      if (body is! Map || body['saved'] is! bool)
        return const Res.error('收藏状态响应无效');
      return Res(MissAvFavoriteState(
          saved: body['saved'] as bool, authenticated: body['user'] is Map));
    } on FormatException {
      return const Res.error('收藏状态响应无效');
    }
  }

  Future<Res<bool>> getAccountState({List<Cookie>? cookies}) =>
      _checkAccount(cookies: cookies);

  Future<Res<bool>> _checkAccount(
      {List<Cookie>? cookies, CookieJarSql? loginJar}) async {
    final configured = source?.data['missavAccountProbePath'];
    final path = configured is String &&
            RegExp(r'^/api/items/[A-Za-z0-9_-]{1,100}/view$')
                .hasMatch(configured)
        ? configured
        : '/api/actresses/1016525/view';
    final result = await _request<String>('GET', path,
        timeout: const Duration(seconds: 8),
        loginJar: loginJar,
        isolatedCookies: cookies != null,
        headers: {
          'Accept': 'application/json',
          if (cookies != null)
            'Cookie': cookies.map((c) => '${c.name}=${c.value}').join('; '),
        });
    if (result.error) {
      if (result.subData == 401) return const Res(false);
      return Res.fromErrorRes(result);
    }
    final authenticated = missAvResponseAuthentication(result.data.data ?? '');
    if (authenticated == null) return const Res.error('账号状态响应无效');
    final updated = <Cookie>[];
    for (final value in result.data.headers['set-cookie'] ?? <String>[]) {
      try {
        updated.add(Cookie.fromSetCookieValue(value)..domain ??= 'missav.ai');
      } on FormatException {
        // A malformed optional cookie does not turn a user response into login.
      }
    }
    return Res(authenticated, subData: updated);
  }

  Future<void> refreshAccount() async {
    if (!available || _cookieImports.contains(source)) return;
    final current = source!;
    final revision = current.data['missavAccountRevision'];
    var cookies =
        SingleInstanceCookieJar.instance?.loadForRequest(Uri.parse(baseUrl)) ??
            <Cookie>[];
    try {
      final importedAccount = current.data['account'] == 'cookie' &&
          cookies.any((cookie) =>
              isMissAvCookie(cookie) &&
              !keepMissAvCookie(cookie) &&
              cookie.value.isNotEmpty);
      if (!hasMissAvSessionCookies(cookies) && !importedAccount) {
        cookies = await readMissAvNativeCookies(Uri.parse(baseUrl))
            .timeout(const Duration(seconds: 3));
      }
      if (!available || current.data['missavAccountRevision'] != revision)
        return;
      final browser = browserSessions?.forSource(current);
      if (browser == null &&
          !current.isLogin &&
          !hasMissAvSessionCookies(cookies)) return;
      final result =
          await getAccountState(cookies: browser == null ? cookies : null);
      if (!available ||
          result.error ||
          current.data['missavAccountRevision'] != revision) return;
      if (result.data) {
        if (!current.isLogin) {
          await publishWebSession(
              source: current,
              cookies: cookies,
              userAgent: await browserUserAgent() ?? webUA,
              preserveAccount: true,
              isCurrent: () => available);
        }
      } else {
        await expireAccount();
      }
    } catch (_) {
      // A challenge, unavailable native reader or timeout is not a logout.
    }
  }

  Future<void> expireAccount() async {
    if (!available || source?.isLogin != true) return;
    final current = source!;
    final data = current.data;
    const keys = ['account', 'missavPrivateLists', 'missavAccountRevision'];
    final previous = {
      for (final key in keys)
        if (data.containsKey(key)) key: data[key],
    };
    final epoch = current.requestEpoch.value;
    current.data.remove('account');
    current.data.remove('missavPrivateLists');
    current.data['missavAccountRevision'] =
        (current.data['missavAccountRevision'] as int? ?? 0) + 1;
    final revision = current.data['missavAccountRevision'];
    try {
      await current.saveData();
      if (available) accountChanges.value++;
    } catch (_) {
      if (current.requestEpoch.value == epoch &&
          identical(current.data, data) &&
          data['missavAccountRevision'] == revision) {
        for (final key in keys) {
          if (previous.containsKey(key)) {
            data[key] = previous[key];
          } else {
            data.remove(key);
          }
        }
      }
      rethrow;
    }
  }

  /// Signs the user in with email/password through the site's own JSON API.
  ///
  /// Keep the entire attempt separate from the active account until verified.
  Future<Res<bool>> loginWithPassword(
    String email,
    String password, {
    bool remember = true,
    bool Function()? isCurrent,
    Future<void> Function(List<Cookie>)? replaceNativeCookies,
  }) async {
    if (email.trim().isEmpty || password.isEmpty) {
      return const Res.error('请输入邮箱和密码');
    }
    final jar = SingleInstanceCookieJar.instance;
    if (!available || jar == null) return const Res.error('站点会话不可用');
    final current = source!;
    if (!_cookieImports.add(current)) return const Res.error('登录正在处理中');
    bool active() =>
        available &&
        identical(SingleInstanceCookieJar.instance, jar) &&
        (isCurrent?.call() ?? true);
    CookieJarSql? candidate;
    try {
      if (!active()) return const Res.error('登录已取消');
      candidate = CookieJarSql(':memory:');
      candidate.saveCookies(jar
          .loadCookiesForDomains(missAvCookieDomains)
          .where(keepMissAvCookie));
      final result = await _authenticatePassword(
          candidate, email, password, remember, active);
      if (result.error) return Res.fromErrorRes(result);
      if (!active()) return const Res.error('登录已取消');
      return await _commitLoginSession(
          result.data, jar, current, 'password', active, replaceNativeCookies);
    } finally {
      _cookieImports.remove(current);
      candidate?.dispose();
    }
  }

  Future<Res<List<Cookie>>> _authenticatePassword(
      CookieJarSql jar,
      String email,
      String password,
      bool remember,
      bool Function() active) async {
    final probe = await _checkAccount(loginJar: jar);
    if (probe.error) return Res.fromErrorRes(probe);
    if (!active()) return const Res.error('登录已取消');
    final loginPath = '/$language/api/login';
    final probeCookies = jar.loadForRequest(Uri.parse('$baseUrl/$language/'));
    final xsrfCookie =
        probeCookies.where((c) => c.name == 'XSRF-TOKEN').firstOrNull?.value;
    String? xsrfToken;
    try {
      if (xsrfCookie != null) xsrfToken = Uri.decodeComponent(xsrfCookie);
    } on FormatException {
      return const Res.error('登录凭据无效，请重试');
    }
    final result = await _request<Object?>('POST', loginPath,
        data: {
          'email': email.trim(),
          'password': password,
          'remember': remember,
        },
        loginJar: jar,
        headers: {
          'Accept': 'application/json',
          'X-Requested-With': 'XMLHttpRequest',
          if (xsrfToken != null) 'X-XSRF-TOKEN': xsrfToken,
        });
    if (result.error) {
      final status = result.subData ?? _statusOf(result.errorMessage);
      if (status == 422) return const Res.error('邮箱或密码错误');
      if (status == 429) return const Res.error('尝试次数过多，请稍后再试');
      if (status == 419) return const Res.error('页面会话已过期，请重试');
      return Res.fromErrorRes(result);
    }
    if (!active()) return const Res.error('登录已取消');
    // A 302 alone is inconclusive. A JSON response must include a user.
    final status = result.data.statusCode ?? 0;
    if (status < 300) {
      final rawBody = result.data.data;
      Object? user;
      if (rawBody is Map) {
        user = rawBody['user'];
      } else if (rawBody is String) {
        try {
          final decoded = jsonDecode(rawBody);
          if (decoded is Map) user = decoded['user'];
        } on FormatException {
          return const Res.error('登录响应无效');
        }
      }
      if (user is! Map) {
        // A 200 without a user payload means the form was rejected.
        return const Res.error('邮箱或密码错误');
      }
    }
    // The login response sets the session cookies via Set-Cookie headers;
    // verify the account is really authenticated before publishing.
    final state = await _checkAccount(loginJar: jar);
    if (state.error) return Res.fromErrorRes(state);
    if (!state.data) return const Res.error('邮箱或密码错误');
    final now = DateTime.now();
    final cookies = jar
        .loadCookiesForDomains(missAvCookieDomains)
        .where((c) =>
            c.value.isNotEmpty &&
            (c.expires == null || c.expires!.isAfter(now)))
        .toList();
    if (remember && !cookies.any((c) => c.name.startsWith('remember_web_'))) {
      return const Res.error('未收到保持登录凭据，请重新登录或使用网页登录');
    }
    return Res(cookies);
  }

  /// `_request` reports rejected statuses only as an `HTTP <code>` message, so
  /// read the code back out when the login handler needs it.
  static int? _statusOf(String? message) {
    final match = RegExp(r'^HTTP (\d{3})$').firstMatch(message?.trim() ?? '');
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// Publishes an already-validated cookie set as the active MissAV session.
  Future<Res<bool>> _commitLoginSession(
      List<Cookie> cookies,
      SingleInstanceCookieJar jar,
      ComicSource current,
      String method,
      bool Function() active,
      Future<void> Function(List<Cookie>)? replaceNativeCookies) async {
    final epoch = current.requestEpoch.value;
    try {
      final original = jar.loadCookiesForDomains(missAvCookieDomains);
      final replace = replaceNativeCookies ?? replaceMissAvNativeCookies;
      var nativeOriginal = original;
      if (replaceNativeCookies == null) {
        final native = await readMissAvNativeCookies(Uri.parse(baseUrl))
            .timeout(const Duration(seconds: 3));
        nativeOriginal = {
          for (final cookie in [...original, ...native].where(isMissAvCookie))
            (cookie.name, cookie.domain, cookie.path): cookie,
        }.values.toList();
      }
      final resume = jar.pauseResponseCookiesForDomains(missAvCookieDomains);
      var committed = false, nativeChanged = false;
      try {
        await browserSessions?.invalidateSource(current);
        if (!active()) return const Res.error('登录已取消');
        nativeChanged = true;
        await replace(cookies);
        if (!active()) return const Res.error('登录已取消');
        jar.replaceCookiesForDomains(missAvCookieDomains, cookies);
        committed = await publishWebSession(
            source: current,
            cookies: cookies,
            userAgent: await browserUserAgent() ?? webUA,
            accountMethod: method,
            isCurrent: active);
        if (!committed) return const Res.error('登录状态保存失败');
        current.invalidateRequests();
        sessionChanges.value++;
        return const Res(true);
      } finally {
        try {
          if (!committed &&
              current.requestEpoch.value == epoch &&
              !_logouts.containsKey(current)) {
            jar.replaceCookiesForDomains(missAvCookieDomains, original);
            if (nativeChanged) await replace(nativeOriginal);
          }
        } finally {
          resume();
        }
      }
    } catch (error) {
      Log.warning('MissAV', 'Account sync failed: ${error.runtimeType}');
      return Res.error(
          method == 'password' ? '登录状态保存失败，请重试' : 'Cookie 登录失败，请重试');
    }
  }

  Future<Res<bool>> loginWithCookies(String input,
      {bool Function()? isCurrent,
      Future<void> Function(List<Cookie>)? replaceNativeCookies}) async {
    final jar = SingleInstanceCookieJar.instance;
    if (!available || jar == null) return const Res.error('站点会话不可用');
    final current = source!;
    if (!_cookieImports.add(current)) return const Res.error('登录正在处理中');
    bool active() => available && (isCurrent?.call() ?? true);
    try {
      final values = parseMissAvCookieInput(input);
      final cookies = [
        for (final entry in values.entries)
          Cookie(entry.key, entry.value)
            ..domain = '.missav.ai'
            ..path = '/'
            ..secure = true,
      ];
      if (cookies.isEmpty) {
        return const Res.error('未读取到 Cookie');
      }
      final original = jar.loadCookiesForDomains(missAvCookieDomains);
      final names = cookies.map((c) => c.name).toSet();
      cookies.addAll(original
          .where((c) => keepMissAvCookie(c) && !names.contains(c.name)));
      final result = await getAccountState(cookies: cookies);
      if (!active()) return const Res.error('登录已取消');
      if (result.error) return Res.fromErrorRes(result);
      if (!result.data) return const Res.error('Cookie 已失效或未登录');
      final responseCookies = result.subData;
      if (responseCookies is List<Cookie>) {
        for (final cookie in responseCookies.where(isMissAvCookie)) {
          cookies.removeWhere((c) => c.name == cookie.name);
          final maxAge = cookie.maxAge;
          if (maxAge != null) {
            cookie.expires = DateTime.now().add(Duration(seconds: maxAge));
          }
          if (cookie.value.isNotEmpty &&
              (cookie.expires == null ||
                  cookie.expires!.isAfter(DateTime.now()))) {
            cookies.add(cookie);
          }
        }
      }
      return await _commitLoginSession(
          cookies, jar, current, 'cookie', active, replaceNativeCookies);
    } catch (_) {
      return const Res.error('Cookie 登录失败，请重试');
    } finally {
      _cookieImports.remove(current);
    }
  }

  Future<Res<bool>> addFavoriteFromDetail(
          {required String itemId, required String referer}) =>
      _serializeFavorite(() => _writeFavorite(itemId, referer, true));

  Future<Res<bool>> removeFavoriteFromDetail(
          {required String itemId, required String referer}) =>
      _serializeFavorite(() => _writeFavorite(itemId, referer, false));

  Future<Res<bool>> _serializeFavorite(Future<Res<bool>> Function() write) {
    final previous = _favoriteWrites;
    final pending = previous == null ? write() : previous.then((_) => write());
    late final Future<void> tail;
    void release() {
      if (identical(_favoriteWrites, tail)) _favoriteWrites = null;
    }

    tail = pending.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release());
    _favoriteWrites = tail;
    return pending;
  }

  Future<Res<bool>> _writeFavorite(
      String itemId, String referer, bool add) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(itemId))
      return const Res.error('Invalid item ID');
    final detailUrl = MissAvParser.siteUrl(referer);
    if (detailUrl == null) return const Res.error('Invalid MissAV URL');
    final cookies =
        SingleInstanceCookieJar.instance?.loadForRequest(Uri.parse(baseUrl));
    final xsrf =
        cookies?.where((c) => c.name == 'XSRF-TOKEN').firstOrNull?.value;
    String? decoded;
    try {
      if (xsrf != null) decoded = Uri.decodeComponent(xsrf);
    } on FormatException {
      return const Res.error('登录凭据无效，请重新登录');
    }
    final result = await _request<String>(
        add ? 'POST' : 'DELETE', '/api/items/$itemId/save',
        headers: {
          'Accept': 'application/json',
          'X-Requested-With': 'XMLHttpRequest',
          'Referer': detailUrl,
          if (decoded != null) 'X-XSRF-TOKEN': decoded,
          if (_csrfTokens[itemId] != null) 'X-CSRF-TOKEN': _csrfTokens[itemId]!
        });
    if (result.error) {
      // Treat an already-saved / already-removed write as idempotent success
      // instead of surfacing a hard error on a repeated favorite tap.
      final message = result.errorMessage;
      if (add && message == 'HTTP 409') return const Res(true);
      if (!add && message == 'HTTP 404') return const Res(true);
      return Res.fromErrorRes(result);
    }
    if (result.data.statusCode != (add ? 201 : 204)) {
      return const Res.error('收藏操作响应无效');
    }
    if (source!.data.remove('missavPrivateLists') != null) {
      try {
        await source!.saveData();
      } catch (_) {
        Log.warning(
            'MissAV', 'Favorite cache invalidation could not be persisted');
      }
    }
    return const Res(true);
  }

  Future<Res<bool>> mutateFavorite(String id, bool add) {
    // Serialize writes across details and the shared favorites page.
    return _serializeFavorite(() => _mutateFavorite(id, add));
  }

  Future<Res<bool>> _mutateFavorite(String id, bool add) async {
    final detail = await getDetail(id);
    if (detail.error) return Res.fromErrorRes(detail);
    final itemId = detail.data.itemId;
    if (itemId == null) return const Res.error('影片收藏标识未找到');
    final baseline = await getFavoriteState(itemId);
    if (baseline.error) return Res.fromErrorRes(baseline);
    if (!baseline.data.authenticated) return const Res.error('Login expired');
    if (baseline.data.saved == add) return const Res(true);
    final result = await _writeFavorite(itemId, detail.data.url, add);
    if (result.error) return Res.fromErrorRes(result);
    final verified = await getFavoriteState(itemId);
    if (verified.error ||
        !verified.data.authenticated ||
        verified.data.saved != add) {
      // Do not retry a potentially successful write when readback is unavailable.
      return const Res.error('收藏操作已发送，状态核查失败，请刷新后重试');
    }
    return const Res(true);
  }

  Future<void> logout(
      {bool resetSession = false,
      Future<List<Cookie>> Function(List<Cookie>, bool)? clearNativeCookies}) {
    final current = source;
    if (current == null) return Future.value();
    if (!identical(ComicSource.find(missavKey), current)) {
      return Future.error(StateError('MissAV source changed'));
    }
    final running = _logouts[current];
    if (running != null) return running;
    final completed = Completer<void>();
    _logouts[current] = completed.future;
    unawaited(_logoutSource(current, resetSession, clearNativeCookies)
        .then(completed.complete, onError: completed.completeError));
    return completed.future;
  }

  Future<void> _logoutSource(
      ComicSource current,
      bool resetSession,
      Future<List<Cookie>> Function(List<Cookie>, bool)?
          clearNativeCookies) async {
    final jar = SingleInstanceCookieJar.instance;
    final release = jar?.pauseResponseCookiesForDomains(missAvCookieDomains);
    _csrfTokens.clear();
    final invalidated = browserSessions?.invalidateSource(current);
    current.invalidateRequests();
    try {
      await invalidated;
      final stored = jar?.loadCookiesForDomains(missAvCookieDomains) ?? [];
      List<Cookie> retained = stored
          .where(
              (cookie) => keepMissAvCookie(cookie, resetSession: resetSession))
          .toList();
      try {
        retained = clearNativeCookies == null
            ? await clearMissAvNativeSession(
                storedCookies: stored,
                resetSession: resetSession,
                strict: false)
            : await clearNativeCookies(stored, resetSession);
      } catch (error) {
        // Logout must not be blocked by a stale WebView readback. The native
        // store is best effort; the request jar and account state are local.
        Log.warning('MissAV',
            'Logout cookie cleanup failed: ${safeNetworkError(error)}');
      }
      jar?.replaceCookiesForDomains(missAvCookieDomains, retained);
      final previous = current.data['account'];
      current.data['account'] = null;
      current.data.remove('missavPrivateLists');
      current.data['missavAccountRevision'] =
          (current.data['missavAccountRevision'] as int? ?? 0) + 1;
      try {
        await current.saveData();
      } catch (_) {
        current.data['account'] = previous;
        rethrow;
      }
    } finally {
      release?.call();
      _logouts.remove(current);
      accountChanges.value++;
      sessionChanges.value++;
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
    bool authenticated = true,
    bool preserveAccount = false,
    String accountMethod = 'web',
  }) async {
    final jar = SingleInstanceCookieJar.instance;
    final epoch = source.requestEpoch.value;
    if (jar == null ||
        _logouts.containsKey(source) ||
        (_cookieImports.contains(source) &&
            accountMethod != 'cookie' &&
            accountMethod != 'password') ||
        !isCurrent() ||
        userAgent.trim().isEmpty ||
        (authenticated &&
            (accountMethod == 'cookie'
                ? !cookies.any((cookie) =>
                    isMissAvCookie(cookie) && cookie.value.isNotEmpty)
                : !hasMissAvSessionCookies(cookies)))) {
      return false;
    }
    final data = source.data;
    final changingAccount =
        authenticated && (!preserveAccount || !source.isLogin);
    final keys = [
      if (changingAccount) ...[
        'account',
        'missavAccountRevision',
        'missavPrivateLists'
      ],
      'userAgent'
    ];
    final previous = {
      for (final key in keys)
        if (data.containsKey(key)) key: data[key],
    };
    final resume =
        jar.pauseResponseCookiesForDomains(const ['missav.ai', '.missav.ai']);
    var committed = false;
    try {
      if (changingAccount) {
        data['account'] = accountMethod;
        data['missavAccountRevision'] =
            (data['missavAccountRevision'] as int? ?? 0) + 1;
        data.remove('missavPrivateLists');
      }
      data['userAgent'] = userAgent.trim();
      await source.saveData();
      if (!isCurrent() ||
          !identical(source.data, data) ||
          source.requestEpoch.value != epoch ||
          _logouts.containsKey(source)) return false;
      committed = captureCookieList(cookies);
      if (committed && changingAccount) accountChanges.value++;
      return committed;
    } finally {
      try {
        if (!committed &&
            identical(source.data, data) &&
            source.requestEpoch.value == epoch &&
            !_logouts.containsKey(source)) {
          for (final key in keys) {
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

class _MissAvFavoriteRead {
  final cancel = CancelToken();
  final owners = <Object>{};
  late Future<Res<List<MissAvVideoBrief>>> result;
  bool finished = false;
}

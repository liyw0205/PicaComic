import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/hanime/dio_experiment.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/network/source_read_cache.dart';
import 'package:pica_comic/network/source_read_cache_test_support.dart';
import 'package:pica_comic/network/site_account_session.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_dio_factory.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'models.dart';
import 'parser.dart';
import 'browser_session.dart';

typedef HanimePageLoader = Future<Res<String>> Function(Uri, CancelToken);
typedef HanimeSubscribePoster = Future<Res<String>> Function(
    Uri detailUri, Map<String, String> fields);

class HanimeNetwork implements VideoPlaybackSource {
  static final ValueNotifier<int> accountChanges = ValueNotifier<int>(0);
  static final ValueNotifier<int> accountSessionChanges = ValueNotifier<int>(0);
  static bool _changingAccount = false;

  static int get accountSessionRevision => accountSessionChanges.value;

  static int? beginAccountSessionChange() {
    if (_changingAccount) return null;
    _changingAccount = true;
    return ++accountSessionChanges.value;
  }

  static void endAccountSessionChange(int revision) {
    if (revision != accountSessionRevision) return;
    _changingAccount = false;
    accountSessionChanges.value++;
  }

  HanimeNetwork(
      {ComicSource? source,
      HanimePageLoader? loader,
      HanimeSubscribePoster? poster,
      HanimeBrowserSessions? browserSessions})
      : _source = source ?? ComicSource.find(hanimeKey),
        _epoch = (source ?? ComicSource.find(hanimeKey))?.requestEpoch.value,
        _loader = loader ?? _loadPage,
        _cacheReads = loader == null,
        _poster = poster,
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
  /// Injected loaders are test seams: they must observe one request per call,
  /// so the shared read cache is bypassed for them.
  final bool _cacheReads;
  final SourceReadCache<String> _readCache = SourceReadCache.forSource(
    hanimeKey,
    ttl: const Duration(seconds: 30),
    maxEntries: 32,
    onEvent: (category, invalidation, hit) =>
        sourceReadCacheTelemetry(
            SourceNetworkPolicy.instance.bucketTelemetry(hanimeKey),
            category, invalidation, hit),
  );
  final HanimeSubscribePoster? _poster;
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
    final ua = verifiedBrowserUserAgentInMemory(uri) ??
        await savedCloudflareUserAgent(uri) ??
        webUA;
    final dio = SourceDioFactory.create(SourceDioConfig(
        sourceKey: hanimeKey,
        extra: {
          CookieManagerSql.responseGuardKey: () => !token.isCancelled,
        },
        responseType: ResponseType.plain,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 25),
        headers: {
          'User-Agent': ua,
          'Referer': '$hanimeBaseUrl/',
          'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8'
        },
        challengeHosts: const {'hanime1.me'}));
    try {
      final response =
          await dio.get<String>(uri.toString(), cancelToken: token);
      if (response.realUri.origin == uri.origin &&
          response.realUri.path == '/login' &&
          uri.path.startsWith('/user/')) {
        return const Res.error('Login expired');
      }
      if (response.realUri.origin != uri.origin ||
          response.realUri.path != uri.path ||
          uri.path == '/watch' &&
              response.realUri.queryParameters['v'] !=
                  uri.queryParameters['v']) {
        return const Res.error('Hanime 页面跳转异常，请重试');
      }
      return Res(response.data ?? '');
    } on CloudflareException catch (error) {
      return Res.error(error.toString(), errorCause: error);
    } on DioException catch (error) {
      return Res.error(
          error.type == DioExceptionType.cancel
              ? 'Cancelled'
              : error.response?.statusCode == null
                  ? 'Hanime 网络请求失败'
                  : 'HTTP ${error.response!.statusCode}',
          errorCause: error);
    } finally {
      dio.close(force: true);
    }
  }

  /// Drops cached page reads so the next explicit refresh re-fetches.
  /// The cache object is shared per source, so any instance can clear it.
  void dropReadCache() {
    if (_cacheReads) _readCache.clear(SourceCacheInvalidation.refresh);
  }

  Future<Res<T>> _read<T>(
      Uri uri, T Function(String) parse, CancelToken? cancelToken,
      {bool bypassCache = false}) async {
    final revision = accountSessionRevision;
    if (_cacheReads) _readCache.syncSession(revision);
    final category = inferSourceRequestCategory('GET', uri.path);
    final experimentOn = HanimeDioExperiment.enabled(appdata.implicitData);
    final useCache = _cacheReads && !experimentOn;
    final cached = useCache
        ? _readCache.read(uri, category,
            bypass: bypassCache, sessionRevision: revision)
        : null;
    if (cached != null) {
      try {
        return Res(parse(cached));
      } on FormatException {
        _readCache.remove(uri, sessionRevision: revision);
      }
    }
    final response = await _requestBody(uri, cancelToken);
    if (response.error) return Res.fromErrorRes(response);
    try {
      final parsed = parse(response.data);
      if (useCache) {
        _readCache.write(
            uri, category, response.data, sessionRevision: revision);
      }
      return Res(parsed);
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
          'Page parsing failed: path=${uri.path}; reason=$reason; htmlLength=${response.data.length}');
      return const Res.error('Hanime 页面数据异常，请刷新重试');
    } catch (error) {
      Log.warning('Hanime',
          'Page parsing failed: path=${uri.path}; type=${error.runtimeType}; htmlLength=${response.data.length}');
      return const Res.error('Hanime 页面数据异常，请刷新重试');
    }
  }

  Future<Res<String>> _requestBody(Uri uri, CancelToken? cancelToken) async {
    if (!isAvailable) return const Res.error('漫画源已关闭或已变更');
    if (_changingAccount) return const Res.error('Login state changed');
    final accountRevision = accountSessionRevision;
    final token = cancelToken ?? CancelToken();
    void changed() {
      if (!isAvailable || accountRevision != accountSessionRevision) {
        token.cancel('Source or account changed');
      }
    }

    availabilityChanges?.addListener(changed);
    accountSessionChanges.addListener(changed);
    try {
      if (token.isCancelled) return const Res.error('Cancelled');
      final browser =
          _source == null ? null : browserSessions?.forSource(_source);
      final loadViaBrowser = browser?.load;
      final tryDio = HanimeDioExperiment.shouldTryDio(
        enabled: HanimeDioExperiment.enabled(appdata.implicitData),
        browserAvailable: loadViaBrowser != null,
        method: 'GET',
        path: uri.path,
      );
      final watch = Stopwatch()..start();
      Res<String> response;
      if (tryDio) {
        final dioResult = await _loader(uri, token);
        if (!dioResult.error &&
            !token.isCancelled &&
            isAvailable &&
            accountRevision == accountSessionRevision) {
          response = dioResult;
          SourceNetworkPolicy.instance.recordRequest(
            sourceKey: hanimeKey,
            category: inferSourceRequestCategory('GET', uri.path),
            transport: SourceRequestTransport.dio,
            fallbackChain: const [SourceRequestTransport.dio],
            outcome: SourceRequestOutcome.success,
            duration: watch.elapsed,
          );
        } else {
          final reason = HanimeDioExperiment.reasonForRes(
              dioResult.errorMessage);
          Log.info('Hanime',
              'Dio-first experiment fallback: $reason, path=${uri.path}');
          SourceNetworkPolicy.instance.recordRequest(
            sourceKey: hanimeKey,
            category: inferSourceRequestCategory('GET', uri.path),
            transport: SourceRequestTransport.dio,
            fallbackChain: const [SourceRequestTransport.dio],
            outcome: token.isCancelled
                ? SourceRequestOutcome.cancelled
                : HanimeDioExperiment.outcomeForFallback(
                    dioResult.errorMessage),
            duration: watch.elapsed,
          );
          response = await loadViaBrowser!(uri, token);
          if (!response.error) {
            SourceNetworkPolicy.instance.recordRequest(
              sourceKey: hanimeKey,
              category: inferSourceRequestCategory('GET', uri.path),
              transport: SourceRequestTransport.webview,
              fallbackChain: const [
                SourceRequestTransport.dio,
                SourceRequestTransport.webview,
              ],
              outcome: SourceRequestOutcome.success,
              duration: watch.elapsed,
            );
          }
        }
      } else {
        response = await (browser?.load ?? _loader)(uri, token);
      }
      if (!isAvailable || token.isCancelled) {
        return const Res.error('Cancelled');
      }
      if (response.error) return Res.fromErrorRes(response);
      if (isCloudflareChallengePage(response.data, 200)) {
        final challenge = CloudflareException(uri.toString());
        return Res.error(challenge.toString(), errorCause: challenge);
      }
      if (uri.path.startsWith('/user/') &&
          HanimeParser.isLoggedOut(response.data)) {
        return const Res.error('Login expired');
      }
      return response;
    } catch (error) {
      Log.warning('Hanime',
          'Page request failed: path=${uri.path}; type=${error.runtimeType}');
      return Res.error('Hanime 网络请求失败', errorCause: error);
    } finally {
      availabilityChanges?.removeListener(changed);
      accountSessionChanges.removeListener(changed);
    }
  }

  /// Latest uploads from authors the user subscribes to (`/subscriptions`).
  Future<Res<List<HanimeVideoBrief>>> getSubscriptions(int page) async {
    final uri = Uri.parse('$hanimeBaseUrl/subscriptions')
        .replace(queryParameters: page > 1 ? {'page': '$page'} : null);
    final response = await _requestBody(uri, null);
    if (response.error) return Res.fromErrorRes(response);
    try {
      final (videos, last) = HanimeParser.subscriptionsList(response.data, uri);
      final current = int.tryParse(uri.queryParameters['page'] ?? '') ?? 1;
      return Res(videos, subData: videos.isEmpty ? current : last);
    } on FormatException catch (error) {
      return Res.error(
          error.message == 'Login required'
              ? '请先登录 Hanime 账号'
              : 'Hanime 页面数据异常，请刷新重试',
          errorCause: error);
    } catch (e) {
      return Res.error('Hanime 页面数据异常，请刷新重试', errorCause: e);
    }
  }

  Future<Res<List<HanimeVideoBrief>>> getFavorites(int page) async {
    if (page < 1) return const Res.error('Invalid page');
    final userId = _source?.data['account'];
    if (userId is! String || userId.isEmpty) {
      return const Res.error('Login required');
    }
    final uri = Uri.parse('$hanimeBaseUrl/user/$userId/saves').replace(
      queryParameters: page > 1 ? {'page': '$page'} : null,
    );
    final accountRevision = accountSessionRevision;
    final result =
        await _read(uri, (body) => HanimeParser.list(body, uri), null);
    if (result.error && result.errorMessageWithoutNull == 'Login expired') {
      await _markLoggedOut(accountRevision);
    }
    if (result.error) {
      return result.errorMessageWithoutNull == 'Hanime 页面数据异常，请刷新重试'
          ? const Res.error('Hanime 收藏列表暂时无法读取，请刷新重试')
          : Res.fromErrorRes(result);
    }
    return Res(result.data.$1, subData: result.data.$2);
  }

  Future<Res<bool>> setSaved(String id, {required bool saved}) async {
    if (_cacheReads) _readCache.clear(SourceCacheInvalidation.write);
    if (!isHanimeId(id)) return const Res.error('Invalid video ID');
    if (_source?.isLogin != true) return const Res.error('Login required');
    if (_changingAccount) return const Res.error('Login state changed');
    final accountRevision = accountSessionRevision;
    final browser =
        _source == null ? null : browserSessions?.forSource(_source);
    if (browser?.setSaved != null) {
      final cancel = CancelToken();
      void changed() {
        if (!isAvailable || accountRevision != accountSessionRevision) {
          cancel.cancel('Source or account changed');
        }
      }

      availabilityChanges?.addListener(changed);
      accountSessionChanges.addListener(changed);
      try {
        final result = await browser!.setSaved!(id, saved, cancel);
        if (cancel.isCancelled || !isAvailable) {
          return const Res.error('Login state changed');
        }
        if (result.errorMessage == 'Login expired') {
          await _markLoggedOut(accountRevision);
        }
        return result;
      } catch (_) {
        // Never replay an uncertain browser write through another transport.
        return const Res.error('Hanime 收藏操作未确认，请刷新后重试');
      } finally {
        availabilityChanges?.removeListener(changed);
        accountSessionChanges.removeListener(changed);
      }
    }
    final detailUri = Uri.parse(hanimeVideoUrl(id));
    final detail = await _requestBody(detailUri, null);
    if (accountRevision != accountSessionRevision) {
      return const Res.error('Login state changed');
    }
    if (detail.error) {
      if (detail.errorMessageWithoutNull == 'Login expired') {
        await _markLoggedOut(accountRevision);
      }
      return Res.fromErrorRes(detail);
    }
    if (HanimeParser.isLoggedOut(detail.data)) {
      await _markLoggedOut(accountRevision);
      return const Res.error('Login expired');
    }
    final HanimeVideo video;
    try {
      video = HanimeParser.video(detail.data, id);
    } on FormatException {
      return const Res.error('Hanime 视频页面解析失败');
    }
    if (video.isSaved == saved) return Res(saved);
    final token = HanimeParser.csrfToken(detail.data);
    if (token == null) return const Res.error('无法获取 Hanime 操作令牌');
    final dio = SourceDioFactory.create(SourceDioConfig(
      sourceKey: hanimeKey,
      baseUrl: hanimeBaseUrl,
      responseType: ResponseType.plain,
      extra: {
        CookieManagerSql.responseGuardKey: () =>
            isAvailable && accountRevision == accountSessionRevision,
      },
      headers: {
        'User-Agent': webUA,
        'Referer': detailUri.toString(),
        'Accept': 'text/html,application/json,*/*;q=0.8',
      },
      validateStatus: (status) => status != null && status < 600,
      challengeHosts: const {'hanime1.me'},
    ));
    try {
      final response = await dio.post<String>(
        '/save',
        data: {
          '_token': token,
          'input_id': 'save',
          'video_id': id,
          'is_checked': saved.toString(),
          'user_id': '',
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          headers: {'X-CSRF-TOKEN': token},
        ),
      );
      final status = response.statusCode ?? 0;
      final location = response.headers.value('location') ?? '';
      if (!isAvailable) return const Res.error('漫画源已关闭或已变更');
      if (accountRevision != accountSessionRevision) {
        return const Res.error('Login state changed');
      }
      if (location.toLowerCase().contains('/login') ||
          HanimeParser.isLoggedOut(response.data ?? '')) {
        await _markLoggedOut(accountRevision);
        return const Res.error('Login expired');
      }
      if (status >= 300) {
        return const Res.error('Hanime 收藏操作失败，请检查登录状态');
      }
      final verified = await _requestBody(detailUri, null);
      if (accountRevision != accountSessionRevision || !isAvailable) {
        return const Res.error('Login state changed');
      }
      if (verified.error || HanimeParser.isLoggedOut(verified.data)) {
        return const Res.error('收藏操作已发送，状态核查失败，请刷新后重试');
      }
      try {
        if (HanimeParser.video(verified.data, id).isSaved != saved) {
          return const Res.error('收藏操作已发送，状态核查失败，请刷新后重试');
        }
      } on FormatException {
        return const Res.error('收藏操作已发送，状态核查失败，请刷新后重试');
      }
      return Res(saved);
    } on DioException catch (error) {
      return Res.error(error.message ?? 'Hanime 收藏操作失败');
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<bool>> setArtistSubscribed(
      {required String videoId,
      required String artistId,
      required bool subscribed}) async {
    if (_cacheReads) _readCache.clear(SourceCacheInvalidation.write);
    if (!isHanimeId(videoId) || !RegExp(r'^[1-9][0-9]*$').hasMatch(artistId)) {
      return const Res.error('Invalid artist ID');
    }
    if (_source?.isLogin != true) {
      return const Res.error('请先登录 Hanime 账号');
    }
    if (!isAvailable) return const Res.error('漫画源已关闭或已变更');
    if (_changingAccount) return const Res.error('Login state changed');
    final accountRevision = accountSessionRevision;
    final browser =
        _source == null ? null : browserSessions?.forSource(_source);
    if (browser?.setSubscribed != null) {
      final cancel = CancelToken();
      void changed() {
        if (!isAvailable || accountRevision != accountSessionRevision) {
          cancel.cancel('Source or account changed');
        }
      }

      availabilityChanges?.addListener(changed);
      accountSessionChanges.addListener(changed);
      try {
        final result = await browser!.setSubscribed!(
            videoId, artistId, subscribed, cancel);
        if (cancel.isCancelled || !isAvailable) {
          return const Res.error('Login state changed');
        }
        if (result.errorMessage == 'Login expired') {
          await _markLoggedOut(accountRevision);
        }
        return result;
      } catch (_) {
        // Never replay an uncertain browser write through another transport.
        return const Res.error('Hanime 关注操作未确认，请刷新后重试');
      } finally {
        availabilityChanges?.removeListener(changed);
        accountSessionChanges.removeListener(changed);
      }
    }

    final detailUri = Uri.parse(hanimeVideoUrl(videoId));
    final detail = await _requestBody(detailUri, null);
    if (accountRevision != accountSessionRevision || !isAvailable) {
      return const Res.error('Login state changed');
    }
    if (detail.error) {
      if (detail.errorMessageWithoutNull == 'Login expired') {
        await _markLoggedOut(accountRevision);
      }
      return Res.fromErrorRes(detail);
    }
    if (HanimeParser.isLoggedOut(detail.data)) {
      await _markLoggedOut(accountRevision);
      return const Res.error('Login expired');
    }
    final form = HanimeParser.subscribeForm(detail.data);
    final token = form?.token ?? HanimeParser.csrfToken(detail.data);
    if (form == null || token == null) {
      return const Res.error('当前页面未提供关注入口，请先确认登录状态');
    }
    if ((form.currentStatus == '1') == subscribed) return Res(subscribed);
    final fields = <String, String>{
      '_token': token,
      'subscribe-user-id': form.userId,
      'subscribe-artist-id': artistId,
      'subscribe-status': form.currentStatus,
    };
    final response = _poster != null
        ? await _poster(detailUri, fields)
        : await _dioPostSubscribe(detailUri, fields, accountRevision);
    if (accountRevision != accountSessionRevision || !isAvailable) {
      return const Res.error('Login state changed');
    }
    if (response.error) {
      if (response.errorMessageWithoutNull == 'Login expired') {
        await _markLoggedOut(accountRevision);
      }
      return Res.fromErrorRes(response);
    }
    try {
      final decoded = jsonDecode(response.data);
      final buttonHtml =
          decoded is Map ? decoded['subscribeBtn'] as String? : null;
      final actual = buttonHtml == null
          ? null
          : HanimeParser.subscribeStatusFromButtonHtml(buttonHtml);
      if (actual != subscribed) {
        return const Res.error('关注操作已发送，状态核查失败，请刷新后重试');
      }
    } catch (_) {
      return const Res.error('关注操作已发送，状态核查失败，请刷新后重试');
    }
    return Res(subscribed);
  }

  Future<Res<String>> _dioPostSubscribe(
      Uri detailUri, Map<String, String> fields, int accountRevision) async {
    final token = fields['_token'] ?? '';
    final dio = SourceDioFactory.create(SourceDioConfig(
      sourceKey: hanimeKey,
      baseUrl: hanimeBaseUrl,
      responseType: ResponseType.plain,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      extra: {
        CookieManagerSql.responseGuardKey: () =>
            isAvailable && accountRevision == accountSessionRevision,
      },
      headers: {
        'User-Agent': webUA,
        'Referer': detailUri.toString(),
        'Accept': 'application/json,*/*;q=0.8',
      },
      validateStatus: (status) => status != null && status < 600,
      challengeHosts: const {'hanime1.me'},
    ));
    try {
      final response = await dio.post<String>(
        '/subscribe',
        data: fields,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          headers: {
            'X-CSRF-TOKEN': token,
            'X-Requested-With': 'XMLHttpRequest',
          },
        ),
      );
      final status = response.statusCode ?? 0;
      final location = response.headers.value('location') ?? '';
      final body = response.data ?? '';
      if (!isAvailable || accountRevision != accountSessionRevision) {
        return const Res.error('Login state changed');
      }
      if (location.toLowerCase().contains('/login') ||
          status == 401 ||
          (body.isNotEmpty && HanimeParser.isLoggedOut(body))) {
        await _markLoggedOut(accountRevision);
        return const Res.error('Login expired');
      }
      if (status == 419) {
        return const Res.error('登录凭据已过期，请刷新后重试');
      }
      if (isCloudflareChallengePage(body, status)) {
        final challenge = CloudflareException(detailUri.toString());
        return Res.error(challenge.toString(), errorCause: challenge);
      }
      if (status < 200 || status >= 300) {
        return const Res.error('Hanime 关注操作失败，请检查登录状态');
      }
      return Res(body);
    } on DioException catch (error) {
      return Res.error(
          error.type == DioExceptionType.cancel
              ? 'Cancelled'
              : error.message ?? 'Hanime 关注操作失败',
          errorCause: error);
    } finally {
      dio.close(force: true);
    }
  }

  Future<void> _markLoggedOut(int expectedRevision) async {
    final source = _source;
    if (expectedRevision != accountSessionRevision ||
        source == null ||
        !identical(ComicSource.find(hanimeKey), source) ||
        !source.isLogin) {
      return;
    }
    accountSessionChanges.value++;
    source.data['account'] = null;
    await source.saveData();
    accountChanges.value++;
  }

  Future<void> refreshAccount() async {
    if (_changingAccount) return;
    final source = _source;
    if (source == null || !identical(ComicSource.find(hanimeKey), source)) {
      return;
    }
    final jar = SingleInstanceCookieJar.instance;
    final origin = Uri.parse('$hanimeBaseUrl/');
    if (jar?.loadForRequest(origin).isEmpty == true && !source.isLogin) return;
    final accountRevision = accountSessionRevision;
    final response = await _requestBody(origin, null);
    if (response.error ||
        accountRevision != accountSessionRevision ||
        !identical(ComicSource.find(hanimeKey), source)) {
      return;
    }
    final userId = HanimeParser.accountId(response.data);
    if (userId == null && !HanimeParser.isLoggedOut(response.data)) return;
    if (userId == source.data['account']) return;
    accountSessionChanges.value++;
    source.data['account'] = userId;
    await source.saveData();
    accountChanges.value++;
  }

  Future<void> logout(
      {Future<void> Function(CookieJarSql, Uri)? clearNativeCookies}) async {
    final revision = beginAccountSessionChange();
    if (revision == null) throw StateError('Account operation in progress');
    final source = _source ?? ComicSource.find(hanimeKey);
    final jar = SingleInstanceCookieJar.instance;
    try {
      if (jar != null) {
        final domains = <String>{'hanime1.me', '.hanime1.me'};
        final stored = jar.loadCookiesForDomains(domains);
        try {
          await (clearNativeCookies ??
                  (value, origin) =>
                      clearSiteAccountCookies(value, origin, strict: false))(
              jar, Uri.parse('$hanimeBaseUrl/'));
        } catch (error) {
          // A WebView readback can lag behind the delete acknowledgement. Do
          // not leave the app logged in just because native cleanup is stale.
          Log.warning('Hanime',
              'Logout cookie cleanup failed: ${safeNetworkError(error)}');
          final retained = stored.where((cookie) {
            final domain = cookie.domain?.toLowerCase();
            return domain != null &&
                domains.contains(domain) &&
                const {'cf_clearance', '__cf_bm', '_cfuvid'}
                    .contains(cookie.name) &&
                cookie.value.isNotEmpty &&
                cookie.expires?.isBefore(DateTime.now()) != true;
          });
          jar.replaceCookiesForDomains(domains, retained);
        }
      }
      if (source != null) {
        final previous = source.data['account'];
        source.data['account'] = null;
        try {
          await source.saveData();
        } catch (_) {
          source.data['account'] = previous;
          rethrow;
        }
      }
    } finally {
      endAccountSessionChange(revision);
      accountChanges.value++;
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

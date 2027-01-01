import 'dart:async';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cloudflare_session.dart' as cf_session;
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_coordinator.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/network/source_dio_factory.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/network/video_download_http.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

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

  static const int maxPageRetries = 3;

  // Coalesce concurrent requests for the exact same URL so fast tab switches
  // or retries never spawn several headless WebViews against jable.tv at once.
  static Future<Res<String>> _loadPage(Uri uri, CancelToken? cancelToken) {
    final key = uri.toString();
    return _coordinator.singleFlight(
      SourceRequestKey(
        sourceKey: jableKey,
        operation: 'page',
        requestId: key,
        sessionRevision: ComicSource.find(jableKey)?.requestEpoch.value ?? 0,
      ),
      () => loadPageWithRetries(() => _loadPageOnce(uri, cancelToken),
          cancelToken: cancelToken, fallbackUri: uri),
    );
  }

  static final SourceRequestCoordinator _coordinator =
      SourceRequestCoordinator();

  /// Retry challenge-shaped page responses before showing a verification page.
  ///
  /// Jable's edge sometimes returns a transient 403/CF challenge for a page
  /// that succeeds moments later. These are network issues, not proof that
  /// the user must solve a challenge, so retry a few times first.
  @visibleForTesting
  static Future<Res<String>> loadPageWithRetries(
    Future<Res<String>> Function() load, {
    CancelToken? cancelToken,
    Future<void> Function(Duration)? delay,
    Future<Res<String>> Function()? browserFallback,
    Uri? fallbackUri,
  }) async {
    final uri = fallbackUri;
    final fallback = browserFallback ??
        (uri != null
            ? () => _loadPageViaBrowser(uri, cancelToken)
            : debugBrowserFallback);
    return _coordinator.loadPageWithRetries(
      load,
      looksLikeAccessChallenge: _looksLikeAccessChallenge,
      browserFallback: fallback == null
          ? null
          : () async {
              final viaBrowser = await fallback().timeout(
                const Duration(seconds: 30),
                onTimeout: () => const Res.error('Jable 浏览器备用加载超时'),
              );
              if (!viaBrowser.error && (viaBrowser.data).isNotEmpty) {
                Log.info(
                    'Jable', 'Page loaded via browser fallback after retries');
              }
              return viaBrowser;
            },
      isCancelled: () => cancelToken?.isCancelled == true,
      delay: delay,
      sourceKey: jableKey,
      operation: 'page',
      sessionRevision: ComicSource.find(jableKey)?.requestEpoch.value ?? 0,
      // Jable's edge returns transient 403/CF challenges often. Start the
      // budgeted recovery browser as soon as the first attempt looks like a
      // challenge instead of waiting through all Dio backoff retries.
      earlyFallback: true,
    );
  }

  static bool _looksLikeAccessChallenge(Res<String> result) {
    final message = result.errorMessage ?? '';
    final status = result.subData;
    return message.contains('Cloudflare') ||
        message.contains('403') ||
        status == SourceRetryHint.hardChallenge ||
        status == SourceNetworkErrorKind.authentication;
  }

  static Future<Res<String>> Function()? debugBrowserFallback;

  static Future<Res<String>> _loadPageViaBrowser(
      Uri uri, CancelToken? cancelToken) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    final budget = SourceHeadlessBudget.shared;
    final revision = ComicSource.find(jableKey)?.requestEpoch.value ?? 0;
    // The budget is shared with `SourceRequestCoordinator.loadPageWithRetries`,
    // which usually already owns it for this very fallback chain; `run` is
    // re-entrant for the current holder, so this never queues behind itself.
    // Direct callers still get serialized against other sources.
    final scheduled = await budget.tryRun(
      revision,
      () => _loadPageViaBrowserGuarded(uri, cancelToken),
      stillValid: () =>
          cancelToken?.isCancelled != true &&
          ComicSource.find(jableKey)?.requestEpoch.value == revision,
    );
    return scheduled ?? const Res.error('Jable 验证浏览器繁忙，请稍后重试');
  }

  static Future<Res<String>> _loadPageViaBrowserGuarded(
      Uri uri, CancelToken? cancelToken) async {
    final watch = Stopwatch()..start();
    var outcome = SourceRequestOutcome.network;
    try {
      final result = await _loadPageViaBrowserOnce(uri, cancelToken).timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          outcome = SourceRequestOutcome.timeout;
          return const Res.error('Jable 浏览器备用加载超时');
        },
      );
      if (!result.error) {
        outcome = SourceRequestOutcome.success;
      } else {
        final message = result.errorMessage ?? '';
        if (message.contains('Cancelled')) {
          outcome = SourceRequestOutcome.cancelled;
        } else if (message.contains('Cloudflare') || message.contains('验证')) {
          outcome = SourceRequestOutcome.challenge;
        } else if (message.contains('超时') || message.contains('Timeout')) {
          outcome = SourceRequestOutcome.timeout;
        } else {
          outcome = SourceRequestOutcome.network;
        }
      }
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      SourceNetworkPolicy.instance.recordRequest(
        sourceKey: jableKey,
        category: inferSourceRequestCategory('GET', uri.path),
        transport: SourceRequestTransport.headless,
        fallbackChain: const [
          SourceRequestTransport.dio,
          SourceRequestTransport.headless,
        ],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  static Future<Res<String>> _loadPageViaBrowserOnce(
      Uri uri, CancelToken? cancelToken) async {
    if (cancelToken?.isCancelled == true) return const Res.error('Cancelled');
    final completer = Completer<Res<String>>();
    HeadlessInAppWebView? headless;
    Future<void> finish(Res<String> value) async {
      if (completer.isCompleted) return;
      completer.complete(value);
      try {
        await headless?.dispose();
      } catch (_) {}
    }

    final ua = verifiedUserAgentFor(uri) ?? webUA;
    final script = cf_session.cloudflareVerificationScript(uri);
    var checking = false;
    var sessionSaved = false;
    // Persist cookies and UA as soon as the challenge clears, even before the
    // page content finishes loading. Otherwise a timed-out fallback leaves the
    // next Dio attempt challenged and the user has to solve it manually.
    Future<void> persistSession(InAppWebViewController controller) async {
      if (sessionSaved) return;
      try {
        final rawCookies = await CookieManager.instance()
            .getCookies(url: WebUri(uri.toString()));
        final jar = SingleInstanceCookieJar.instance;
        if (jar != null && rawCookies.isNotEmpty) {
          final ioCookies = [
            for (final native in rawCookies)
              io.Cookie(native.name, native.value?.toString() ?? '')
                ..domain = native.domain?.toLowerCase() ?? uri.host
                ..path = native.path ?? '/'
                ..secure = native.isSecure ?? true
          ];
          jar.saveVerifiedCookies(uri, ioCookies,
              replaceNames: const {'cf_clearance'}, allowMissingNames: true);
        }
        final browserUa =
            await controller.evaluateJavascript(source: 'navigator.userAgent');
        if (browserUa is String && browserUa.trim().isNotEmpty) {
          await saveCloudflareUserAgent(uri, browserUa);
        }
        sessionSaved = rawCookies.isNotEmpty;
      } catch (error) {
        Log.warning('Jable',
            'Browser fallback session save skipped: ${error.runtimeType}');
      }
    }

    Future<void> checkPage(InAppWebViewController controller) async {
      if (checking || completer.isCompleted) return;
      checking = true;
      try {
        final verified = cf_session.isCloudflareVerificationResult(
            await controller
                .evaluateJavascript(source: script)
                .timeout(const Duration(seconds: 3)));
        if (!verified) return;
        await persistSession(controller);
        final html = await controller
            .evaluateJavascript(source: 'document.documentElement.outerHTML')
            .timeout(const Duration(seconds: 5));
        if (html is! String || html.length < 2000) return;
        // Only accept pages that actually contain Jable's list content, so a
        // mid-navigation or interstitial document never reaches the parser.
        if (JableParser.isChallengePage(html) ||
            !(html.contains('video-img-box') || html.contains('list_videos'))) {
          return;
        }
        await finish(Res(html));
      } catch (_) {
        // Page is still navigating; the poll below retries.
      } finally {
        checking = false;
      }
    }

    Timer? poll;
    InAppWebViewController? pageController;
    // Poll from creation rather than waiting for onLoadStop: a Cloudflare
    // challenge document can keep loading without ever firing onLoadStop, and
    // the fallback would then burn the whole timeout without checking.
    poll = Timer.periodic(const Duration(milliseconds: 800), (_) {
      final controller = pageController;
      if (controller != null) unawaited(checkPage(controller));
    });
    headless = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(uri.toString())),
      initialSettings: InAppWebViewSettings(
        userAgent: ua,
        javaScriptEnabled: true,
        thirdPartyCookiesEnabled: true,
        incognito: false,
      ),
      onWebViewCreated: (controller) {
        pageController = controller;
        unawaited(checkPage(controller));
      },
      onLoadStop: (controller, url) {
        unawaited(checkPage(controller));
      },
    );
    try {
      unawaited(headless.run());
      return await completer.future;
    } finally {
      poll.cancel();
      await headless.dispose().catchError((_) {});
    }
  }

  static Future<Res<String>> _loadPageOnce(
      Uri uri, CancelToken? cancelToken) async {
    final dio = SourceDioFactory.create(SourceDioConfig(
      sourceKey: jableKey,
      responseType: ResponseType.plain,
      extra: {
        CookieManagerSql.responseGuardKey: () =>
            cancelToken?.isCancelled != true,
      },
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      headers: {
        'User-Agent': webUA,
        'Referer': '$baseUrl/',
        'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
        'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
      },
      challengeHosts: const {'jable.tv'},
      // Jable retries Dio and falls back to headless on transient 403s. Only
      // surface a global CF prompt if those fail, not on the first 403 that
      // succeeds a second later.
      enqueueChallenge: false,
    ));
    try {
      final response =
          await dio.get<String>(uri.toString(), cancelToken: cancelToken);
      if (response.realUri.origin != uri.origin) {
        return const Res.error('Unexpected Jable redirect');
      }
      final data = response.data ?? '';
      if (JableParser.isChallengePage(data)) {
        return Res(null,
            errorMessage: 'CloudflareException: $uri',
            subData: SourceRetryHint.hardChallenge);
      }
      return Res(data);
    } on CloudflareException catch (error) {
      return Res(null,
          errorMessage: error.toString(),
          subData: error.challengeHeader
              ? SourceRetryHint.hardChallenge
              : SourceNetworkErrorKind.authentication);
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        return const Res.error('Cancelled');
      }
      if (error.response?.statusCode == 404) {
        return const Res.error('Not found');
      }
      return Res(null,
          errorMessage: 'Jable 网络请求失败',
          subData: SourceNetworkPolicy.instance.classify(error),
          errorCause: error);
    } catch (error) {
      return Res.error(error.runtimeType.toString(), errorCause: error);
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
    if (!result.error) {
      // A successful page load (Dio retry or headless fallback) proves Jable is
      // reachable; clear any stale global challenge entry so no CF verification
      // button lingers while content is already displayed.
      final origin = uri.origin;
      if (CloudflareChallengeCenter.instance.pending
          .any((item) => item.key == origin || item.sourceKey == jableKey)) {
        CloudflareChallengeCenter.instance.complete(origin);
      }
    }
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

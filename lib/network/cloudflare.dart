import 'dart:async';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../components/components.dart';
import 'cloudflare_session.dart';

export 'cloudflare_session.dart';

class CloudflareException implements DioException {
  final String url;
  final RequestOptions? originalRequest;
  final bool challengeHeader;
  final Response<dynamic>? originalResponse;

  @override
  DioExceptionReadableStringBuilder? get stringBuilder => null;

  @override
  set stringBuilder(DioExceptionReadableStringBuilder? value) {}

  const CloudflareException(this.url,
      {this.originalRequest,
      this.challengeHeader = false,
      this.originalResponse});

  @override
  String toString() {
    return "CloudflareException: $url";
  }

  static CloudflareException? fromString(String message) {
    var match = RegExp(r"CloudflareException: (.+)").firstMatch(message);
    if (match == null) return null;
    final url = match.group(1)!;
    return CloudflareException(url,
        originalRequest: _challengeRequests[url],
        challengeHeader: _challengeHeaderFlags[url] ?? false);
  }

  @override
  DioException copyWith(
      {RequestOptions? requestOptions,
      Response<dynamic>? response,
      DioExceptionType? type,
      Object? error,
      StackTrace? stackTrace,
      String? message}) {
    return this;
  }

  @override
  Object? get error => this;

  @override
  String? get message => toString();

  @override
  RequestOptions get requestOptions => originalRequest ?? RequestOptions();

  @override
  Response? get response => originalResponse;

  @override
  StackTrace get stackTrace => StackTrace.empty;

  @override
  DioExceptionType get type => DioExceptionType.badResponse;
}

final _cloudflareVerificationCoordinator = CloudflareVerificationCoordinator();
// Error widgets stringify exceptions. Preserve the fingerprint across that
// boundary without persisting credentials or placing them in the error text.
final _challengeRequests = <String, RequestOptions>{};
final _challengeHeaderFlags = <String, bool>{};
final _verificationRevisions = <String, int>{};
final _verifiedUserAgents = <String, String>{};
int _verificationRevision = 0;

String? verifiedBrowserUserAgentInMemory(Uri uri) =>
    _verifiedUserAgents[uri.origin];

int cloudflareVerificationRevision(Uri uri) =>
    _verificationRevisions[uri.origin] ?? 0;

String _userAgentKey(Uri uri) => 'cloudflare.userAgent.${uri.origin}';

Future<String?> savedCloudflareUserAgent(Uri uri) async {
  try {
    final preferences = await SharedPreferences.getInstance();
    final value = preferences.getString(_userAgentKey(uri));
    return value?.trim().isNotEmpty == true ? value!.trim() : null;
  } catch (error) {
    Log.warning('Cloudflare',
        'Could not read saved browser UA: ${safeNetworkError(error)}');
    return null;
  }
}

Future<void> saveCloudflareUserAgent(Uri uri, String userAgent) async {
  final value = userAgent.trim();
  if (uri.scheme != 'https' || uri.host.isEmpty || value.isEmpty) {
    throw ArgumentError('A verified HTTPS origin and browser UA are required');
  }
  final preferences = await SharedPreferences.getInstance();
  await preferences.setString(_userAgentKey(uri), value);
  _verifiedUserAgents[uri.origin] = value;
}

class CloudflareInterceptor extends Interceptor {
  CloudflareInterceptor({this.challengeHosts = const {}, this.userAgent});

  final Set<String> challengeHosts;
  final String? userAgent;

  @override
  void onRequest(
      RequestOptions options, RequestInterceptorHandler handler) async {
    final cookie = options.headers.entries
        .where((entry) => entry.key.toLowerCase() == 'cookie')
        .map((entry) => entry.value.toString())
        .join('; ');
    final hasClearance =
        RegExp(r'(?:^|;\s*)cf_clearance=[^;\s]+').hasMatch(cookie);
    // Prefer the persisted verified UA for this origin (kept in memory after
    // first read), with a short timeout so unavailable plugin channels never
    // block HTTP requests. Unverified requests keep their own UA.
    String? saved = _verifiedUserAgents[options.uri.origin];
    try {
      final prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(milliseconds: 600));
      final value = prefs.getString(_userAgentKey(options.uri));
      if (value != null && value.trim().isNotEmpty) {
        saved = value.trim();
        _verifiedUserAgents[options.uri.origin] = saved;
      } else {
        _verifiedUserAgents.remove(options.uri.origin);
        saved = null;
      }
    } catch (_) {
      // Storage unavailable or slow: fall back to the in-memory value only.
    }
    if (hasClearance || saved != null) {
      String? userAgent = saved;
      userAgent ??= this.userAgent;
      userAgent ??=
          appdata.implicitData.length > 3 ? appdata.implicitData[3] : null;
      if (userAgent?.trim().isNotEmpty == true) {
        options.headers
            .removeWhere((key, _) => key.toLowerCase() == 'user-agent');
        options.headers['User-Agent'] = userAgent!.trim();
      }
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final response = err.response;
    if (response != null) {
      handler.next(_check(response) ?? err);
    } else {
      handler.next(err);
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final err = _check(response);
    if (err != null) {
      handler.reject(err);
      return;
    }
    handler.next(response);
  }

  CloudflareException? _check(Response response) {
    if (response.headers['cf-mitigated']?.firstOrNull?.toLowerCase() ==
            'challenge' ||
        (_isConfiguredHost(response.realUri.host) &&
            isCloudflareChallengePage(response.data, response.statusCode))) {
      final url = response.realUri.toString();
      _challengeRequests.remove(url);
      _challengeRequests[url] = response.requestOptions;
      _challengeHeaderFlags.remove(url);
      _challengeHeaderFlags[url] =
          response.headers['cf-mitigated']?.firstOrNull?.toLowerCase() ==
              'challenge';
      if (_challengeRequests.length > 32) {
        final oldest = _challengeRequests.keys.first;
        _challengeRequests.remove(oldest);
        _challengeHeaderFlags.remove(oldest);
      }
      return CloudflareException(url,
          originalRequest: response.requestOptions,
          challengeHeader: _challengeHeaderFlags[url] ?? false,
          originalResponse: response);
    }
    return null;
  }

  bool _isConfiguredHost(String host) => challengeHosts.any((candidate) {
        final domain = candidate.toLowerCase();
        final value = host.toLowerCase();
        return value == domain || value.endsWith('.$domain');
      });
}

Future<void> passCloudflare(
    CloudflareException e, void Function() onFinished) async {
  final uri = Uri.parse(e.url);
  try {
    await _cloudflareVerificationCoordinator.run(
      uri,
      () => _passCloudflareOnce(
          uri, e.originalRequest ?? _challengeRequests[e.url]),
      onVerified: () {
        _verificationRevisions.remove(uri.origin);
        _verificationRevisions[uri.origin] = ++_verificationRevision;
        while (_verificationRevisions.length > 64) {
          _verificationRevisions.remove(_verificationRevisions.keys.first);
        }
        onFinished();
      },
    );
  } catch (error) {
    Log.warning(
        'Cloudflare', 'Verification failed: ${safeNetworkError(error)}');
  }
}

Future<bool> _passCloudflareOnce(Uri uri, RequestOptions? original) async {
  final url = uri.toString();
  final verifiedPageScript = cloudflareVerificationScript(uri);
  final completionGate = CloudflareCompletionGate();
  var sessionSyncInProgress = false;
  var verified = false;
  bool? lastClearancePresent;
  bool? lastPageVerified;
  Timer? sessionPoll;
  InAppWebViewController? activeController;
  final statusMessage = ValueNotifier<String>('验证完成后会自动返回并重新加载');

  void trace(String event) =>
      Log.info('Cloudflare', '${uri.origin}${uri.path} $event');

  void cancelSession() {
    if (completionGate.tryComplete()) trace('session-cancelled');
    sessionPoll?.cancel();
  }

  bool saveCookies(List<io.Cookie> cookies) {
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null) return false;
    jar.saveVerifiedCookies(uri, cookies,
        replaceNames: const {'cf_clearance'}, allowMissingNames: true);
    return true;
  }

  void logSyncFailure(Object error) {
    Log.warning('Cloudflare',
        'WebView session sync failed: ${safeNetworkError(error)}');
  }

  Future<void> syncSession({
    required Future<List<io.Cookie>> Function() readCookies,
    required Future<bool> Function() isVerifiedPage,
    required Future<String?> Function() readUserAgent,
    required void Function() close,
    required bool Function() isCurrent,
  }) async {
    if (completionGate.completed || sessionSyncInProgress || !isCurrent()) {
      return;
    }
    sessionSyncInProgress = true;
    try {
      final ua = await readUserAgent().timeout(const Duration(seconds: 3));
      final cookies = await verifiedCloudflareCookies(
        uri: uri,
        readCookies: () async {
          final cookies = await readCookies();
          final present = cookies.any((cookie) =>
              cookie.name == 'cf_clearance' && cookie.value.trim().isNotEmpty);
          if (isCurrent() && present != lastClearancePresent) {
            lastClearancePresent = present;
            trace('clearance-present=$present');
          }
          return cookies;
        },
        isVerifiedPage: () async {
          final result = await isVerifiedPage();
          if (isCurrent() && result != lastPageVerified) {
            lastPageVerified = result;
            trace('document-verified=$result');
          }
          return result;
        },
        // WebView-backed sources (e.g. MissAV sessions) pass inside WebView even
        // when Dio gets 403 or no new clearance cookie was issued.
        allowWithoutClearance: true,
      );
      if (cookies == null || completionGate.completed || !isCurrent()) return;
      final verifiedUA = ua;
      if (verifiedUA == null ||
          verifiedUA.trim().isEmpty ||
          completionGate.completed ||
          !isCurrent()) {
        return;
      }

      final preferences = await SharedPreferences.getInstance();
      if (completionGate.completed || !isCurrent()) return;
      final previousUA = preferences.getString(_userAgentKey(uri));
      var published = false;
      try {
        if (!await preferences.setString(_userAgentKey(uri), verifiedUA)) {
          throw StateError('Could not persist browser UA');
        }
        if (completionGate.completed || !isCurrent()) return;
        published = saveCookies(cookies);
        if (!published) {
          Log.warning(
              'Cloudflare', 'Cookie jar is not ready; verification not saved');
          return;
        }
      } finally {
        if (!published) {
          if (previousUA == null) {
            await preferences.remove(_userAgentKey(uri));
          } else {
            await preferences.setString(_userAgentKey(uri), previousUA);
          }
        }
      }
      _verifiedUserAgents[uri.origin] = verifiedUA;
      if (appdata.implicitData.length > 3) {
        appdata.implicitData[3] = verifiedUA;
        unawaited(appdata.writeImplicitData().catchError(logSyncFailure));
      }
    } catch (error) {
      logSyncFailure(error);
      return;
    } finally {
      sessionSyncInProgress = false;
    }
    if (completionGate.tryComplete()) {
      verified = true;
      sessionPoll?.cancel();
      trace('session-saved close-verification');
      close();
    }
  }

  Future<void> commitPage(bool Function() isCurrent, void Function() close) =>
      syncSession(
        readCookies: () => activeController == null
            ? Future<List<io.Cookie>>.value(const <io.Cookie>[])
            : activeController!.getHttpCookies(url),
        isVerifiedPage: () async {
          final controller = activeController;
          if (controller == null) return false;
          try {
            final result = await controller
                .evaluateJavascript(source: verifiedPageScript)
                .timeout(const Duration(seconds: 2));
            return isCurrent() && isCloudflareVerificationResult(result);
          } catch (_) {
            return false;
          }
        },
        readUserAgent: () =>
            activeController?.getUA() ?? Future<String?>.value(),
        close: close,
        isCurrent: () => isCurrent() && activeController != null,
      );

  if (App.isDesktop && (await DesktopWebview.isAvailable())) {
    final closed = Completer<void>();
    var webview = DesktopWebview(
      initialUrl: url,
      onTitleChange: (_, controller) => unawaited(syncSession(
        readCookies: () =>
            controller.getCookieList(url).timeout(const Duration(seconds: 3)),
        isVerifiedPage: () async => isCloudflareVerificationResult(
            await controller
                .evaluateJavascript(verifiedPageScript)
                .timeout(const Duration(seconds: 3))),
        readUserAgent: () async => controller.userAgent,
        close: controller.close,
        isCurrent: () => !completionGate.completed,
      )),
      onClose: () {
        cancelSession();
        if (!closed.isCompleted) closed.complete();
      },
    );
    unawaited(webview.open().catchError((Object error, StackTrace stack) {
      logSyncFailure(error);
      cancelSession();
      if (!closed.isCompleted) closed.complete();
    }));
    await closed.future;
    return verified;
  } else if (App.isMobile) {
    final navigator = App.navigatorKey.currentState;
    if (navigator == null) return false;
    late final AppPageRoute<void> route;
    Future<String?> requestUserAgent() async {
      // Match the UA used to make the failed request whenever the caller has
      // one, so the verification page and Dio share the same fingerprint.
      final requestUA = original?.headers.entries
          .where((entry) => entry.key.toLowerCase() == 'user-agent')
          .map((entry) => entry.value.toString())
          .firstOrNull;
      if (requestUA?.trim().isNotEmpty == true) return requestUA!.trim();
      try {
        final preferences = await SharedPreferences.getInstance();
        final saved = preferences.getString(_userAgentKey(uri));
        if (saved != null && saved.trim().isNotEmpty) return saved.trim();
      } catch (_) {
        // Fall through to the WebView's own UA.
      }
      try {
        final value = await InAppWebViewController.getDefaultUserAgent();
        if (value.trim().isNotEmpty) return value.trim();
      } catch (_) {
        // The controller may not exist yet.
      }
      return null;
    }

    void probe(InAppWebViewController controller) => unawaited(syncSession(
          readCookies: () => controller.getHttpCookies(url),
          isVerifiedPage: () async =>
              route.isActive &&
              isCloudflareVerificationResult(await controller
                  .evaluateJavascript(source: verifiedPageScript)
                  .timeout(const Duration(seconds: 3))),
          readUserAgent: controller.getUA,
          close: () => App.closeRoute(route),
          isCurrent: () =>
              route.isActive && identical(activeController, controller),
        ));
    final userAgentFuture = requestUserAgent();
    route = AppPageRoute<void>(
        builder: (_) => FutureBuilder<String?>(
              future: userAgentFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                return Column(children: [
                  Expanded(
                      child: AppWebview(
                    initialUrl: url,
                    singlePage: true,
                    userAgent: snapshot.data,
                    pageTitle: "Cloudflare 验证".tl,
                    showBrowserActions: false,
                    cacheEnabled: false,
                    showRefreshButton: true,
                    onStarted: (controller) {
                      activeController = controller;
                      lastClearancePresent = lastPageVerified = null;
                      trace('controller-ready');
                      sessionPoll?.cancel();
                      sessionPoll = Timer.periodic(
                          const Duration(seconds: 1), (_) => probe(controller));
                    },
                    onTitleChange: (_, controller) => probe(controller),
                    onLoadStop: probe,
                    onClose: cancelSession,
                  )),
                  Material(
                      child: SafeArea(
                          top: false,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: ValueListenableBuilder<String>(
                              valueListenable: statusMessage,
                              builder: (_, message, __) => Row(children: [
                                Expanded(child: Text(message)),
                                TextButton(
                                  onPressed: () => unawaited(() async {
                                    await commitPage(
                                        () =>
                                            route.isActive &&
                                            activeController != null, () {
                                      if (route.isActive) App.closeRoute(route);
                                    });
                                    if (route.isActive) {
                                      App.closeRoute(route);
                                    }
                                  }()),
                                  child: const Text('返回重试'),
                                ),
                              ]),
                            ),
                          )))
                ]);
              },
            ));
    try {
      await navigator.push(route);
    } finally {
      cancelSession();
    }
    return verified;
  } else {
    showToast(message: "当前设备不支持".tl);
    return false;
  }
}

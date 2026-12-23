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

  @override
  DioExceptionReadableStringBuilder? get stringBuilder => null;

  @override
  set stringBuilder(DioExceptionReadableStringBuilder? value) {}

  const CloudflareException(this.url);

  @override
  String toString() {
    return "CloudflareException: $url";
  }

  static CloudflareException? fromString(String message) {
    var match = RegExp(r"CloudflareException: (.+)").firstMatch(message);
    if (match == null) return null;
    return CloudflareException(match.group(1)!);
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
  RequestOptions get requestOptions => RequestOptions();

  @override
  Response? get response => null;

  @override
  StackTrace get stackTrace => StackTrace.empty;

  @override
  DioExceptionType get type => DioExceptionType.badResponse;
}

final _cloudflareVerificationCoordinator = CloudflareVerificationCoordinator();
final _verificationRevisions = <String, int>{};
int _verificationRevision = 0;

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
    if (RegExp(r'(?:^|;\s*)cf_clearance=[^;\s]+').hasMatch(cookie)) {
      String? userAgent = await savedCloudflareUserAgent(options.uri);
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
      return CloudflareException(response.realUri.toString());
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
      () => _passCloudflareOnce(uri),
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

Future<bool> _passCloudflareOnce(Uri uri) async {
  final url = uri.toString();
  final verifiedPageScript = cloudflareVerificationScript(uri);
  final completionGate = CloudflareCompletionGate();
  var sessionSyncInProgress = false;
  var verified = false;
  bool? lastClearancePresent;
  bool? lastPageVerified;
  Timer? sessionPoll;

  void trace(String event) =>
      Log.info('Cloudflare', '${uri.origin}${uri.path} $event');

  void cancelSession() {
    if (completionGate.tryComplete()) trace('session-cancelled');
    sessionPoll?.cancel();
  }

  bool saveCookies(List<io.Cookie> cookies) {
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null) return false;
    jar.saveVerifiedCookies(uri, cookies, replaceNames: const {'cf_clearance'});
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
      );
      if (cookies == null || completionGate.completed || !isCurrent()) return;
      final ua = await readUserAgent().timeout(const Duration(seconds: 3));
      if (ua == null ||
          ua.trim().isEmpty ||
          completionGate.completed ||
          !isCurrent()) {
        return;
      }

      final preferences = await SharedPreferences.getInstance();
      if (completionGate.completed || !isCurrent()) return;
      final previousUA = preferences.getString(_userAgentKey(uri));
      var published = false;
      try {
        if (!await preferences.setString(_userAgentKey(uri), ua)) {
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
      if (appdata.implicitData.length > 3) {
        appdata.implicitData[3] = ua;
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
    InAppWebViewController? activeController;
    Future<String?> requestUserAgent() async {
      // Match the UA used to make the failed request whenever the caller has
      // one, so the verification page and Dio share the same fingerprint.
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
    route = AppPageRoute<void>(
        builder: (_) => FutureBuilder<String?>(
          future: requestUserAgent(),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return AppWebview(
              initialUrl: url,
              singlePage: true,
              userAgent: snapshot.data,
              pageTitle: "Cloudflare 验证".tl,
              showBrowserActions: false,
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
            );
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

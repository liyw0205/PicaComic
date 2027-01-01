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
import 'package:pica_comic/network/cloudflare_session_persistence.dart';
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

  String get urlOrigin => Uri.parse(url).origin;

  String? get sourceKey =>
      originalRequest?.extra['sourceKey']?.toString() ??
      sourceKeyForCloudflareHost(Uri.parse(url).host);

  static String? sourceKeyForHost(String host) =>
      sourceKeyForCloudflareHost(host);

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

/// A challenge waiting for an interactive Cloudflare verification.
///
/// Challenges are keyed by origin, so concurrent requests to the same source
/// share one edge entry and one verification page.  A caller that owns a
/// retryable request may attach it through [CloudflareChallengeCenter.bindRetry]
/// and release that subscription when its page goes away.
class CloudflareChallenge {
  CloudflareChallenge(this.exception);

  final CloudflareException exception;
  final _retries = <Object, FutureOr<void> Function()>{};

  String get key => exception.urlOrigin;

  String? get sourceKey =>
      exception.sourceKey ?? sourceKeyForCloudflareHost(Uri.parse(key).host);
}

/// Maps a challenge host to a PicaComic source key for per-page button scoping.
String? sourceKeyForCloudflareHost(String host) {
  final value = host.toLowerCase();
  bool matches(String domain) => value == domain || value.endsWith('.$domain');
  if (matches('iwara.tv')) return 'iwara';
  if (matches('missav.ai')) return 'missav';
  if (matches('hanime1.me')) return 'hanime';
  if (matches('jable.tv')) return 'jable';
  if (matches('rule34video.com')) return 'rule34video';
  if (matches('nhentai.net')) return 'nhentai';
  if (matches('e-hentai.org') || matches('exhentai.org')) return 'ehentai';
  if (matches('18comic.vip') ||
      matches('18comic.me') ||
      matches('jmcomic.me')) {
    return 'jm';
  }
  return null;
}

/// Which pending Cloudflare challenges the current page should show.
class CloudflareScope {
  const CloudflareScope.all()
      : showAll = true,
        sourceKeys = const {};

  const CloudflareScope.sources(this.sourceKeys) : showAll = false;

  static const none = CloudflareScope.sources(<String>{});

  final bool showAll;
  final Set<String> sourceKeys;

  bool allows(CloudflareChallenge challenge) {
    if (showAll) return true;
    final key = challenge.sourceKey;
    return key != null && sourceKeys.contains(key);
  }

  @override
  bool operator ==(Object other) =>
      other is CloudflareScope &&
      other.showAll == showAll &&
      _sameStringSet(other.sourceKeys, sourceKeys);

  @override
  int get hashCode => Object.hash(showAll, Object.hashAllUnordered(sourceKeys));
}

bool _sameStringSet(Set<String> a, Set<String> b) {
  if (a.length != b.length) return false;
  for (final item in a) {
    if (!b.contains(item)) return false;
  }
  return true;
}

Uri canonicalCloudflareChallengeUri(Uri uri) {
  if (uri.host.toLowerCase().endsWith('iwara.tv')) {
    return Uri.parse('https://www.iwara.tv/');
  }
  return uri;
}

/// Process-wide challenge registry used by the root Overlay.
///
/// This is deliberately independent from [CloudflareVerificationCoordinator]:
/// the coordinator deduplicates active WebView sessions, while this registry
/// keeps a small, user-visible queue for challenges discovered by background
/// requests.  Verification callers can continue using [passCloudflare]
/// directly; the registry only adds the unobtrusive entry point.
class CloudflareChallengeCenter extends ChangeNotifier {
  CloudflareChallengeCenter(
      {Future<bool> Function(CloudflareException)? verify})
      : _verify = verify;

  static final instance = CloudflareChallengeCenter();

  final Future<bool> Function(CloudflareException)? _verify;
  final _pending = <String, CloudflareChallenge>{};
  String? _opening;
  CloudflareScope _baseScope = CloudflareScope.none;
  final _markerStack = <Object>[];
  final _markerScopes = <Object, CloudflareScope>{};
  final _resolvedAt = <String, DateTime>{};

  List<CloudflareChallenge> get pending =>
      List<CloudflareChallenge>.unmodifiable(_pending.values);

  /// Current effective visibility: the topmost active marker (pushed pages such
  /// as Accounts) wins; otherwise the base scope reported by the current main
  /// tab / source switcher.
  CloudflareScope get scope {
    for (final owner in _markerStack.reversed) {
      final scope = _markerScopes[owner];
      if (scope != null) return scope;
    }
    return _baseScope;
  }

  /// Base scope for the currently visible main tab page (no pushed marker).
  void setScope(CloudflareScope value) {
    if (_baseScope == value) return;
    _baseScope = value;
    notifyListeners();
  }

  void activateScope(Object owner, CloudflareScope scope) {
    _markerStack.remove(owner);
    _markerStack.add(owner);
    final changed = _markerScopes[owner] != scope;
    _markerScopes[owner] = scope;
    if (changed || _markerStack.length == 1) notifyListeners();
  }

  void deactivateScope(Object owner) {
    if (!_markerScopes.containsKey(owner)) return;
    final wasTop = owner == _markerStack.last;
    _markerStack.remove(owner);
    _markerScopes.remove(owner);
    if (wasTop) notifyListeners();
  }

  List<CloudflareChallenge> get visiblePending =>
      List<CloudflareChallenge>.unmodifiable(
          _pending.values.where(_isVisibleAndUnverified));

  int get count => _pending.length;

  bool get opening => _opening != null;

  void enqueue(CloudflareException exception, {DateTime? pageErrorSince}) {
    final rawUri = Uri.parse(exception.url);
    final uri = canonicalCloudflareChallengeUri(rawUri);
    final key = uri.origin;
    // Iwara's API returns fake 403 challenges that do not block browser usage;
    // never surface an edge CF verification button for them.
    if (uri.host.toLowerCase().endsWith('iwara.tv')) return;
    // After a successful verification, stale page errors that were mounted
    // before it must not re-pop the button. A genuinely new challenge (the
    // interceptor saw a fresh 403) has no stale marker and still shows.
    final resolved = _resolvedAt[key];
    if (resolved != null &&
        pageErrorSince != null &&
        pageErrorSince.isBefore(resolved)) {
      return;
    }
    if (_pending.containsKey(key)) return;
    _browserVerifiedAt.remove(key);
    final normalized = rawUri.origin == key
        ? exception
        : CloudflareException(uri.toString(),
            originalRequest: exception.originalRequest,
            challengeHeader: exception.challengeHeader);
    _pending[key] = CloudflareChallenge(normalized);
    // Detached/background requests must not grow the process-wide queue forever.
    while (_pending.length > 32) {
      _pending.remove(_pending.keys.first);
    }
    notifyListeners();
  }

  void bindRetry(Uri uri, Object owner, FutureOr<void> Function() retry) {
    final challenge = _pending[canonicalCloudflareChallengeUri(uri).origin];
    if (challenge == null) return;
    challenge._retries[owner] = retry;
  }

  void releaseRetry(Uri uri, Object owner) {
    _pending[canonicalCloudflareChallengeUri(uri).origin]
        ?._retries
        .remove(owner);
  }

  /// Origins whose challenge is currently being rendered *inside* the site's
  /// own page. The edge button would duplicate that UI, so it hides instead.
  final _pageOwnedChallenges = <String>{};

  /// Declares that [origin] shows Cloudflare's challenge inside the page body
  /// (site-rendered verification), so the floating edge entry must not appear
  /// alongside it. Passing false removes the mark once the page is through.
  void setPageOwnedChallenge(String origin, bool owned) {
    final parsed = Uri.tryParse(origin);
    final key = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    final changed = owned
        ? _pageOwnedChallenges.add(key)
        : _pageOwnedChallenges.remove(key);
    if (changed) notifyListeners();
  }

  bool isPageOwnedChallenge(String origin) {
    final parsed = Uri.tryParse(origin);
    final key = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    return _pageOwnedChallenges.contains(key);
  }

  /// Origins verified inside a site's own browser page during this session.
  /// The floating edge button hides for them because the page already owns the
  /// challenge UI; only a fresh API challenge (new [enqueue]) re-arms it.
  final _browserVerifiedAt = <String, DateTime>{};

  /// Marks [origin] as verified by an in-page browser flow (not the edge
  /// button). Returns false when the origin is unknown.
  bool suspendForBrowserPage(String origin) {
    final parsed = Uri.tryParse(origin);
    final key = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    var matched = false;
    for (final entry in _pending.entries.toList()) {
      if (entry.key == key || entry.key == origin) {
        matched = true;
        _pending.remove(entry.key);
      }
    }
    _browserVerifiedAt[key] = DateTime.now();
    while (_browserVerifiedAt.length > 32) {
      _browserVerifiedAt.remove(_browserVerifiedAt.keys.first);
    }
    if (matched) notifyListeners();
    return matched;
  }

  bool isBrowserVerified(String origin) {
    final parsed = Uri.tryParse(origin);
    final key = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    return _browserVerifiedAt.containsKey(key);
  }

  void complete(String origin) {
    final parsed = Uri.tryParse(origin);
    final key = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    var resolvedKey = key;
    var challenge = _pending.remove(key);
    // Verification callbacks can report a redirect host (e.g. www) while the
    // queued challenge used the original host. Match by sourceKey or host too.
    if (challenge == null && parsed != null && parsed.host.isNotEmpty) {
      final wantedSource = sourceKeyForCloudflareHost(parsed.host);
      for (final entry in _pending.entries.toList()) {
        final entryHost = Uri.tryParse(entry.key)?.host ?? '';
        if ((wantedSource != null && entry.value.sourceKey == wantedSource) ||
            (entryHost.isNotEmpty &&
                (entryHost == parsed.host ||
                    parsed.host.endsWith('.$entryHost') ||
                    entryHost.endsWith('.${parsed.host}')))) {
          resolvedKey = entry.key;
          challenge = _pending.remove(entry.key);
          break;
        }
      }
    }
    _resolvedAt[key] = DateTime.now();
    // Invalidate per-origin verification-bound cooldowns (e.g. MissAV browser
    // session cooldowns) on every successful completion path.
    _verificationRevisions[key] = ++_verificationRevision;
    if (resolvedKey != key) {
      _resolvedAt[resolvedKey] = DateTime.now();
      _verificationRevisions[resolvedKey] = _verificationRevision;
    }
    if (challenge == null) return;
    notifyListeners();
    for (final retry in challenge._retries.values.toList()) {
      unawaited(Future<void>.sync(retry).catchError((Object error) {
        Log.warning('Cloudflare',
            'Verified page reload failed: ${safeNetworkError(error)}');
      }));
    }
  }

  Future<void> open(String origin) async {
    final parsed = Uri.tryParse(origin);
    final canonical = parsed == null
        ? origin
        : canonicalCloudflareChallengeUri(parsed).origin;
    var key = _pending.containsKey(origin)
        ? origin
        : _pending.containsKey(canonical)
            ? canonical
            : null;
    if (key == null && parsed != null) {
      final wantedSource = sourceKeyForCloudflareHost(parsed.host);
      for (final entry in _pending.entries) {
        if ((wantedSource != null && entry.value.sourceKey == wantedSource) ||
            Uri.tryParse(entry.key)?.host == parsed.host) {
          key = entry.key;
          break;
        }
      }
    }
    final challenge = key == null ? null : _pending[key];
    if (challenge == null || opening) return;
    final targetKey = key!;
    _opening = targetKey;
    notifyListeners();
    try {
      final verify = _verify;
      if (verify != null) {
        if (await verify(challenge.exception)) complete(targetKey);
      } else {
        await passCloudflare(challenge.exception, () {});
      }
    } catch (error) {
      Log.warning(
          'Cloudflare', 'Verification failed: ${safeNetworkError(error)}');
    } finally {
      _opening = null;
      notifyListeners();
    }
  }

  bool _isVisibleAndUnverified(CloudflareChallenge challenge) =>
      scope.allows(challenge) &&
      !_pageOwnedChallenges.contains(challenge.key) &&
      !isPageOwnedChallenge(challenge.key);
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
  // A successful browser session for this origin also clears any pending edge
  // prompt for the same challenge domain.
  CloudflareChallengeCenter.instance.complete(uri.origin);
}

class CloudflareInterceptor extends Interceptor {
  CloudflareInterceptor(
      {this.challengeHosts = const {},
      this.userAgent,
      this.enqueueChallenge = true});

  // Callers with document fallback decide after inspecting the browser response.
  final bool enqueueChallenge;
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
      final exception = CloudflareException(url,
          originalRequest: response.requestOptions,
          challengeHeader: _challengeHeaderFlags[url] ?? false,
          originalResponse: response);
      if (enqueueChallenge)
        CloudflareChallengeCenter.instance.enqueue(exception);
      return exception;
    }
    return null;
  }

  bool _isConfiguredHost(String host) => challengeHosts.any((candidate) {
        final domain = candidate.toLowerCase();
        final value = host.toLowerCase();
        return value == domain || value.endsWith('.$domain');
      });
}

Future<void> _persistVerifiedSession(
  Uri verificationUri,
  List<io.Cookie> cookies,
  String verifiedUA, {
  required void Function(String) trace,
  required void Function(Object) logSyncFailure,
}) async {
  try {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setString(
        _userAgentKey(verificationUri), verifiedUA)) {
      throw StateError('Could not persist browser UA');
    }
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null) {
      Log.warning(
          'Cloudflare', 'Cookie jar is not ready; verification not saved');
      return;
    }
    jar.saveVerifiedCookies(verificationUri, cookies,
        replaceNames: const {'cf_clearance'}, allowMissingNames: true);
    await savePersistedCloudflareSession(verificationUri, cookies, verifiedUA);
    if (appdata.implicitData.length > 3) {
      appdata.implicitData[3] = verifiedUA;
      await appdata.writeImplicitData();
    }
    trace('session-persisted');
  } catch (error) {
    logSyncFailure(error);
  }
}

Future<void> passCloudflare(
    CloudflareException e, void Function() onFinished) async {
  final uri = Uri.parse(e.url);
  // Keep direct callers fully compatible while making every detected
  // challenge reachable from the global edge entry point.
  CloudflareChallengeCenter.instance.enqueue(e);
  try {
    await _cloudflareVerificationCoordinator.run(
      uri,
      () => _passCloudflareOnce(
          uri, e.originalRequest ?? _challengeRequests[e.url]),
      onVerified: () {
        CloudflareChallengeCenter.instance.complete(uri.origin);
        final verifiedUri = canonicalCloudflareChallengeUri(uri);
        _verificationRevisions.remove(verifiedUri.origin);
        _verificationRevisions[verifiedUri.origin] = ++_verificationRevision;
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
  // Never open an API endpoint as the verification page. Chromium renders a
  // successful JSON response as a plain document, which looks like a fake
  // Cloudflare page to the user and leaves the original page behind it. API
  // challenges use the site's HTML origin instead. Other sites keep their
  // challenged path because it may be the only route that presents the edge
  // challenge.
  final verificationUri = uri.host.toLowerCase().startsWith('api.')
      ? Uri(scheme: uri.scheme, host: uri.host.substring(4), port: uri.port)
      : uri;
  final url = verificationUri.toString();
  final verifiedPageScript = cloudflareVerificationScript(verificationUri);
  final fastVerifiedPageScript =
      cloudflareFastVerificationScript(verificationUri);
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
    jar.saveVerifiedCookies(verificationUri, cookies,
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
      // Fast path: once Cloudflare confirms the page is verified, read the
      // session data and close the verification route immediately; the slower
      // persistence steps (SharedPreferences / implicitData) run in background
      // so the user returns to the site right away while it loads silently.
      final ua = await readUserAgent().timeout(const Duration(seconds: 3));
      final cookies = await verifiedCloudflareCookies(
        uri: verificationUri,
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

      // Return to the site immediately; persistence is sequential behind this.
      if (completionGate.tryComplete()) {
        verified = true;
        sessionPoll?.cancel();
        // Publish in-memory session before closing so the retry can use it.
        _verifiedUserAgents[verificationUri.origin] = verifiedUA;
        saveCookies(cookies);
        trace('session-verified close-verification');
        close();
      }
      unawaited(_persistVerifiedSession(
        verificationUri,
        cookies,
        verifiedUA,
        trace: trace,
        logSyncFailure: logSyncFailure,
      ));
    } catch (error) {
      logSyncFailure(error);
      return;
    } finally {
      sessionSyncInProgress = false;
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
        final saved = preferences.getString(_userAgentKey(verificationUri));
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
                  .evaluateJavascript(source: fastVerifiedPageScript)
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
                                    if (!completionGate.completed) {
                                      statusMessage.value =
                                          '尚未检测到验证完成，请先完成页面中的 Cloudflare 验证';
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

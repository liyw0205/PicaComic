import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html;

const _cloudflareChallengeTitlePattern =
    r'^(?:Just a moment|\u8bf7\u7a0d\u5019|\u8bf7\u7a0d\u7b49|'
    r'\u8acb\u7a0d\u5019|\u8acb\u7a0d\u7b49)';

String cloudflareVerificationScript(Uri uri) =>
    '(() => { if (location.origin !== ${jsonEncode(uri.origin)} || '
    "document.readyState === 'loading' || !document.body) return false; "
    // Require a received, interactive document, not an initial blank page. Do
    // not wait for ads to finish, or mistake a localized 403 page for success.
    "const navigation = performance.getEntriesByType('navigation')[0]; "
    "const timing = navigation || performance.timing; "
    "if (!timing || !timing.responseStart || !timing.domInteractive) "
    "return false; "
    "const status = navigation && navigation.responseStatus; "
    "if (status && (status < 200 || status >= 400)) return false; "
    "const title = document.title.trim(); "
    "const errorPage = document.querySelector('#cf-error-details'); "
    "if (/\\b5\\d\\d\\s*:/i.test(title) || "
    "(errorPage && /Error code\\s*5\\d\\d/i.test(errorPage.textContent))) "
    "return false; "
    'const bodyText = (document.body.innerText || document.body.textContent || "").trim(); '
    'if (!bodyText) return false; '
    // JSON API hosts answer with a plain object; Chrome renders it as text.
    // Accept such a document once it is interactive and in the expected origin.
    "const contentType = (document.contentType || '').toLowerCase(); "
    "if (contentType.includes('json')) { "
    "const raw = document.querySelector('pre')?.textContent || bodyText; "
    "try { const value = JSON.parse(raw); "
    "return !!value && typeof value === 'object' && !value.message && !value.error; "
    "} catch (_) { return false; } } "
    'return !/$_cloudflareChallengeTitlePattern/i.test(document.title.trim()) && '
    "!document.querySelector('script[src*=\"/cdn-cgi/challenge-platform/\"]"
    "[src*=\"/orchestrate/chl_page/\"]') && "
    "!document.querySelector('#challenge-form, #challenge-running, "
    "#cf-browser-verification') && !(() => { "
    "const stage = document.querySelector('#challenge-stage'); "
    "return stage && stage.getClientRects().length > 0 && "
    "window.getComputedStyle(stage).visibility !== 'hidden' && "
    "stage.textContent.trim().length > 0; })(); })()";

/// Fast "challenge cleared" predicate for the mobile verification WebView.
///
/// Unlike [cloudflareVerificationScript], this does not wait for the site
/// document to become interactive or for its body text to arrive. Once the
/// navigation has received a successful response and no Cloudflare challenge
/// markers remain, the challenge is over: the verification WebView can close
/// immediately and the site loads silently in the caller's own browser.
String cloudflareFastVerificationScript(Uri uri) =>
    '(() => { if (location.origin !== ${jsonEncode(uri.origin)}) return false; '
    "const navigation = performance.getEntriesByType('navigation')[0]; "
    "const timing = navigation || performance.timing; "
    "if (!timing || !timing.responseStart) return false; "
    "const status = navigation && navigation.responseStatus; "
    "if (status && (status < 200 || status >= 400)) return false; "
    "const title = document.title.trim(); "
    "const errorPage = document.querySelector('#cf-error-details'); "
    "if (/\\b5\\d\\d\\s*:/i.test(title) || "
    "(errorPage && /Error code\\s*5\\d\\d/i.test(errorPage.textContent))) "
    "return false; "
    'return !/$_cloudflareChallengeTitlePattern/i.test(title) && '
    "!document.querySelector('script[src*=\"/cdn-cgi/challenge-platform/\"]"
    "[src*=\"/orchestrate/chl_page/\"]') && "
    "!document.querySelector('#challenge-form, #challenge-running, "
    "#cf-browser-verification') && !(() => { "
    "const stage = document.querySelector('#challenge-stage'); "
    "return stage && stage.getClientRects().length > 0 && "
    "window.getComputedStyle(stage).visibility !== 'hidden' && "
    "stage.textContent.trim().length > 0; })(); })()";

bool isCloudflareVerificationResult(Object? result) =>
    result == true || result == 'true' || result == '"true"';

bool isCloudflareChallengePage(Object? data, int? statusCode) {
  final body = switch (data) {
    String value => value,
    List<int> value => utf8.decode(value, allowMalformed: true),
    _ => '',
  };
  final hasChallengeScript = body.contains('/cdn-cgi/challenge-platform/') ||
      body.contains('cf-chl-') ||
      body.contains('_cf_chl_opt') ||
      body.contains('cf-browser-verification');
  if (!hasChallengeScript) return false;
  if (statusCode == 403 || statusCode == 503) return true;
  // Successful pages may include Cloudflare's background JS or Turnstile.
  final title = html.parse(body).querySelector('title')?.text.trim();
  return title != null &&
      RegExp(_cloudflareChallengeTitlePattern, caseSensitive: false)
          .hasMatch(title);
}

class CloudflareCompletionGate {
  bool _completed = false;

  bool get completed => _completed;

  bool tryComplete() {
    if (_completed) return false;
    _completed = true;
    return true;
  }
}

class _CloudflareVerification {
  final result = Completer<bool>();
  final callbacks = <void Function()>{};
}

class CloudflareVerificationCoordinator {
  final _active = <String, _CloudflareVerification>{};

  Future<bool> run(Uri uri, Future<bool> Function() verify,
      {void Function()? onVerified}) {
    final key = uri.origin;
    final existing = _active[key];
    final flow = existing ?? _CloudflareVerification();
    if (onVerified != null) flow.callbacks.add(onVerified);
    if (existing == null) {
      _active[key] = flow;
      unawaited(_verify(key, flow, verify));
    }
    return flow.result.future;
  }

  Future<void> _verify(String key, _CloudflareVerification flow,
      Future<bool> Function() verify) async {
    try {
      final verified = await verify();
      if (verified) {
        for (final callback in flow.callbacks.toList()) {
          callback();
        }
      }
      flow.result.complete(verified);
    } catch (error, stack) {
      flow.result.completeError(error, stack);
    } finally {
      if (identical(_active[key], flow)) _active.remove(key);
    }
  }
}

Future<List<Cookie>?> verifiedCloudflareCookies({
  required Uri uri,
  required Future<List<Cookie>> Function() readCookies,
  required Future<bool> Function() isVerifiedPage,
  bool allowWithoutClearance = false,
}) async {
  final snapshot = await readCookies();
  final now = DateTime.now();
  final cookies = snapshot.where((cookie) {
    final domain = cookie.domain;
    final host = uri.host.toLowerCase();
    if (domain != null && domain.isNotEmpty) {
      final normalized = domain.toLowerCase();
      if (normalized.startsWith('.')) {
        final suffix = normalized.substring(1);
        if (host != suffix && !host.endsWith('.$suffix')) return false;
      } else if (host != normalized) {
        return false;
      }
    }
    final path = cookie.path;
    final requestPath = uri.path.isEmpty ? '/' : uri.path;
    if (path != null && path.isNotEmpty && path != '/') {
      if (requestPath != path &&
          !(requestPath.startsWith(path) &&
              (path.endsWith('/') ||
                  requestPath.length > path.length &&
                      requestPath[path.length] == '/'))) {
        return false;
      }
    }
    return (cookie.expires == null || cookie.expires!.isAfter(now)) &&
        (!cookie.secure || uri.scheme == 'https');
  }).toList();
  final hasClearance = cookies.any((cookie) =>
      cookie.name == 'cf_clearance' && cookie.value.trim().isNotEmpty);
  if (!allowWithoutClearance && !hasClearance) return null;
  if (!await isVerifiedPage()) return null;
  return cookies;
}

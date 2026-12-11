import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html;

String cloudflareVerificationScript(Uri uri) =>
    'location.origin === ${jsonEncode(uri.origin)} && '
    // Ads can delay load completion; old challenge globals are not proof of an
    // active challenge once the verified site's document is interactive.
    "document.readyState !== 'loading' && !!document.body && "
    "!/^Just a moment/i.test(document.title) && "
    "!document.querySelector('#challenge-form, #challenge-running, "
    "#cf-browser-verification') && !(() => { "
    "const stage = document.querySelector('#challenge-stage'); "
    "return stage && stage.getClientRects().length > 0 && "
    "window.getComputedStyle(stage).visibility !== 'hidden' && "
    "stage.textContent.trim().length > 0; })()";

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
  final title =
      html.parse(body).querySelector('title')?.text.trim().toLowerCase();
  return title?.startsWith('just a moment') == true;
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
  if (!cookies.any((cookie) =>
      cookie.name == 'cf_clearance' && cookie.value.trim().isNotEmpty)) {
    return null;
  }
  if (!await isVerifiedPage()) return null;
  return cookies;
}

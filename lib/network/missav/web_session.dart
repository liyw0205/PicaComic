import 'dart:io';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'browser_scripts.dart';

Future<bool?> readMissAvBrowserAuthentication(InAppWebViewController controller,
    {bool probe = true}) async {
  final known = await controller
      .evaluateJavascript(source: missAvAuthenticated)
      .timeout(const Duration(seconds: 3));
  if (isMissAvAuthenticatedResult(known)) return true;
  if (!probe) return null;
  final response = await controller
      .callAsyncJavaScript(functionBody: missAvAccountProbe)
      .timeout(const Duration(seconds: 5));
  final value = decodeMissAvSnapshot(response?.value)?['authenticated'];
  return value is bool ? value : null;
}

bool isMissAvAuthenticatedResult(Object? value) =>
    value == true || value == 'true' || value == '"true"';

bool hasMissAvSessionCookies(Iterable<Cookie> cookies) {
  final now = DateTime.now();
  return cookies.any((cookie) {
    var domain = cookie.domain?.toLowerCase();
    if (domain?.startsWith('.') == true) domain = domain!.substring(1);
    return (cookie.name == 'user_uuid' ||
            RegExp(r'session|sess|auth|remember|login', caseSensitive: false)
                .hasMatch(cookie.name)) &&
        cookie.value.isNotEmpty &&
        (domain == null ||
            domain == 'missav.ai' ||
            domain.endsWith('.missav.ai')) &&
        (cookie.expires == null || cookie.expires!.isAfter(now));
  });
}

class MissAvWebLoginFlow {
  bool _busy = false;
  bool _completed = false;
  bool _cancelled = false;
  int _generation = 0;

  bool get completed => _completed;

  void invalidate() => _generation++;

  void cancel() {
    _cancelled = true;
    invalidate();
  }

  Future<bool> probe({
    required Future<Object?> Function() readAuthentication,
    required Future<List<Cookie>> Function() readCookies,
    required Future<String?> Function() readUserAgent,
    required Future<bool> Function(List<Cookie> cookies, String? userAgent)
        publish,
    required void Function() close,
    bool Function()? isCurrent,
  }) async {
    if (_busy || _completed || _cancelled) return false;
    _busy = true;
    final generation = _generation;
    bool current() =>
        !_cancelled && generation == _generation && (isCurrent?.call() ?? true);
    try {
      if (!isMissAvAuthenticatedResult(await readAuthentication()) ||
          !current()) {
        return false;
      }
      final cookies = await readCookies();
      if (!hasMissAvSessionCookies(cookies) || !current()) return false;
      final userAgent = await readUserAgent();
      if (!current() || userAgent?.trim().isNotEmpty != true) return false;
      if (!isMissAvAuthenticatedResult(await readAuthentication()) ||
          !current()) {
        return false;
      }
      if (!await publish(cookies, userAgent) || !current()) return false;
      _completed = true;
      close();
      return true;
    } finally {
      _busy = false;
    }
  }
}

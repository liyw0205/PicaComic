import 'dart:async';
import 'dart:io';

final _inferredCookieScope = Expando<bool>();

bool _isHttpUri(Uri uri) =>
    (uri.scheme == 'https' || uri.scheme == 'http') && uri.host.isNotEmpty;

/// Reads only the requested origin; redirects must not leak unrelated accounts.
Future<List<Cookie>> collectWebviewCookies({
  required Uri uri,
  Uri? currentUri,
  required Future<List<Cookie>> Function(Uri uri) readCookies,
  Duration timeout = const Duration(seconds: 3),
  void Function(Object error)? onError,
}) async {
  if (!_isHttpUri(uri)) throw ArgumentError('An HTTP cookie URL is required');
  final urls = <Uri>{Uri.parse('${uri.origin}/'), uri};
  if (currentUri != null &&
      _isHttpUri(currentUri) &&
      currentUri.origin == uri.origin) {
    urls.add(currentUri);
  }
  final cookies = <(String, String?, String?), Cookie>{};
  for (final url in urls) {
    try {
      for (final cookie in await readCookies(url).timeout(timeout)) {
        // A raw-only cookie already observed at / is inherited at deeper URLs.
        if (_inferredCookieScope[cookie] == true &&
            cookies.values.any((saved) =>
                saved.name == cookie.name &&
                saved.value == cookie.value &&
                saved.domain == cookie.domain &&
                saved.path == '/')) {
          continue;
        }
        cookies[(cookie.name, cookie.domain, cookie.path)] = cookie;
      }
    } catch (error) {
      onError?.call(error);
    }
  }
  return cookies.values.toList(growable: false);
}

/// Android's raw header is the live native cookie store, including HttpOnly.
/// Parse cookie-info ourselves: the plugin misinterprets Max-Age as milliseconds.
List<Cookie> decodeAndroidWebviewCookies({
  required Uri uri,
  required String header,
  Iterable<String> cookieInfo = const [],
  DateTime? now,
}) {
  final timestamp = now ?? DateTime.now();
  final metadata = <Cookie>[];
  for (final value in cookieInfo) {
    try {
      final cookie = Cookie.fromSetCookieValue(value);
      if (cookie.maxAge != null) {
        cookie.expires = timestamp.add(Duration(seconds: cookie.maxAge!));
      }
      cookie.maxAge = null;
      metadata.add(cookie);
    } on FormatException {
      // A malformed metadata entry must not discard the native header.
    }
  }
  final result = <(String, String?, String?), Cookie>{};
  for (final pair in header.split(';')) {
    final separator = pair.indexOf('=');
    if (separator < 1) continue;
    final name = pair.substring(0, separator).trim();
    final value = pair.substring(separator + 1).trim();
    try {
      final matches = metadata
          .where((cookie) => cookie.name == name && cookie.value == value)
          .toList();
      if (matches.isEmpty) {
        // No metadata: scope to the observed host/path instead of broadening it.
        matches.add(Cookie(name, value)
          ..domain = uri.host
          ..path = uri.path.isEmpty ? '/' : uri.path
          ..secure = uri.scheme == 'https'
          ..httpOnly = true);
        _inferredCookieScope[matches.single] = true;
      }
      for (final cookie in matches) {
        cookie.domain ??= uri.host;
        cookie.path ??= uri.path.isEmpty ? '/' : uri.path;
        // The browser still sends this cookie; stale metadata is not authority.
        if (cookie.expires != null && !cookie.expires!.isAfter(timestamp)) {
          cookie.expires = null;
        }
        result[(cookie.name, cookie.domain, cookie.path)] = cookie;
      }
    } on FormatException {
      // Skip invalid pairs without logging account cookie values.
    }
  }
  return result.values.toList(growable: false);
}

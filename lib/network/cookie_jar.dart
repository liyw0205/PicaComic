import 'dart:io';

import 'package:dio/dio.dart';
import 'package:pica_comic/network/cloudflare_session_persistence.dart';
import 'package:sqlite3/sqlite3.dart';

class CookieJarSql {
  late Database _db;

  final String path;
  final _responseGenerations = <String, int>{};
  final _pausedDomains = <String, int>{};

  CookieJarSql(this.path) {
    init();
  }

  void init() {
    _db = sqlite3.open(path);
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cookies (
        name TEXT NOT NULL,
        value TEXT NOT NULL,
        domain TEXT NOT NULL,
        path TEXT,
        expires INTEGER,
        secure INTEGER,
        httpOnly INTEGER,
        PRIMARY KEY (name, domain, path)
      );
    ''');
  }

  void saveFromResponse(Uri uri, List<Cookie> cookies) {
    // The SQLite schema uses a bare host for host-only cookies. Preserve the
    // distinction by canonicalizing an explicit Domain attribute to a dot
    // domain before persisting it.
    for (var cookie in cookies) {
      if (cookie.maxAge != null) {
        cookie.expires = DateTime.now().add(Duration(seconds: cookie.maxAge!));
      }
      final domain = cookie.domain;
      if (domain != null && domain.isNotEmpty && !domain.startsWith('.')) {
        cookie.domain = '.$domain';
      }
    }
    saveCookies(cookies, defaultDomain: uri.host);
  }

  /// Saves a batch atomically so callers can verify it before discarding a
  /// source copy (for example, during a storage migration).
  void saveCookies(Iterable<Cookie> cookies, {String? defaultDomain}) {
    final pending = cookies.toList(growable: false);
    if (pending.isEmpty) {
      return;
    }

    _transaction(() {
      for (var cookie in pending) {
        _writeCookie(cookie, defaultDomain: defaultDomain);
      }
    });
  }

  /// Publishes verified browser cookies without leaving old named partitions
  /// or allowing an in-flight response to restore a stale copy.
  void saveVerifiedCookies(Uri uri, Iterable<Cookie> cookies,
      {Set<String> replaceNames = const {}, bool allowMissingNames = false}) {
    final domains = _getAcceptedDomains(uri.host);
    final pending = cookies.toList(growable: false);
    if (pending.any((cookie) =>
        !domains.contains(_normalizeDomain(cookie.domain ?? uri.host)))) {
      throw ArgumentError('Cookies must belong to the verified URI');
    }
    if (!allowMissingNames &&
        replaceNames.any((name) => !pending
            .any((cookie) => cookie.name == name && cookie.value.isNotEmpty))) {
      throw ArgumentError('Named replacements must include a nonempty cookie');
    }
    _transaction(() {
      for (final domain in domains) {
        for (final name in replaceNames) {
          _db.execute('DELETE FROM cookies WHERE domain = ? AND name = ?;',
              [domain, name]);
        }
      }
      for (final cookie in pending) {
        _writeCookie(cookie, defaultDomain: uri.host);
      }
    });
    for (final domain in domains) {
      _responseGenerations[domain] = (_responseGenerations[domain] ?? 0) + 1;
    }
  }

  List<Cookie> loadCookiesForDomains(Iterable<String> domains) => [
        for (final domain
            in domains.map(_normalizeDomain).whereType<String>().toSet())
          ..._loadWithDomain(domain),
      ];

  /// Replaces only the account's exact domains; a failure restores the batch.
  void replaceCookiesForDomains(
      Iterable<String> domains, Iterable<Cookie> cookies) {
    final scope = domains.map(_normalizeDomain).whereType<String>().toSet();
    final pending = cookies.toList(growable: false);
    if (scope.isEmpty ||
        pending.any(
            (cookie) => !scope.contains(_normalizeDomain(cookie.domain)))) {
      throw ArgumentError('Cookies must belong to the replacement scope');
    }
    _transaction(() {
      for (final domain in scope) {
        _db.execute('DELETE FROM cookies WHERE domain = ?;', [domain]);
      }
      for (final cookie in pending) {
        _writeCookie(cookie);
      }
    });
    for (final domain in scope) {
      _responseGenerations[domain] = (_responseGenerations[domain] ?? 0) + 1;
    }
  }

  /// Account publication can await a source-file save without accepting stale
  /// response cookies from any client using this jar, including image requests.
  void Function() pauseResponseCookiesForDomains(Iterable<String> domains) {
    final scope = domains.map(_normalizeDomain).whereType<String>().toSet();
    for (final domain in scope) {
      _pausedDomains[domain] = (_pausedDomains[domain] ?? 0) + 1;
      _responseGenerations[domain] = (_responseGenerations[domain] ?? 0) + 1;
    }
    var released = false;
    return () {
      if (released) return;
      released = true;
      for (final domain in scope) {
        _pausedDomains[domain] = _pausedDomains[domain]! - 1;
      }
    };
  }

  bool Function() responseCookieGuard(Uri uri) {
    final domains = _getAcceptedDomains(uri.host);
    final generations = {
      for (final domain in domains) domain: _responseGenerations[domain] ?? 0,
    };
    return () => domains.every((domain) =>
        (_pausedDomains[domain] ?? 0) == 0 &&
        (_responseGenerations[domain] ?? 0) == generations[domain]);
  }

  void _writeCookie(Cookie cookie, {String? defaultDomain}) {
    final domain = _normalizeDomain(cookie.domain ?? defaultDomain);
    if (domain == null || domain.isEmpty) {
      throw ArgumentError('A cookie domain is required');
    }
    _db.execute('''
      INSERT OR REPLACE INTO cookies (name, value, domain, path, expires, secure, httpOnly)
      VALUES (?, ?, ?, ?, ?, ?, ?);
    ''', [
      cookie.name,
      cookie.value,
      domain,
      _normalizePath(cookie.path),
      cookie.expires?.millisecondsSinceEpoch,
      cookie.secure ? 1 : 0,
      cookie.httpOnly ? 1 : 0,
    ]);
  }

  void _transaction(void Function() operation) {
    _db.execute('BEGIN TRANSACTION;');
    try {
      operation();
      _db.execute('COMMIT;');
    } catch (_) {
      try {
        _db.execute('ROLLBACK;');
      } catch (_) {
        // Preserve the original write error if rollback is unavailable.
      }
      rethrow;
    }
  }

  /// Returns whether the exact persisted representation of [cookie] exists.
  bool containsCookie(Cookie cookie, {String? defaultDomain}) {
    final domain = _normalizeDomain(cookie.domain ?? defaultDomain);
    if (domain == null || domain.isEmpty) {
      return false;
    }
    final rows = _db.select('''
      SELECT value, expires, secure, httpOnly
      FROM cookies
      WHERE name = ? AND domain = ? AND path = ?;
    ''', [cookie.name, domain, _normalizePath(cookie.path)]);
    return rows.any((row) =>
        row["value"] == cookie.value &&
        row["expires"] == cookie.expires?.millisecondsSinceEpoch &&
        row["secure"] == (cookie.secure ? 1 : 0) &&
        row["httpOnly"] == (cookie.httpOnly ? 1 : 0));
  }

  List<Cookie> _loadWithDomain(String domain) {
    var rows = _db.select('''
      SELECT name, value, domain, path, expires, secure, httpOnly
      FROM cookies
      WHERE domain = ?;
    ''', [domain]);

    return rows
        .map((row) => Cookie(
              row["name"] as String,
              row["value"] as String,
            )
              ..domain = row["domain"] as String
              ..path = row["path"] as String
              ..expires = row["expires"] == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(row["expires"] as int)
              ..secure = row["secure"] == 1
              ..httpOnly = row["httpOnly"] == 1)
        .toList();
  }

  List<String> _getAcceptedDomains(String host) {
    final normalizedHost = host.toLowerCase();
    final acceptedDomains = <String>[normalizedHost];
    final hostParts = normalizedHost.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      final suffix = hostParts.sublist(i).join(".");
      acceptedDomains.add(".$suffix");
    }
    return acceptedDomains;
  }

  List<Cookie> loadForRequest(Uri uri) {
    // if uri.host is example.example.com, acceptedDomains will be [".example.example.com", ".example.com", "example.com"]
    var acceptedDomains = _getAcceptedDomains(uri.host);

    var cookies = <Cookie>[];
    for (var domain in acceptedDomains) {
      cookies.addAll(_loadWithDomain(domain));
    }

    // check expires
    var expires = cookies.where((cookie) =>
        cookie.expires != null && cookie.expires!.isBefore(DateTime.now()));
    for (var cookie in expires) {
      _db.execute('''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''', [cookie.name, cookie.domain, cookie.path]);
    }

    return cookies
        .where((element) =>
            !expires.contains(element) &&
            (!element.secure || uri.scheme.toLowerCase() == 'https') &&
            _checkPathMatch(uri, element.path))
        .toList();
  }

  bool _checkPathMatch(Uri uri, String? cookiePath) {
    if (cookiePath == null) {
      return true;
    }

    final requestPath = uri.path.isEmpty ? "/" : uri.path;
    final normalizedCookiePath = cookiePath.isEmpty ? "/" : cookiePath;
    if (normalizedCookiePath == requestPath) {
      return true;
    }

    if (normalizedCookiePath == "/") {
      return true;
    }

    if (!requestPath.startsWith(normalizedCookiePath)) {
      return false;
    }

    return normalizedCookiePath.endsWith("/") ||
        requestPath.length > normalizedCookiePath.length &&
            requestPath[normalizedCookiePath.length] == "/";
  }

  void saveFromResponseCookieHeader(Uri uri, List<String> cookieHeader) {
    var cookies = cookieHeader
        .map((header) => Cookie.fromSetCookieValue(header))
        .toList();
    saveFromResponse(uri, cookies);
  }

  String loadForRequestCookieHeader(Uri uri) {
    var cookies = loadForRequest(uri);
    // RFC 6265 recommends longer paths first. Keep same-name cookies from
    // different paths instead of silently dropping one of them.
    cookies.sort((a, b) =>
        _normalizePath(b.path).length.compareTo(_normalizePath(a.path).length));
    return cookies.map((cookie) => "${cookie.name}=${cookie.value}").join("; ");
  }

  String? _normalizeDomain(String? domain) {
    if (domain == null) {
      return null;
    }
    final value = domain.trim().toLowerCase();
    return value.isEmpty ? null : value;
  }

  String _normalizePath(String? path) {
    if (path == null || path.isEmpty || !path.startsWith('/')) {
      return '/';
    }
    return path;
  }

  void delete(Uri uri, String name) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    for (var domain in acceptedDomains) {
      _db.execute('''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''', [name, domain, uri.path]);
    }
  }

  void deleteUri(Uri uri) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    for (var domain in acceptedDomains) {
      _db.execute('''
        DELETE FROM cookies
        WHERE domain = ?;
      ''', [domain]);
    }
  }

  void deleteAll() {
    _db.execute('''
      DELETE FROM cookies;
    ''');
  }

  void dispose() {
    _db.dispose();
  }
}

class SingleInstanceCookieJar extends CookieJarSql {
  factory SingleInstanceCookieJar(String path) =>
      instance ??= SingleInstanceCookieJar._create(path);

  SingleInstanceCookieJar._create(super.path);

  static SingleInstanceCookieJar? instance;
}

class CookieManagerSql extends Interceptor {
  static const responseGuardKey = 'cookieResponseGuard';
  static const _jarResponseGuardKey = 'cookieJarResponseGuard';

  final CookieJarSql cookieJar;

  CookieManagerSql(this.cookieJar);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!_isCurrent(options)) {
      handler.reject(DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
      ));
      return;
    }
    var cookies = cookieJar.loadForRequestCookieHeader(options.uri);
    options.extra[_jarResponseGuardKey] =
        cookieJar.responseCookieGuard(options.uri);
    if (cookies.isNotEmpty) {
      options.headers["cookie"] = cookies;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final jarGuard = response.requestOptions.extra[_jarResponseGuardKey];
    if (_isCurrent(response.requestOptions) &&
        (jarGuard is! bool Function() || jarGuard())) {
      final setCookies = response.headers["set-cookie"] ?? [];
      cookieJar.saveFromResponseCookieHeader(
          response.requestOptions.uri, setCookies);
      if (setCookies.any((line) => line.startsWith('cf_clearance=')) &&
          response.statusCode == 200) {
        final saved =
            setCookies.map((line) => Cookie.fromSetCookieValue(line)).toList();
        final ua = response.requestOptions.headers.entries
            .where((e) => e.key.toLowerCase() == 'user-agent')
            .map((e) => e.value.toString())
            .firstOrNull;
        savePersistedCloudflareSession(
                Uri.parse(response.requestOptions.uri.origin), saved, ua)
            .catchError((Object _) {});
      }
    }
    handler.next(response);
  }

  bool _isCurrent(RequestOptions options) {
    final guard = options.extra[responseGuardKey];
    return guard is! bool Function() || guard();
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}

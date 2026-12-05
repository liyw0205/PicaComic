import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';

import '../cookie_jar.dart';

typedef _CookieRecord = (String, String, String, String, int?, bool, bool);

class EhCookieSessionChanged implements Exception {
  const EhCookieSessionChanged();
}

class EhCookieSnapshot {
  EhCookieSnapshot._(this._owner, this.site, this._records,
      this._responseIsCurrent, List<Cookie> requestCookies)
      : values = Map.unmodifiable({
          for (final name in EhAccountCookies.names)
            name: requestCookies
                    .where((cookie) => cookie.name == name)
                    .lastOrNull
                    ?.value ??
                '',
        }),
        header = requestCookies
            .map((cookie) => '${cookie.name}=${cookie.value}')
            .join('; ');

  final EhAccountCookies _owner;
  final Set<_CookieRecord> _records;
  final bool Function() _responseIsCurrent;
  final Uri site;
  final Map<String, String> values;
  final String header;

  bool get hasIdentity =>
      values['ipb_member_id']!.isNotEmpty &&
      values['ipb_pass_hash']!.isNotEmpty;
}

class EhAccountCookies {
  EhAccountCookies({
    required this.cookieJar,
    required Uri Function() site,
    bool Function()? isCurrent,
    void Function(EhCookieSnapshot)? onCommitted,
  })  : _site = site,
        _isCurrent = isCurrent ?? (() => true),
        _onCommitted = onCommitted;

  static const names = ['ipb_member_id', 'ipb_pass_hash', 'igneous'];
  static const domains = {
    'e-hentai.org',
    '.e-hentai.org',
    'exhentai.org',
    '.exhentai.org',
  };

  static bool isValidIgneous(String value) {
    final trimmed = value.trim();
    return trimmed.length <= 4096 &&
        !RegExp(r'[\x00-\x20\x7f-\uffff;,"\\]').hasMatch(trimmed);
  }

  final CookieJarSql cookieJar;
  final Uri Function() _site;
  final bool Function() _isCurrent;
  final void Function(EhCookieSnapshot)? _onCommitted;

  Set<_CookieRecord> _records(Iterable<Cookie> cookies) => {
        for (final cookie in cookies)
          if (names.contains(cookie.name) && cookie.path == '/')
            (
              cookie.name,
              cookie.domain!,
              cookie.path!,
              cookie.value,
              cookie.expires?.millisecondsSinceEpoch,
              cookie.secure,
              cookie.httpOnly,
            ),
      };

  EhCookieSnapshot read() {
    if (!_isCurrent()) throw const EhCookieSessionChanged();
    final site = _site().replace(path: '/', query: '', fragment: '');
    if (site.scheme != 'https' ||
        !const {'e-hentai.org', 'exhentai.org'}.contains(site.host)) {
      throw ArgumentError('An EH HTTPS site is required');
    }
    final requestCookies = cookieJar.loadForRequest(site);
    final ehGuard = cookieJar.responseCookieGuard(Uri.https('e-hentai.org'));
    final exGuard = cookieJar.responseCookieGuard(Uri.https('exhentai.org'));
    return EhCookieSnapshot._(
        this,
        site,
        _records(cookieJar.loadCookiesForDomains(domains)),
        () => ehGuard() && exGuard(),
        requestCookies);
  }

  bool isCurrent(EhCookieSnapshot snapshot) {
    if (!identical(snapshot._owner, this) ||
        !_isCurrent() ||
        !snapshot._responseIsCurrent()) {
      return false;
    }
    final current = read();
    return current.site == snapshot.site &&
        setEquals(current._records, snapshot._records);
  }

  Future<EhCookieSnapshot> saveIgneous(EhCookieSnapshot expected, String value,
      {bool Function()? canCommit}) {
    final nextValue = value.trim();
    return DataMaintenance.run(() {
      if ((canCommit != null && !canCommit()) ||
          !isCurrent(expected) ||
          !expected.hasIdentity) {
        throw const EhCookieSessionChanged();
      }
      if (!isValidIgneous(nextValue)) {
        throw const FormatException('Invalid cookie value');
      }

      final stored = cookieJar.loadCookiesForDomains(domains);
      final pending = <Cookie>[];
      final updatedHosts = <String>{};
      final now = DateTime.now();
      for (final cookie in stored) {
        if (cookie.name != 'igneous' || cookie.path != '/') {
          pending.add(cookie);
          continue;
        }
        if (cookie.expires?.isBefore(now) == true) {
          continue;
        }
        updatedHosts.add(cookie.domain!.replaceFirst(RegExp(r'^\.'), ''));
        if (nextValue.isNotEmpty) {
          pending.add(Cookie('igneous', nextValue)
            ..domain = cookie.domain
            ..path = cookie.path
            ..expires = cookie.expires
            ..secure = cookie.secure
            ..httpOnly = cookie.httpOnly);
        }
      }
      if (nextValue.isNotEmpty) {
        for (final host in ['e-hentai.org', 'exhentai.org']) {
          if (updatedHosts.contains(host)) continue;
          pending.add(Cookie('igneous', nextValue)
            ..domain = '.$host'
            ..path = '/'
            ..secure = true
            ..httpOnly = true);
        }
      }

      // Keep both sites and unrelated cookie attributes in one transaction.
      cookieJar.replaceCookiesForDomains(domains, pending);
      final saved = read();
      _onCommitted?.call(saved);
      return saved;
    }, operationName: 'EH cookie edit');
  }
}

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';

class HtAccountSession {
  HtAccountSession({
    required this.source,
    required this.cookieJar,
    required this.site,
    bool Function()? isCurrent,
  }) : _isCurrent = isCurrent ?? (() => true) {
    if (!const {'http', 'https'}.contains(site.scheme) || site.host.isEmpty) {
      throw ArgumentError('An HTTP site is required');
    }
  }

  final ComicSource source;
  final CookieJarSql cookieJar;
  final Uri site;
  final bool Function() _isCurrent;
  int _attemptGeneration = 0;
  HtLoginAttempt? _draftOwner;

  static int _cookieGeneration = 0;
  static int _publishing = 0;
  static Future<void> _commitTail = Future<void>.value();

  static bool Function() cookieResponseGuard() {
    final generation = _cookieGeneration;
    final source = ComicSource.find('htmanga');
    return () =>
        generation == _cookieGeneration &&
        _publishing == 0 &&
        identical(ComicSource.find('htmanga'), source);
  }

  Set<String> get domains {
    final host = site.host.toLowerCase();
    if (host == 'wnacg.com' || host == 'www.wnacg.com') {
      return const {
        'wnacg.com',
        '.wnacg.com',
        'www.wnacg.com',
        '.www.wnacg.com',
      };
    }
    return {host, '.$host'};
  }

  HtLoginAttempt begin() => HtLoginAttempt._(
        this,
        ++_attemptGeneration,
        source.data,
      );

  void invalidate() {
    _attemptGeneration++;
    _cookieGeneration++;
  }

  void logout() {
    invalidate();
    _draftOwner = null;
    source.data['account'] = null;
    source.data['name'] = null;
    cookieJar.replaceCookiesForDomains(domains, const []);
  }

  List<Cookie> scopedCookies(Iterable<Cookie> cookies) {
    final result = <(String, String, String), Cookie>{};
    final now = DateTime.now();
    for (final cookie in cookies) {
      final domain = (cookie.domain ?? site.host).trim().toLowerCase();
      if (!domains.contains(domain)) continue;
      final path = cookie.path;
      final expiry = cookie.maxAge == null
          ? cookie.expires
          : now.add(Duration(seconds: cookie.maxAge!));
      if (expiry != null && !expiry.isAfter(now)) continue;
      final copy = Cookie(cookie.name, cookie.value)
        ..domain = domain
        ..path = path == null || !path.startsWith('/') ? '/' : path
        ..expires = expiry
        ..secure = cookie.secure
        ..httpOnly = cookie.httpOnly;
      result[(copy.name, domain, copy.path!)] = copy;
    }
    return result.values.toList(growable: false);
  }

  Future<Res<bool>> commit(HtLoginAttempt attempt, Iterable<Cookie> cookies,
      {required Object account, required String name}) {
    final pending = scopedCookies(cookies);
    final operation = _commitTail.then<Res<bool>>((_) async {
      if (!attempt.isCurrent || pending.isEmpty) {
        return const Res.error('登录已取消');
      }
      final data = source.data;
      final previous = {
        for (final key in const ['account', 'name'])
          if (data.containsKey(key)) key: data[key],
      };
      _draftOwner = attempt;
      _publishing++;
      _cookieGeneration++;
      final resumeCookies = cookieJar.pauseResponseCookiesForDomains(domains);
      data['account'] = account;
      data['name'] = name;
      var committed = false;
      try {
        await source.saveData();
        if (!attempt.isCurrent) return const Res.error('登录已取消');
        cookieJar.replaceCookiesForDomains(domains, pending);
        committed = true;
        return const Res(true);
      } catch (error) {
        LogManager.addLog(LogLevel.warning, 'HT login',
            'Account save failed: ${error.runtimeType}');
        return const Res.error('保存失败');
      } finally {
        if (!committed) {
          if (identical(_draftOwner, attempt) && identical(source.data, data)) {
            for (final key in const ['account', 'name']) {
              if (previous.containsKey(key)) {
                data[key] = previous[key];
              } else {
                data.remove(key);
              }
            }
          }
          // Queue a corrected snapshot after any saves made during the draft.
          final currentSource = ComicSource.find(source.key);
          try {
            await (currentSource ?? source).saveData();
          } catch (error) {
            LogManager.addLog(LogLevel.error, 'HT login',
                'Account restore failed: ${error.runtimeType}');
          }
        }
        if (identical(_draftOwner, attempt)) _draftOwner = null;
        resumeCookies();
        _publishing--;
      }
    });
    _commitTail = operation.then<void>((_) {}, onError: (_, __) {});
    return operation;
  }
}

class HtLoginAttempt {
  HtLoginAttempt._(this.session, this._generation, this._data);

  final HtAccountSession session;
  final int _generation;
  final Map<String, dynamic> _data;
  final CancelToken cancelToken = CancelToken();

  bool get isCurrent =>
      !cancelToken.isCancelled &&
      session._attemptGeneration == _generation &&
      session._isCurrent() &&
      identical(session.source.data, _data);

  void cancel() => cancelToken.cancel('HT login closed');
}

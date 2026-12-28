import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as web;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/res.dart';

const _cfCookieNames = {'cf_clearance', '__cf_bm', '_cfuvid'};

const _knownSourceHosts = <String, List<String>>{
  'hanime': ['hanime1.me'],
  'iwara': ['iwara.tv'],
  'nhentai': ['nhentai.net'],
  'ehentai': ['e-hentai.org', 'exhentai.org'],
  'jm': [
    '18comic.vip',
    '18comic.me',
    'jmcomic.me',
    '18comic.org',
    'jmcomicgo.org'
  ],
  'jable': ['jable.tv'],
  'missav': ['missav.ai'],
  'rule34video': ['rule34video.com'],
  'picacg': ['picacomic.com', 'picacg.com'],
};

class McpCookieRecord {
  const McpCookieRecord({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.expiresDate,
    this.isSecure = true,
    this.isHttpOnly = false,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final int? expiresDate;
  final bool isSecure;
  final bool isHttpOnly;

  String get bareDomain =>
      domain.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');

  String get identityKey =>
      '$name|${domain.toLowerCase()}|${path.isEmpty ? '/' : path}';

  bool get isCloudflare => _cfCookieNames.contains(name);

  bool isExpired([DateTime? now]) {
    final expires = expiresDate;
    if (expires == null || expires <= 0) return false;
    return expires <= (now ?? DateTime.now()).millisecondsSinceEpoch;
  }
}

bool cookieDomainMatchesSuffix(String cookieDomain, String suffix) {
  final bare =
      cookieDomain.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  final s = suffix.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  if (s.isEmpty || bare.isEmpty) return false;
  return bare == s || bare.endsWith('.$s');
}

Set<String> mcpSourceHostSuffixes(ComicSource source) {
  final result = <String>{...?_knownSourceHosts[source.key]};
  void addUrl(String? raw) {
    if (raw == null || raw.isEmpty) return;
    final host = Uri.tryParse(raw)?.host.toLowerCase();
    if (host == null || host.isEmpty) return;
    result.add(host.startsWith('www.') ? host.substring(4) : host);
  }

  addUrl(source.account?.loginWebsite);
  addUrl(source.account?.registerWebsite);
  final dataDomain = source.data['domain'];
  if (dataDomain is String && dataDomain.contains('.')) {
    addUrl(dataDomain.startsWith('http') ? dataDomain : 'https://$dataDomain');
  }
  return result;
}

abstract class McpCookieStore {
  Future<List<McpCookieRecord>> readAllNativeCookies();

  Future<List<McpCookieRecord>> readJarCookies(List<String> suffixes);

  Future<void> clearAllWebViewData();

  Future<void> writeCookies(List<McpCookieRecord> cookies);

  Future<void> removeCookies(List<McpCookieRecord> cookies);
}

class NativeMcpCookieStore implements McpCookieStore {
  const NativeMcpCookieStore();

  static const _timeout = Duration(seconds: 5);

  @override
  Future<List<McpCookieRecord>> readAllNativeCookies() async {
    try {
      final cookies =
          await web.CookieManager.instance().getAllCookies().timeout(_timeout);
      return [
        for (final c in cookies)
          if (c.name.isNotEmpty && (c.domain ?? '').isNotEmpty)
            McpCookieRecord(
              name: c.name,
              value: c.value?.toString() ?? '',
              domain: c.domain!,
              path: (c.path ?? '/').isEmpty ? '/' : (c.path ?? '/'),
              expiresDate: c.isSessionOnly == true ? null : c.expiresDate,
              isSecure: c.isSecure ?? true,
              isHttpOnly: c.isHttpOnly ?? false,
            )
      ];
    } catch (error) {
      Log.warning('MCP', 'Read native cookies failed: $error');
      return const [];
    }
  }

  @override
  Future<List<McpCookieRecord>> readJarCookies(List<String> suffixes) async {
    final jar = SingleInstanceCookieJar.instance;
    if (jar == null || suffixes.isEmpty) return const [];
    try {
      final domains = <String>{
        for (final s in suffixes) ...[s, '.$s']
      };
      final cookies = jar.loadCookiesForDomains(domains);
      return [
        for (final io.Cookie c in cookies)
          if ((c.domain ?? '').isNotEmpty)
            McpCookieRecord(
              name: c.name,
              value: c.value,
              domain: c.domain!,
              path: c.path ?? '/',
              expiresDate: c.expires?.millisecondsSinceEpoch,
              isSecure: c.secure,
              isHttpOnly: c.httpOnly,
            )
      ];
    } catch (error) {
      Log.warning('MCP', 'Read jar cookies failed: $error');
      return const [];
    }
  }

  @override
  Future<void> clearAllWebViewData() async {
    final manager = web.CookieManager.instance();
    await manager.deleteAllCookies().timeout(_timeout);
    try {
      await web.WebStorageManager.instance().deleteAllData().timeout(_timeout);
    } catch (error) {
      Log.warning('MCP', 'Web storage cleanup failed: $error');
    }
    try {
      await web.InAppWebViewController.clearAllCache().timeout(_timeout);
    } catch (error) {
      Log.warning('MCP', 'Web cache cleanup failed: $error');
    }
    await _flush(manager);
  }

  @override
  Future<void> writeCookies(List<McpCookieRecord> cookies) async {
    final manager = web.CookieManager.instance();
    final eligible = cookies
        .where((c) => !c.isExpired() && c.value.isNotEmpty)
        .toList(growable: false);
    for (var i = 0; i < eligible.length; i += 6) {
      await Future.wait([
        for (final c in eligible.skip(i).take(6))
          manager
              .setCookie(
                url: web.WebUri(
                    'https://${c.bareDomain}${c.path.startsWith('/') ? c.path : '/'}'),
                name: c.name,
                value: c.value,
                path: c.path.startsWith('/') ? c.path : '/',
                domain: c.domain.startsWith('.') ? c.domain : c.bareDomain,
                expiresDate: c.expiresDate,
                isSecure: c.isSecure,
                isHttpOnly: c.isHttpOnly,
              )
              .timeout(_timeout),
      ]);
    }
    await _flush(manager);
  }

  @override
  Future<void> removeCookies(List<McpCookieRecord> cookies) async {
    final manager = web.CookieManager.instance();
    final eligible = cookies.where((c) => !c.isCloudflare).toList();
    for (var i = 0; i < eligible.length; i += 6) {
      await Future.wait([
        for (final c in eligible.skip(i).take(6))
          () async {
            final path = c.path.startsWith('/') ? c.path : '/';
            try {
              await manager
                  .deleteCookie(
                    url: web.WebUri('https://${c.bareDomain}$path'),
                    name: c.name,
                    path: path,
                    domain: c.domain.startsWith('.') ? c.domain : c.bareDomain,
                  )
                  .timeout(const Duration(seconds: 3));
            } catch (_) {}
          }(),
      ]);
    }
    await _flush(manager);
  }

  static Future<void> _flush(web.CookieManager manager) async {
    if (const {TargetPlatform.android, TargetPlatform.iOS}
        .contains(defaultTargetPlatform)) {
      try {
        await manager.flush().timeout(_timeout);
      } catch (_) {}
    }
  }
}

/// Owns the MCP debug WebView's logged-in state.
///
/// At MCP startup it snapshots cookies for sources currently logged in on the
/// accounts page, then wipes WebView cookies/storage so exploration starts
/// logged-out. Dio's CookieJar and sources' account flags stay intact so main
/// App API sessions are not logged out. Per-source switches restore or remove
/// only that source's cookies.
class McpSiteCookieController extends ChangeNotifier {
  McpSiteCookieController({McpCookieStore? store})
      : _store = store ?? const NativeMcpCookieStore();

  static final McpSiteCookieController shared =
      McpSiteCookieController._shared();
  static McpSiteCookieController? _instanceOverride;

  McpSiteCookieController._shared() : _store = const NativeMcpCookieStore();

  static McpSiteCookieController get instance => _instanceOverride ?? shared;

  @visibleForTesting
  static void setInstanceForTest(McpSiteCookieController? value) =>
      _instanceOverride = value;

  final McpCookieStore _store;
  final sessionEpoch = ValueNotifier<int>(0);
  final _snapshots = <String, List<McpCookieRecord>>{};
  final _enabled = <String>{};
  Future<void> _ready = Future<void>.value();

  /// Completes after the current startup snapshot and WebView cleanup finish.
  Future<void> get ready => _ready;

  Set<String> get enabledSources => Set.unmodifiable(_enabled);

  bool isEnabled(String sourceKey) => _enabled.contains(sourceKey);

  List<ComicSource> loggedInAccountSources() => [
        for (final source in ComicSource.sources)
          if (source.account != null && source.isLogin) source
      ];

  bool _matchesSuffixes(String domain, Set<String> suffixes) =>
      suffixes.any((s) => cookieDomainMatchesSuffix(domain, s));

  Future<List<McpCookieRecord>> _collectRecords(Set<String> suffixes) async {
    final native = await _store.readAllNativeCookies();
    final jar = await _store.readJarCookies(suffixes.toList());
    final merged = <String, McpCookieRecord>{};
    for (final c in native) {
      if (_matchesSuffixes(c.domain, suffixes)) {
        merged.putIfAbsent(c.identityKey, () => c);
      }
    }
    for (final c in jar) {
      if (_matchesSuffixes(c.domain, suffixes)) {
        merged.putIfAbsent(c.identityKey, () => c);
      }
    }
    return merged.values.toList();
  }

  Future<void> resetForMcpStart() {
    return _ready =
        _ready.then((_) => _resetForMcpStart()).catchError((Object error) {
      Log.warning('MCP', 'Reset WebView data on start failed: $error');
    });
  }

  Future<void> _resetForMcpStart() async {
    final sources = loggedInAccountSources();
    final allSuffixes = <String>{
      for (final s in sources) ...mcpSourceHostSuffixes(s)
    };
    final native = await _store.readAllNativeCookies();
    final jar = await _store.readJarCookies(allSuffixes.toList());
    final all = <String, McpCookieRecord>{};
    for (final c in [...native, ...jar]) {
      all.putIfAbsent(c.identityKey, () => c);
    }
    _snapshots.clear();
    for (final source in sources) {
      final suffixes = mcpSourceHostSuffixes(source);
      _snapshots[source.key] = all.values
          .where((c) => _matchesSuffixes(c.domain, suffixes))
          .toList(growable: false);
    }
    _enabled.clear();
    try {
      await _store.clearAllWebViewData();
    } catch (error) {
      Log.warning('MCP', 'Clear WebView data failed: $error');
    }
    sessionEpoch.value++;
    notifyListeners();
  }

  Future<Res<bool>> setSourceEnabled(ComicSource source, bool enabled) async {
    await ready;
    final suffixes = mcpSourceHostSuffixes(source);
    if (enabled) {
      final snapshot =
          _snapshots[source.key] ??= await _collectRecords(suffixes);
      final records = snapshot.where((c) => !c.isExpired()).toList();
      if (records.isEmpty) {
        return const Res.error('未找到该站点的登录 Cookie，请确认它仍处于登录状态');
      }
      try {
        await _store.writeCookies(records);
      } catch (error) {
        Log.warning('MCP', 'Restore cookies failed: $error');
        return const Res.error('写入登录 Cookie 失败，请重试');
      }
      _enabled.add(source.key);
      notifyListeners();
      return const Res(true);
    }

    try {
      final current = await _store.readAllNativeCookies();
      final toRemove = current
          .where((c) => !c.isCloudflare && _matchesSuffixes(c.domain, suffixes))
          .toList(growable: false);
      await _store.removeCookies(toRemove);
    } catch (error) {
      Log.warning('MCP', 'Remove cookies failed: $error');
      return const Res.error('清除登录 Cookie 失败，请重试');
    }
    _enabled.remove(source.key);
    notifyListeners();
    return const Res(true);
  }

  Future<List<String>> applyForUrl(String url, bool useLoggedInData) async {
    await ready;
    final uri = Uri.tryParse(url.trim());
    final host = uri?.host.toLowerCase() ?? '';
    if (host.isEmpty) return const [];
    final applied = <String>[];
    for (final source in loggedInAccountSources()) {
      final suffixes = mcpSourceHostSuffixes(source);
      final matches = suffixes.any((s) => host == s || host.endsWith('.$s'));
      if (!matches) continue;
      final result = await setSourceEnabled(source, useLoggedInData);
      if (!result.error) applied.add(source.key);
    }
    return applied;
  }
}

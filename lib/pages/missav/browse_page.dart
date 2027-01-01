import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_error_message.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/browser_bridge.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/favorite_cache.dart';
import 'package:pica_comic/network/missav/catalog_cache.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/network/missav/list_filter.dart';
import 'package:pica_comic/network/missav/playback_store.dart';
import 'package:pica_comic/network/missav/web_session.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:share_plus/share_plus.dart';

import 'package:pica_comic/base.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/foundation/app.dart';

import 'account.dart';
import 'tile.dart';
import 'video_page.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';

class MissAvBrowsePage extends StatefulWidget {
  const MissAvBrowsePage(
      {this.path = MissAvNetwork.homePath,
      this.title = 'MissAV',
      this.rendered = false,
      this.network,
      super.key});
  final String path;
  final String title;
  final bool rendered;
  final MissAvNetwork? network;
  @override
  State<MissAvBrowsePage> createState() => _MissAvBrowsePageState();
}

class _MissAvBrowsePageState extends State<MissAvBrowsePage> {
  late MissAvNetwork _network = widget.network ?? MissAvNetwork();
  late String _path = _network.sitePath(widget.path);
  String _sort = '', _filter = '';
  List<MissAvLink> _navigation = [];
  int _refreshTick = 0;
  SimpleController? _simpleRefresh;
  bool get _home => MissAvSite.routeKey(_path).isEmpty;
  bool get _homeNavigation => MissAvSite.routeKey(widget.path).isEmpty;
  bool get _favorites => MissAvSite.routeKey(_path) == 'saved';

  @override
  void initState() {
    super.initState();
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    if (_homeNavigation && widget.path == MissAvNetwork.homePath) {
      _simpleRefresh =
          StateController.putSimpleController(() {}, 'MissAV', refresh: () {
        if (mounted) setState(() => _refreshTick++);
      });
    }
  }

  void _sessionChanged() {
    if (mounted && _network.canRenewSession)
      setState(() => _network = _network.renewedSession());
  }

  @override
  void dispose() {
    _simpleRefresh?.dispose();
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          bottom: false,
          child: MissAvBrowseBody(
            key: ValueKey((_path, _sort, _filter, _refreshTick)),
            network: _network,
            path: _path,
            rendered: _homeNavigation || widget.rendered,
            query: {
              if (_sort.isNotEmpty) 'sort': _sort,
              if (_filter.isNotEmpty) 'filters': _filter
            },
            onNavigation: (links) {
              if (mounted && links.isNotEmpty)
                setState(() => _navigation = links);
            },
            navigationMenu: _homeNavigation ? _buildNavigation() : null,
            header: !_homeNavigation
                ? SliverToBoxAdapter(
                    child: VideoSourceHeader(
                        title: widget.title,
                        showTitle: false,
                        controls: !_home && !widget.rendered && !_favorites
                            ? VideoSourceFilterWrap(children: [
                                VideoSourceFilterButton<String>(
                                    key: const Key('missav-sort'),
                                    label: '排序',
                                    icon: Icons.sort,
                                    value: _sort,
                                    options: {
                                      '': '默认排序',
                                      ...MissAvNetwork.sortOptions,
                                    },
                                    onSelected: (value) =>
                                        setState(() => _sort = value)),
                                VideoSourceFilterButton<String>(
                                    key: const Key('missav-site-filter'),
                                    label: '筛选',
                                    icon: Icons.filter_alt_outlined,
                                    value: _filter,
                                    options: {
                                      '': '全部',
                                      ...MissAvNetwork.filterOptions,
                                    },
                                    onSelected: (value) =>
                                        setState(() => _filter = value)),
                              ])
                            : null))
                : null,
          ),
        ),
      );

  Widget _buildNavigation() {
    final links = [
      MissAvLink('主页', _network.sitePath(MissAvNetwork.homePath)),
      for (final section in MissAvSite.sections.entries)
        _navigation.where((link) => link.kind == section.key).firstOrNull ??
            MissAvLink(section.value, _network.sitePath('/cn/${section.key}'),
                kind: section.key),
    ];
    return SourceQuickSelectBar<String>(
        menuKey: const Key('missav-navigation-menu'),
        icon: Icons.expand_more,
        options: {
          for (final link in links) MissAvSite.routeKey(link.url): link.name
        },
        selected: MissAvSite.routeKey(_path),
        maxInline: 3,
        padding: EdgeInsets.zero,
        onSelected: (route) => setState(() {
              _path = links
                  .firstWhere((link) => MissAvSite.routeKey(link.url) == route)
                  .url;
              _sort = _filter = '';
            }));
  }
}

class MissAvBrowseBody extends StatefulWidget {
  const MissAvBrowseBody(
      {required this.path,
      this.rendered = false,
      this.network,
      this.query = const {},
      this.header,
      this.navigationMenu,
      this.onNavigation,
      this.onCloudflareVerified,
      this.asSliver = false,
      this.excludeVideoId,
      this.initialVideos = const [],
      this.fallbackTags = const [],
      this.fallbackListLoader,
      this.onStateChanged,
      super.key});
  final String path;
  final bool rendered;
  final MissAvNetwork? network;
  final Map<String, String> query;
  final Widget? header;
  final Widget? navigationMenu;
  final ValueChanged<List<MissAvLink>>? onNavigation;
  final Future<void> Function()? onCloudflareVerified;
  final bool asSliver;
  final String? excludeVideoId;
  final List<MissAvVideoBrief> initialVideos;
  final List<MissAvLink> fallbackTags;
  @visibleForTesting
  final Future<Res<List<MissAvVideoBrief>>> Function(String path, int page)?
      fallbackListLoader;

  /// Reports (visible result count, current error, loading) to outer hosts such
  /// as aggregated search tabs.
  final void Function(int count, String? error, bool loading)? onStateChanged;
  @override
  State<MissAvBrowseBody> createState() => _MissAvBrowseBodyState();
}

class _MissAvBrowseBodyState extends State<MissAvBrowseBody> {
  late MissAvNetwork _network = widget.network ?? MissAvNetwork();
  final _videos = <MissAvVideoBrief>[];
  CancelToken? _request;
  InAppWebViewController? _controller;
  Timer? _poll;
  DateTime _started = DateTime.now();
  String? _error, _next, _removingId;
  late String _expectedUrl = _initialUrl;
  int _generation = 0, _page = 0, _stable = 0, _lastCount = -1, _browserKey = 0;
  bool _loading = true,
      _more = false,
      _reading = false,
      _captured = false,
      _loadingMore = false;
  bool _freshFavoriteCache = false;
  final _favoriteSearch = TextEditingController();
  String _favoriteSort = 'site';
  MissAvDurationFilter _durationFilter = MissAvDurationFilter.all;
  MissAvPlaybackFilter _playbackFilter = MissAvPlaybackFilter.all;
  String? _browserUserAgent;
  bool _browserPrepared = false;
  String _lastSnapshot = 'not received';
  MissAvDocumentGate _documentGate = MissAvDocumentGate();
  bool _current(int run) => mounted && run == _generation && _network.available;
  String get _initialUrl {
    final safe = MissAvParser.siteUrl(_network.sitePath(widget.path));
    if (safe == null) return '';
    final uri = Uri.parse(safe);
    final parameters = {...uri.queryParameters, ...widget.query};
    return parameters.isEmpty
        ? uri.toString()
        : uri.replace(queryParameters: parameters).toString();
  }

  bool get _favorites => Uri.parse(_initialUrl).path.endsWith('/saved');

  List<MissAvVideoBrief> get _visibleVideos {
    final query = _favoriteSearch.text.trim().toLowerCase();
    final source = _network.source;
    final playback = source == null ? null : MissAvPlaybackStore(source);
    final values = _videos
        .where((video) =>
            _durationFilter.matches(video) &&
            (_playbackFilter == MissAvPlaybackFilter.all ||
                _playbackFilter.matches(playback?.hasPlayed(video.id) == true)))
        .where((video) =>
            !_favorites ||
            query.isEmpty ||
            video.title.toLowerCase().contains(query) ||
            video.id.toLowerCase().contains(query))
        .toList();
    switch (_favorites ? _favoriteSort : 'site') {
      case 'title_asc':
        values.sort(
            (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      case 'title_desc':
        values.sort(
            (a, b) => b.title.toLowerCase().compareTo(a.title.toLowerCase()));
      case 'id_asc':
        values.sort((a, b) => a.id.compareTo(b.id));
    }
    return values;
  }

  Widget _localFilterBar() => Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(children: [
        if (widget.navigationMenu != null)
          Expanded(child: widget.navigationMenu!)
        else
          const Spacer(),
        PopupMenuButton<MissAvDurationFilter>(
            tooltip: '时长筛选',
            initialValue: _durationFilter,
            onSelected: (value) => setState(() => _durationFilter = value),
            itemBuilder: (_) => [
                  for (final value in MissAvDurationFilter.values)
                    CheckedPopupMenuItem(
                        value: value,
                        checked: _durationFilter == value,
                        child: Text(value.label)),
                ],
            child: _MissAvFilterIconChip(
              icon: Icons.timer_outlined,
              active: _durationFilter != MissAvDurationFilter.all,
            )),
        const SizedBox(width: 6),
        PopupMenuButton<MissAvPlaybackFilter>(
            tooltip: '播放记录筛选',
            initialValue: _playbackFilter,
            onSelected: (value) => setState(() => _playbackFilter = value),
            itemBuilder: (_) => [
                  for (final value in MissAvPlaybackFilter.values)
                    CheckedPopupMenuItem(
                        value: value,
                        checked: _playbackFilter == value,
                        child: Text(value.label)),
                ],
            child: _MissAvFilterIconChip(
              icon: Icons.history_toggle_off_outlined,
              active: _playbackFilter != MissAvPlaybackFilter.all,
            )),
        if (_durationFilter != MissAvDurationFilter.all ||
            _playbackFilter != MissAvPlaybackFilter.all) ...[
          const SizedBox(width: 6),
          IconButton.filledTonal(
              tooltip: '清除本地筛选',
              style: IconButton.styleFrom(
                minimumSize: const Size(34, 34),
                fixedSize: const Size(34, 34),
                padding: EdgeInsets.zero,
              ),
              onPressed: () => setState(() {
                    _durationFilter = MissAvDurationFilter.all;
                    _playbackFilter = MissAvPlaybackFilter.all;
                  }),
              icon: const Icon(Icons.filter_alt_off_outlined, size: 17)),
        ],
      ]));

  @override
  void initState() {
    super.initState();
    _append(widget.initialVideos);
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    HistoryManager.readingChanges.addListener(_historyChanged);
    final source = _network.source;
    if (source != null) {
      unawaited(MissAvPlaybackStore(source)
          .migratePlayedHistory()
          .catchError((Object _) {}));
    }
    final cachedRoute = MissAvParser.siteUrl(_network.sitePath(widget.path));
    final isFavoriteRoute =
        cachedRoute != null && MissAvSite.routeKey(cachedRoute) == 'saved';
    if (isFavoriteRoute && _network.available) {
      final cached = MissAvFavoriteCache(_network.source!).read(_initialUrl);
      if (cached != null) {
        _videos.addAll(cached.videos);
        _more = cached.more && (!widget.rendered || cached.nextUrl != null);
        _next = cached.nextUrl;
        _page = cached.loadedPage;
        _freshFavoriteCache = cached.isFresh;
      }
    }
    if (!widget.rendered &&
        _favorites &&
        _network.source?.account != null &&
        _network.source?.isLogin != true) {
      _loading = false;
      _error = 'Login expired';
    } else if (widget.asSliver && _videos.isNotEmpty) {
      // Show detail-supplied cards immediately and load the full list in our
      // own browser in the background (same path as Explore navigation).
      _loading = true;
      unawaited(_prepareBrowser());
    } else if (_freshFavoriteCache) {
      _loading = false;
    } else if (!widget.rendered) {
      unawaited(_load(reset: true));
    } else if (!_network.available || _initialUrl.isEmpty) {
      _loading = false;
      _error = _network.available ? 'Invalid MissAV URL' : '漫画源已关闭或已变更';
    } else {
      unawaited(_prepareBrowser());
    }
  }

  void _historyChanged() {
    if (mounted && _playbackFilter != MissAvPlaybackFilter.all) setState(() {});
  }

  void _recordSnapshot(Map<String, dynamic> snapshot) {
    _lastSnapshot = 'ready=${snapshot['ready']}; '
        'cards=${snapshot['cards']}; loading=${snapshot['loading']}; '
        'sdkReady=${snapshot['sdkReady']}; host=${snapshot['hasListHost']}; '
        'more=${snapshot['more']}; challenge=${snapshot['challenge']}';
  }

  Future<void> _prepareBrowser() async {
    final run = _generation;
    final userAgent = await _network.browserUserAgent();
    if (!_current(run)) return;
    setState(() {
      _browserUserAgent = userAgent;
      _browserPrepared = true;
    });
  }

  void _sourceChanged() {
    if (_network.available) return;
    _network.browserSessions?.detach(this);
    ++_generation;
    _request?.cancel();
    _poll?.cancel();
    if (mounted)
      setState(() {
        if (_favorites) _videos.clear();
        _error = _network.sessionResetting ? '站点会话正在重置' : '漫画源已关闭或已变更';
        _loading = false;
      });
    unawaited(_stopBrowser());
  }

  Future<void> _stopBrowser() async {
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
    Log.info('MissAV', 'Browser stop: ${Uri.parse(_expectedUrl).path}');
    try {
      await controller.stopLoading().timeout(const Duration(seconds: 2));
      await controller
          .evaluateJavascript(
              source:
                  'window.__picaMissAvRequests?.forEach(c=>c.abort());document.querySelectorAll("video").forEach(v=>v.pause());')
          .timeout(const Duration(seconds: 2));
      await controller
          .loadUrl(urlRequest: URLRequest(url: WebUri('about:blank')))
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // A source change can dispose the platform view before the stop finishes.
    }
  }

  void _sessionChanged() {
    if (!mounted || !_network.canRenewSession) return;
    _network = _network.renewedSession();
    _removingId = null;
    if (_favorites && _network.source?.isLogin != true) {
      setState(() {
        _videos.clear();
        _loading = _more = _browserPrepared = false;
        _error = 'Login expired';
      });
    } else {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _network.browserSessions?.detach(this);
    ++_generation;
    _request?.cancel();
    _poll?.cancel();
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    HistoryManager.readingChanges.removeListener(_historyChanged);
    _favoriteSearch.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    final run = ++_generation;
    _request?.cancel();
    _request = CancelToken();
    final target = reset ? 1 : _page + 1;
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await _network.getList(widget.path, target,
        query: widget.query, cancelToken: _request);
    if (!mounted || run != _generation) return;
    setState(() {
      _loading = false;
      if (result.error) {
        _error = result.errorMessage;
        return;
      }
      if (reset) _videos.clear();
      final added = _append(result.data);
      _page = target;
      _more = added > 0 &&
          target < (result.subData is int ? result.subData as int : target);
    });
    if (_current(run) &&
        !result.error &&
        _favorites &&
        (result.data.isNotEmpty || _network.source?.isLogin == true)) {
      await _persistFavorites();
    }
  }

  int _append(List<MissAvVideoBrief> values) {
    final seen = _videos.map((v) => v.id).toSet();
    final before = _videos.length;
    _videos.addAll(
        values.where((v) => v.id != widget.excludeVideoId && seen.add(v.id)));
    return _videos.length - before;
  }

  void _attach(InAppWebViewController controller, int key) {
    if (key != _browserKey || !_network.available) return;
    _network.browserSessions?.detach(this);
    _controller = controller;
    ++_generation;
    _reading = false;
    _started = DateTime.now();
    _lastCount = -1;
    _stable = 0;
    _captured = false;
    _lastSnapshot = 'not received';
    Log.info('MissAV', 'Browser attached: ${Uri.parse(_expectedUrl).path}');
    _documentGate = MissAvDocumentGate();
    _poll?.cancel();
    _poll = Timer.periodic(
        const Duration(milliseconds: 750), (_) => unawaited(_read()));
  }

  void _fail(String message) {
    _network.browserSessions?.detach(this);
    ++_generation;
    ++_browserKey;
    _poll?.cancel();
    unawaited(_stopBrowser());
    Log.warning('MissAV',
        'Browser failed: ${Uri.parse(_expectedUrl).path}; $message; $_lastSnapshot');
    if (mounted)
      setState(() {
        _browserPrepared = false;
        _loading = false;
        _loadingMore = false;
        _error = message;
      });
  }

  Future<void> _read() async {
    if (_reading || _controller == null || !_loading || !_network.available)
      return;
    final run = _generation, controller = _controller!;
    final elapsed = DateTime.now().difference(_started);
    if (elapsed > const Duration(seconds: 25)) {
      if (_loadingMore && _videos.isNotEmpty) {
        setState(() {
          _loading = false;
          _loadingMore = false;
          _more = false;
        });
      } else {
        _fail('页面数据加载超时');
      }
      return;
    }
    _reading = true;
    try {
      final snapshot = decodeMissAvSnapshot(await controller
          .evaluateJavascript(
              source: widget.asSliver
                  ? missAvReadRecommendations()
                  : missAvBrowseSnapshot)
          .timeout(const Duration(seconds: 3)));
      if (!_current(run) || snapshot == null) return;
      _recordSnapshot(snapshot);
      final document = _documentGate.inspect(snapshot);
      if (document == MissAvDocumentState.pending) return;
      if (snapshot['error'] is String) {
        final error = snapshot['error'] as String;
        _fail(RegExp(r'^HTTP \d{3}$').hasMatch(error)
            ? '站点返回 $error，请稍后重试'
            : '网页加载失败，请重试');
        return;
      }
      if (document == MissAvDocumentState.foreign) {
        _fail('页面跳转到其他站点');
        return;
      }
      if (document == MissAvDocumentState.challenge ||
          snapshot['widget'] == true) {
        // The challenge is rendered inside the page we are already showing;
        // a second floating entry would duplicate the same verification UI.
        CloudflareChallengeCenter.instance
            .setPageOwnedChallenge(_expectedUrl, true);
        _fail(CloudflareException(_expectedUrl).toString());
        return;
      }
      final url = snapshot['url'];
      if (url is! String || snapshot['ready'] == 'loading') return;
      final uri = Uri.tryParse(url);
      if (uri == null) return;
      // The site's own page cleared the challenge (the user verified inside the
      // WebView). Drop the floating edge button for this origin so it does not
      // show up again next to the page that already passed verification.
      CloudflareChallengeCenter.instance.setPageOwnedChallenge(uri.origin, false);
      if (CloudflareChallengeCenter.instance.isBrowserVerified(uri.origin) ==
          false) {
        CloudflareChallengeCenter.instance.suspendForBrowserPage(uri.origin);
      }
      if (uri.path.endsWith('/login')) {
        _fail('Login expired');
        return;
      }
      // Site redirects may change dm or language, never the requested content.
      String route(Uri u) => MissAvSite.routeKey(u.toString());
      final expected = Uri.parse(_expectedUrl);
      if (route(uri) != route(expected) ||
          expected.queryParameters.entries.any((e) =>
              (uri.queryParameters[e.key] ?? (e.key == 'page' ? '1' : null)) !=
              e.value)) return;
      final count = snapshot['cards'] is int ? snapshot['cards'] as int : 0;
      final explicitEmpty = _favorites && snapshot['empty'] == true;
      _stable = count == _lastCount ? _stable + 1 : 0;
      _lastCount = count;
      if (!widget.asSliver &&
          (snapshot['loading'] == true && (_loadingMore || count == 0) ||
              _stable < 2 ||
              elapsed < const Duration(seconds: 4))) return;
      if (_loadingMore && snapshot['loading'] == true) return;
      final values = MissAvParser.videoList(snapshot['html'] as String? ?? '',
          pageUrl: url);
      // While Alpine is still binding `:href`/`x-text`, cards can exist in the
      // DOM but carry duplicate placeholder hrefs. Treat a snapshot whose
      // unique parsed cards are far fewer than its DOM cards as pending so it
      // cannot wipe already-loaded recommendations.
      if (count >= 4 && values.length * 2 < count) {
        if (elapsed < const Duration(seconds: 20)) return;
      }
      if (widget.asSliver &&
          !values.any((v) => v.id != widget.excludeVideoId) &&
          snapshot['empty'] != true) {
        // A failed app bundle cannot populate the placeholder array.
        if (snapshot['bundleFailed'] != true &&
            elapsed < const Duration(seconds: 4)) return;
        if (_videos.isNotEmpty) {
          setState(() {
            _loading = _loadingMore = _more = false;
          });
          return;
        }
        if (await _loadTagFallbackRecommendations(run)) return;
        if (!_current(run)) return;
        _fail('相关推荐暂时不可用，请重试');
        return;
      }
      if (count > 0 && values.isEmpty) {
        if (elapsed < const Duration(seconds: 10)) return;
        if (widget.asSliver && await _loadTagFallbackRecommendations(run)) {
          return;
        }
        if (!_current(run)) return;
        _fail('无法解析影片列表');
        return;
      }
      final ids = _videos.map((v) => v.id).toSet();
      final additions = values.where((v) => !ids.contains(v.id)).length;
      // Do not accept the previous DOM while an SDK next-batch request is pending.
      if (_loadingMore &&
          additions == 0 &&
          snapshot['more'] == true &&
          _next == null) return;
      widget.onNavigation?.call(MissAvParser.navigation(
          snapshot['navigation'] as String? ?? '',
          pageUrl: url));
      if (!widget.asSliver &&
          !_captured &&
          SingleInstanceCookieJar.instance != null) {
        try {
          final authenticated = await readMissAvBrowserAuthentication(
              controller,
              probe: _favorites);
          if (!_current(run)) return;
          final cookies =
              await controller.getHttpCookies(MissAvNetwork.baseUrl);
          if (!_current(run)) return;
          final userAgent =
              await controller.getUA().timeout(const Duration(seconds: 3));
          if (!_current(run)) return;
          if (userAgent?.trim().isNotEmpty == true) {
            final stillAuthenticated = authenticated == true
                ? await readMissAvBrowserAuthentication(controller,
                    probe: _favorites)
                : authenticated;
            if (!_current(run)) return;
            _captured = await MissAvNetwork.publishWebSession(
                source: _network.source!,
                cookies: cookies,
                userAgent: userAgent!,
                authenticated: stillAuthenticated == true,
                preserveAccount: true,
                isCurrent: () => _current(run));
            if (_captured && stillAuthenticated == false) {
              await _network.expireAccount();
            }
            if (_captured && stillAuthenticated == true)
              StateController.findOrNull(tag: 'me_page')?.update();
          }
        } catch (_) {
          if (!_current(run)) return;
          Log.warning('MissAV', 'Browser cookie synchronization failed');
        }
      }
      if (!_current(run)) return;
      if (_favorites && values.isEmpty && !explicitEmpty) {
        if (elapsed > const Duration(seconds: 12)) {
          _fail('MissAV 收藏列表暂时无法读取，请刷新重试');
        }
        return;
      }
      _network.browserSessions?.attach(MissAvBrowserConnection(
          owner: this,
          source: _network.source!,
          isCurrent: () =>
              _current(run) &&
              _error == null &&
              identical(_controller, controller),
          fetch: (request) => fetchMissAvInBrowser(controller, request),
          invalidate: _stopBrowser));
      // Keep already-known valid recommendations when a background browser
      // pass returns fewer cards (e.g. recommendation SDK still fetching).
      final keepExisting = widget.asSliver &&
          !_loadingMore &&
          values.length < _visibleVideos.length &&
          _videos.isNotEmpty;
      setState(() {
        if (!_loadingMore && !keepExisting) _videos.clear();
        _append(values);
        if (keepExisting) {
          Log.info('MissAV',
              'Browser recommendation kept ${widget.path}: existing=${_videos.length}, incoming=${values.length}');
          _loading = false;
          _loadingMore = false;
          _error = null;
          return;
        }
        _loading = false;
        _loadingMore = false;
        _error = null;
        _next = MissAvParser.siteUrl(snapshot['next'] as String?, base: url);
        _more = !explicitEmpty && (snapshot['more'] == true || _next != null);
      });
      if (_favorites &&
          (values.isNotEmpty ||
              await controller.evaluateJavascript(
                      source: missAvAuthenticated) ==
                  true) &&
          _current(run)) {
        await _persistFavorites();
      }
      Log.info('MissAV', 'Browser list ready: ${uri.path}; cards=$count');
    } catch (_) {
      if (_current(run) &&
          DateTime.now().difference(_started) > const Duration(seconds: 25))
        _fail('网页数据读取失败');
    } finally {
      if (run == _generation) _reading = false;
    }
  }

  bool _loadingTagFallback = false;

  Future<bool> _loadTagFallbackRecommendations(int run) async {
    if (_loadingTagFallback) return true;
    _loadingTagFallback = true;
    try {
      final excludeId = widget.excludeVideoId;
      final tags = widget.fallbackTags;
      final candidates = <MissAvLink>[
        ...tags.take(2),
        // Last-resort related-style list from site feeds when tags fail.
        const MissAvLink('最新发布', '/cn/new'),
      ];
      for (final tag in candidates) {
        if (!_current(run)) return false;
        final Res<List<MissAvVideoBrief>> res;
        try {
          final loader = widget.fallbackListLoader;
          res = await (loader == null
                  ? _network.getList(tag.url, 1, cancelToken: _request)
                  : loader(tag.url, 1))
              .timeout(const Duration(seconds: 4));
        } catch (_) {
          continue;
        }
        if (!_current(run)) return false;
        if (res.error || res.data.isEmpty) continue;
        final values = [
          for (final item in res.data)
            if (item.id != excludeId) item
        ].take(24).toList();
        if (values.isEmpty) continue;
        _poll?.cancel();
        _network.browserSessions?.detach(this);
        ++_browserKey;
        setState(() {
          _videos
            ..clear()
            ..addAll(values);
          _loading = false;
          _loadingMore = false;
          _error = null;
          _more = false;
          _browserPrepared = false;
        });
        Log.info(
            'MissAV', 'Recommendations fallback loaded from tag ${tag.name}');
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      _loadingTagFallback = false;
    }
  }

  Future<void> _nextPage() async {
    if (_loading || !_more || _removingId != null || !_network.available)
      return;
    if (!widget.rendered) {
      await _load();
      return;
    }
    final controller = _controller;
    if (controller == null) {
      if (_next == null) return;
      setState(() {
        _expectedUrl = _next!;
        _loading = _loadingMore = true;
        _error = null;
      });
      await _prepareBrowser();
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _loadingMore = true;
    });
    _started = DateTime.now();
    _stable = 0;
    _lastCount = -1;
    final run = _generation;
    try {
      if (_next != null) {
        _expectedUrl = _next!;
        Log.info('MissAV',
            'Browser next-page navigation: ${Uri.parse(_next!).path}');
        await controller.loadUrl(urlRequest: URLRequest(url: WebUri(_next!)));
      } else if (await controller.evaluateJavascript(
                  source: missAvBrowseMore) !=
              true &&
          _current(run)) {
        setState(() {
          _loading = false;
          _loadingMore = false;
          _more = false;
        });
      }
    } catch (_) {
      if (_current(run)) _fail('下一页加载失败');
    }
  }

  Future<void> _refresh() async {
    if (_removingId != null) return;
    if (_loading && _browserPrepared) return;
    await stopMissAvPreview();
    if (!mounted) return;
    _network.browserSessions?.detach(this);
    if (!widget.rendered) {
      await _load(reset: true);
      return;
    }
    if (!_network.available) return;
    if (_initialUrl.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'Invalid MissAV URL';
      });
      return;
    }
    ++_generation;
    _poll?.cancel();
    Log.info(
        'MissAV', 'Browser refresh requested: ${Uri.parse(_initialUrl).path}');
    setState(() {
      _controller = null;
      _reading = false;
      ++_browserKey;
      _loading = true;
      _loadingMore = false;
      _error = null;
      _expectedUrl = _initialUrl;
      _browserPrepared = false;
    });
    await _prepareBrowser();
  }

  Future<void> _persistFavorites() async {
    if (!_network.available) return;
    try {
      await MissAvFavoriteCache(_network.source!).write(_initialUrl, _videos,
          loadedPage: _page, more: _more, nextUrl: _next);
    } catch (_) {
      Log.warning('MissAV', 'Favorite snapshot could not be persisted');
    }
  }

  Future<void> _exportFavorites(String format) async {
    final videos = _visibleVideos;
    if (videos.isEmpty) return;
    final content = format == 'json'
        ? const JsonEncoder.withIndent('  ').convert([
            for (final video in videos)
              {
                'id': video.id,
                'title': video.title,
                'url': video.url,
                'cover': video.cover,
                'duration': video.duration,
              }
          ])
        : videos.map((video) => video.url).join('\n');
    try {
      await Share.share(content, subject: 'MissAV 已加载收藏 (${videos.length})');
    } catch (_) {
      if (mounted) showToast(message: '导出失败');
    }
  }

  Future<void> _removeFavorite(MissAvVideoBrief video) async {
    if (_removingId != null || !_network.available) return;
    final run = _generation;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('取消收藏'),
                content: Text(video.title),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('取消')),
                  FilledButton.icon(
                      onPressed: () => Navigator.of(context).pop(true),
                      icon: const Icon(Icons.bookmark_remove_outlined),
                      label: const Text('取消收藏')),
                ]));
    if (confirmed != true || !_current(run) || _removingId != null) return;
    setState(() {
      _removingId = video.id;
      _error = null;
    });
    final result = await _network.mutateFavorite(video.url, false);
    if (!_current(run)) return;
    setState(() {
      _removingId = null;
      if (result.error) {
        _error = result.errorMessage;
      } else {
        _videos.removeWhere((value) => value.id == video.id);
      }
    });
    if (!result.error && _current(run)) await _persistFavorites();
  }

  void _retry() =>
      unawaited(widget.rendered ? _refresh() : _load(reset: _videos.isEmpty));

  Future<void> _login() async {
    await loginMissAv(context, _network);
    if (mounted && _network.available) await _refresh();
  }

  Future<void> _resetSession() async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('重置站点会话'),
                content: const Text('将退出 MissAV 并清除本站验证状态。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  FilledButton.icon(
                      onPressed: () => Navigator.pop(context, true),
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('重置')),
                ]));
    if (confirmed != true || !mounted || _network.sessionResetting) return;
    try {
      await _network.logout(resetSession: true);
    } catch (_) {
      if (mounted) showToast(message: '会话清理失败，请重试');
    }
  }

  Widget? _browserView() {
    final key = _browserKey;
    if (widget.rendered &&
        _browserPrepared &&
        _network.available &&
        _initialUrl.isNotEmpty) {
      return IgnorePointer(
          child: ExcludeSemantics(
              child: AppWebview(
                  key: ValueKey(key),
                  embedded: true,
                  mainFrameNavigationOnly: true,
                  synchronousNavigationPattern:
                      MissAvParser.browserNavigationPattern(),
                  initialUrl: _expectedUrl,
                  userAgent: _browserUserAgent,
                  onStarted: (c) => _attach(c, key),
                  onLoadStop: (_) {
                    if (key == _browserKey) unawaited(_read());
                  },
                  onNavigation: (url) =>
                      url != 'about:blank' &&
                      MissAvParser.siteUrl(url) == null)));
    }
    return null;
  }

  Widget _recommendations(BuildContext context, Widget? browser) =>
      SliverMainAxisGroup(slivers: [
        if (browser != null)
          SliverToBoxAdapter(
              child: IgnorePointer(
                  child: ExcludeSemantics(
                      child: Opacity(
                          opacity: 0,
                          child:
                              SizedBox(height: 1, width: 1, child: browser))))),
        SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: MissAvGrid(videos: _visibleVideos)),
        SliverToBoxAdapter(
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: _error != null
                    ? SizedBox(
                        height: 180,
                        child: NetworkError(
                            message: sourceFailureMessage(null, _error),
                            retry: _network.available ? _retry : null,
                            withAppbar: false))
                    : _loading && (_videos.isEmpty || _loadingMore)
                        ? const Center(child: Text('加载推荐中'))
                        : _more
                            ? Center(
                                child: IconButton(
                                    key: const Key('missav-load-more'),
                                    tooltip: '加载更多推荐',
                                    onPressed: _nextPage,
                                    icon: const Icon(Icons.expand_more)))
                            : _videos.isEmpty
                                ? const Center(child: Text('暂无推荐'))
                                : const SizedBox())),
      ]);

  int _lastReportedKey = -1;

  int _reportedCount = -1;
  String? _reportedError;
  bool _reportedLoading = false;

  @override
  Widget build(BuildContext context) {
    final visibleVideos = _visibleVideos;
    final reportKey = Object.hash(visibleVideos.length, _error, _loading);
    if (widget.onStateChanged != null && reportKey != _lastReportedKey) {
      _lastReportedKey = reportKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            (visibleVideos.length != _reportedCount ||
                _error != _reportedError ||
                _loading != _reportedLoading)) {
          _reportedCount = visibleVideos.length;
          _reportedError = _error;
          _reportedLoading = _loading;
          widget.onStateChanged
              ?.call(_reportedCount, _reportedError, _reportedLoading);
        }
      });
    }
    final browser = _browserView();
    if (widget.asSliver) return _recommendations(context, browser);
    return VideoBrowseShell<MissAvVideoBrief>(
      adapter: _MissAvShellAdapter(),
      onOpenVideo: (_, __) {},
      asScaffold: false,
      customBody: (context) => Stack(children: [
        // Keep a real viewport and active rendering; Offstage breaks lazy cards.
        if (browser != null) Positioned.fill(child: browser),
        Positioned.fill(
            child: Material(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: LayoutBuilder(builder: (context, constraints) {
                      final columns = videoListColumns();
                      final textScale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      final tileWidth =
                          (constraints.maxWidth - 32 - (columns - 1) * 16) /
                              columns;
                      final tileHeight = tileWidth * 9 / 16 + 72 * textScale;
                      return CustomScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          if (widget.header != null) widget.header!,
                          if (!_favorites)
                            SliverToBoxAdapter(child: _localFilterBar()),
                          if (_favorites)
                            SliverToBoxAdapter(
                                child: Column(children: [
                              Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 4, 8, 4),
                                  child: Row(children: [
                                    Expanded(
                                        child: TextField(
                                            key: const Key(
                                                'missav-favorite-search'),
                                            controller: _favoriteSearch,
                                            onChanged: (_) => setState(() {}),
                                            decoration: const InputDecoration(
                                                isDense: true,
                                                prefixIcon: Icon(Icons.search),
                                                hintText: '搜索已加载收藏',
                                                border: OutlineInputBorder()))),
                                    PopupMenuButton<String>(
                                        tooltip: '收藏排序',
                                        initialValue: _favoriteSort,
                                        onSelected: (value) => setState(
                                            () => _favoriteSort = value),
                                        itemBuilder: (_) => const [
                                              PopupMenuItem(
                                                  value: 'site',
                                                  child: Text('站点顺序')),
                                              PopupMenuItem(
                                                  value: 'title_asc',
                                                  child: Text('标题升序')),
                                              PopupMenuItem(
                                                  value: 'title_desc',
                                                  child: Text('标题降序')),
                                              PopupMenuItem(
                                                  value: 'id_asc',
                                                  child: Text('番号升序')),
                                            ],
                                        icon: const Icon(Icons.sort)),
                                    PopupMenuButton<String>(
                                        tooltip: '收藏操作',
                                        onSelected: (action) {
                                          if (action == 'login') {
                                            unawaited(_login());
                                          } else if (action == 'reset') {
                                            unawaited(_resetSession());
                                          } else {
                                            unawaited(_exportFavorites(action));
                                          }
                                        },
                                        itemBuilder: (_) => const [
                                              PopupMenuItem(
                                                  value: 'links',
                                                  child: Text('导出链接')),
                                              PopupMenuItem(
                                                  value: 'json',
                                                  child: Text('导出 JSON')),
                                              PopupMenuDivider(),
                                              PopupMenuItem(
                                                  value: 'login',
                                                  child: Text('网页登录')),
                                              PopupMenuItem(
                                                  value: 'reset',
                                                  child: Text('重置站点会话')),
                                            ],
                                        icon: const Icon(Icons.more_vert)),
                                  ])),
                            ])),
                          if (_error != null && visibleVideos.isEmpty)
                            SliverToBoxAdapter(
                                child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(children: [
                                      SizedBox(
                                          height: 200,
                                          child: NetworkError(
                                              message: sourceFailureMessage(
                                                  null, _error),
                                              retry: _network.available
                                                  ? _retry
                                                  : null,
                                              withAppbar: false)),
                                      if (describeSourceFailure(null,
                                                  detail: _error)
                                              .action ==
                                          SourceFailureAction.login)
                                        TextButton.icon(
                                            onPressed: _login,
                                            icon: const Icon(Icons.login),
                                            label: const Text('登录')),
                                    ])))
                          else if (_videos.isEmpty && _loading)
                            const SliverToBoxAdapter(
                                child: Padding(
                                    padding: EdgeInsets.all(32),
                                    child: Center(
                                        child: CircularProgressIndicator())))
                          else if (_videos.isEmpty)
                            SliverToBoxAdapter(
                                child: Padding(
                                    padding: const EdgeInsets.all(32),
                                    child: Center(
                                        child: Text(
                                            _favorites ? '暂无收藏' : '没有结果'))))
                          else
                            SliverPadding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              sliver: SliverGrid(
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: columns,
                                        mainAxisExtent: tileHeight,
                                        crossAxisSpacing: 16,
                                        mainAxisSpacing: 12),
                                delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                  final video = visibleVideos[index];
                                  final blocked =
                                      appdata.appSettings.fullyHideBlockedWorks
                                          ? isBlocked(video)
                                          : null;
                                  if (blocked != null) {
                                    return Center(
                                        child: Text('${'屏蔽'.tl}: $blocked'));
                                  }
                                  return MissAvVideoCard(
                                    video: video,
                                    onOpen: () => unawaited(_openCard(video)),
                                    onRemove: _favorites
                                        ? (v) => unawaited(_removeFavorite(v))
                                        : null,
                                    removing: _removingId == video.id,
                                  );
                                },
                                    childCount: visibleVideos.length,
                                    addAutomaticKeepAlives: false),
                              ),
                            ),
                          SliverToBoxAdapter(
                              child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: _loading
                                      ? (_videos.isEmpty
                                          ? const SizedBox.shrink()
                                          : const Center(
                                              child:
                                                  CircularProgressIndicator()))
                                      : Column(children: [
                                          if (_videos.isNotEmpty &&
                                              visibleVideos.isEmpty)
                                            const Padding(
                                                padding:
                                                    EdgeInsets.only(bottom: 8),
                                                child: Text('没有符合筛选的影片')),
                                          if (_more)
                                            Center(
                                                child: IconButton(
                                                    key: const Key(
                                                        'missav-load-more'),
                                                    tooltip: '下一页',
                                                    onPressed: _nextPage,
                                                    icon: const Icon(
                                                        Icons.expand_more)))
                                          else
                                            const SizedBox(height: 24),
                                        ]))),
                        ],
                      );
                    })))),
      ]),
    );
  }

  Future<void> _openCard(MissAvVideoBrief video) async {
    await stopMissAvPreview();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvVideoPage(
            id: video.url,
            cover: video.cover,
            previewUrl: video.previewUrl,
            previewMimeType: video.previewMimeType)));
    if (mounted) setState(() {});
  }
}

class _MissAvShellAdapter extends VideoBrowseAdapter<MissAvVideoBrief> {
  @override
  String get sourceLabel => 'MissAV';
  @override
  String get refreshTag => 'MissAV';
  @override
  bool isAvailable() => true;
  @override
  Listenable? get availabilityChanges => null;
  @override
  String unavailableMessage() => '漫画源已关闭或已变更';
  @override
  Map<String, String> get imageHeaders => missAvImageHeaders;
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Future<Res<List<MissAvVideoBrief>>> load(int page, CancelToken token) async =>
      const Res.error('Use MissAV custom body');
  @override
  bool visible(MissAvVideoBrief item) => true;
  @override
  String identity(MissAvVideoBrief item) => item.id;
  @override
  String? durationLabel(MissAvVideoBrief item) => item.duration;
  @override
  String subtitle(MissAvVideoBrief item) => item.id.toUpperCase();
  @override
  Widget buildTile(
          MissAvVideoBrief item,
          BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      MissAvVideoCard(video: item, onOpen: onOpen ?? () {});
}

class MissAvCategoryPage extends StatefulWidget {
  const MissAvCategoryPage({this.network, super.key});
  final MissAvNetwork? network;
  @override
  State<MissAvCategoryPage> createState() => _MissAvCategoryPageState();
}

class _MissAvCategoryPageState extends State<MissAvCategoryPage> {
  late MissAvNetwork _network = widget.network ?? MissAvNetwork();
  final _links = <MissAvLink>[];
  String _kind = 'genres';
  String? _next, _error;
  bool _loading = true, _failedMore = false;
  int _generation = 0, _page = 0;
  CancelToken? _request;
  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    _showLocal();
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _request?.cancel();
    if (mounted)
      setState(() {
        _loading = false;
        _error = '漫画源已关闭或已变更';
      });
  }

  @override
  void dispose() {
    ++_generation;
    _request?.cancel();
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    if (mounted && _network.canRenewSession)
      setState(() {
        _network = _network.renewedSession();
        _loading = false;
        _error = null;
      });
  }

  List<MissAvLink> _mergeBuiltIns(List<MissAvLink> values) {
    final builtIns = MissAvCatalogCache.builtIn(_kind, _network.language);
    final names = {
      for (final link in builtIns) MissAvSite.routeKey(link.url): link
    };
    final seen = <String>{};
    final links = <MissAvLink>[];
    for (final link in values) {
      final key = MissAvSite.routeKey(link.url);
      if (!seen.add(key)) continue;
      final known = names[key];
      links.add(MissAvLink(link.name, link.url,
          kind: link.kind,
          chineseName: link.chineseName ?? known?.chineseName,
          englishName: link.englishName ?? known?.englishName));
    }
    links.addAll(
        builtIns.where((link) => seen.add(MissAvSite.routeKey(link.url))));
    return links;
  }

  void _showLocal() {
    ++_generation;
    _request?.cancel();
    final cached = _network.source == null
        ? null
        : MissAvCatalogCache(_network.source!)
            .readCollection(_kind, _network.language);
    setState(() {
      _links
        ..clear()
        ..addAll(_mergeBuiltIns(cached?.catalog.links ?? const []));
      _next = cached?.catalog.nextUrl;
      _page = cached?.loadedPage ?? 0;
      _loading = false;
      _failedMore = false;
      _error = null;
    });
  }

  Future<void> _load({bool more = false}) async {
    if (_loading || !_network.available) return;
    final page = more ? _page + 1 : 1;
    if (more) {
      final cached = _network.source == null
          ? null
          : MissAvCatalogCache(_network.source!).readLocalized(
              _kind, _network.language,
              page: page, freshOnly: true);
      if (cached != null) {
        setState(() {
          final seen =
              _links.map((link) => MissAvSite.routeKey(link.url)).toSet();
          _links.addAll(cached.catalog.links
              .where((link) => seen.add(MissAvSite.routeKey(link.url))));
          _next = cached.catalog.nextUrl;
          _page = page;
          _error = null;
        });
        return;
      }
    }
    final run = ++_generation;
    _request?.cancel();
    _request = CancelToken();
    _failedMore = more;
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await _network.getCatalog(_kind,
        url: more ? _next : null, cancelToken: _request);
    if (!mounted || run != _generation) return;
    setState(() {
      _loading = false;
      if (result.error) {
        _error = result.errorMessage;
        return;
      }
      final seen = <String>{};
      final values = result.data.links
          .where((link) => seen.add(MissAvSite.routeKey(link.url)))
          .toList();
      if (more) {
        final existing =
            _links.map((link) => MissAvSite.routeKey(link.url)).toSet();
        _links.addAll(values
            .where((link) => existing.add(MissAvSite.routeKey(link.url))));
      } else {
        _links
          ..clear()
          ..addAll(_mergeBuiltIns(values));
      }
      _page = page;
      _next = result.data.nextUrl;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                VideoSourceHeader(
                    title: 'MissAV',
                    navigation: WrappingSourceTabs<String>(
                        labels: const {
                          'genres': '题材',
                          'makers': '制作商',
                          'actresses': '演员',
                        },
                        selected: _kind,
                        onSelected: (value) {
                          _kind = value;
                          _showLocal();
                        })),
                Padding(
                    padding: const EdgeInsets.all(16),
                    child: LayoutBuilder(
                        builder: (context, constraints) =>
                            Wrap(spacing: 8, runSpacing: 8, children: [
                              for (final link in _links)
                                ConstrainedBox(
                                    constraints: BoxConstraints(
                                        maxWidth: constraints.maxWidth),
                                    child: VideoSourceTagChip(
                                        key: ValueKey(
                                            'missav-category-${MissAvSite.routeKey(link.url)}'),
                                        label: link.bilingualName,
                                        onTap: () => Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                                builder: (_) =>
                                                    MissAvBrowsePage(
                                                        path: link.url,
                                                        title:
                                                            link.bilingualName,
                                                        rendered: true,
                                                        network: _network))))),
                            ]))),
                Padding(
                    padding: const EdgeInsets.all(16),
                    child: _error != null
                        ? SizedBox(
                            height: 180,
                            child: NetworkError(
                                message: sourceFailureMessage(null, _error),
                                retry: () => unawaited(
                                    _failedMore ? _load(more: true) : _load()),
                                withAppbar: false))
                        : _loading
                            ? const Center(child: CircularProgressIndicator())
                            : _next != null
                                ? IconButton(
                                    tooltip: '下一页',
                                    icon: const Icon(Icons.expand_more),
                                    onPressed: () =>
                                        unawaited(_load(more: true)))
                                : _links.isEmpty
                                    ? const Center(child: Text('目录尚未缓存'))
                                    : const SizedBox()),
              ],
            ),
          ),
        ),
      );
}

class _MissAvFilterIconChip extends StatelessWidget {
  const _MissAvFilterIconChip({required this.icon, required this.active});

  final IconData icon;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: active
            ? colors.primaryContainer
            : colors.surfaceContainerHigh.withOpacity(0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: colors.outlineVariant.withOpacity(0.45), width: 0.8),
      ),
      alignment: Alignment.center,
      child: Icon(icon,
          size: 17,
          color: active ? colors.onPrimaryContainer : colors.onSurfaceVariant),
    );
  }
}

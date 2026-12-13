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

import 'account.dart';
import 'language_button.dart';
import 'tile.dart';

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
  bool get _home => MissAvSite.routeKey(_path).isEmpty;
  bool get _homeNavigation => MissAvSite.routeKey(widget.path).isEmpty;
  bool get _favorites => MissAvSite.routeKey(_path) == 'saved';

  @override
  void initState() {
    super.initState();
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
  }

  void _sessionChanged() {
    if (mounted && _network.canRenewSession)
      setState(() => _network = _network.renewedSession());
  }

  @override
  void dispose() {
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    super.dispose();
  }

  Future<void> _languageChanged(String value) async {
    await stopMissAvPreview();
    if (!mounted) return;
    await _network.setLanguage(value);
    if (!mounted || !_network.available) return;
    setState(() {
      _path = _network.sitePath(_path);
      _navigation = [];
    });
  }

  Future<void> _search() async {
    final keyword = await showDialog<String>(
        context: context, builder: (_) => const _MissAvSearchDialog());
    if (!mounted || keyword == null || keyword.trim().isEmpty) return;
    await _openPage((_) => MissAvBrowsePage(
        title: keyword.trim(),
        path: _network
            .sitePath('/cn/search/${Uri.encodeComponent(keyword.trim())}'),
        rendered: true,
        network: _network));
  }

  Future<void> _openPage(WidgetBuilder builder) async {
    await stopMissAvPreview();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          MissAvLanguageButton(
              network: _network,
              onChanged: (value) => unawaited(_languageChanged(value))),
          if (!_favorites)
            IconButton(
                tooltip: '搜索',
                icon: const Icon(Icons.search),
                onPressed: _search),
          if (!_favorites)
            IconButton(
                tooltip: '分类',
                icon: const Icon(Icons.category_outlined),
                onPressed: () => unawaited(
                    _openPage((_) => MissAvCategoryPage(network: _network)))),
          if (!_favorites)
            IconButton(
                tooltip: '收藏',
                icon: const Icon(Icons.bookmark_border),
                onPressed: () => unawaited(_openPage((_) => MissAvBrowsePage(
                    path: _network.sitePath(MissAvNetwork.favoritePath),
                    title: 'MissAV 收藏',
                    rendered: true,
                    network: _network)))),
        ]),
        body: Column(children: [
          if (_homeNavigation) _buildNavigation(),
          if (!_home && !widget.rendered && !_favorites)
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  const Icon(Icons.sort),
                  const SizedBox(width: 8),
                  Expanded(
                      child: DropdownButton<String>(
                          value: _sort,
                          isExpanded: true,
                          items: [
                            const DropdownMenuItem(
                                value: '', child: Text('默认排序')),
                            for (final entry
                                in MissAvNetwork.sortOptions.entries)
                              DropdownMenuItem(
                                  value: entry.key, child: Text(entry.value)),
                          ],
                          onChanged: (value) {
                            if (value != null) setState(() => _sort = value);
                          })),
                  const SizedBox(width: 16),
                  Expanded(
                      child: DropdownButton<String>(
                          value: _filter,
                          isExpanded: true,
                          items: [
                            const DropdownMenuItem(
                                value: '', child: Text('全部')),
                            for (final entry
                                in MissAvNetwork.filterOptions.entries)
                              DropdownMenuItem(
                                  value: entry.key, child: Text(entry.value)),
                          ],
                          onChanged: (value) {
                            if (value != null) setState(() => _filter = value);
                          })),
                ])),
          Expanded(
              child: MissAvBrowseBody(
                  key: ValueKey((_path, _sort, _filter)),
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
                  })),
        ]),
      );

  Widget _buildNavigation() {
    final links = [
      MissAvLink('主页', _network.sitePath(MissAvNetwork.homePath)),
      for (final section in MissAvSite.sections.entries)
        _navigation.where((link) => link.kind == section.key).firstOrNull ??
            MissAvLink(section.value, _network.sitePath('/cn/${section.key}'),
                kind: section.key),
    ];
    final index = links.indexWhere(
        (link) => MissAvSite.routeKey(link.url) == MissAvSite.routeKey(_path));
    return DefaultTabController(
        key: ValueKey(
            (_network.language, _path, links.map((l) => l.url).join(','))),
        length: links.length,
        initialIndex: index < 0 ? 0 : index,
        child: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [for (final link in links) Tab(text: link.name)],
            onTap: (index) => setState(() {
                  _path = links[index].url;
                  _sort = _filter = '';
                })));
  }
}

class _MissAvSearchDialog extends StatefulWidget {
  const _MissAvSearchDialog();
  @override
  State<_MissAvSearchDialog> createState() => _MissAvSearchDialogState();
}

class _MissAvSearchDialogState extends State<_MissAvSearchDialog> {
  final _controller = TextEditingController();
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: const Text('搜索'),
          content: TextField(
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: (value) => Navigator.of(context).pop(value)),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消')),
            FilledButton.icon(
                onPressed: () => Navigator.of(context).pop(_controller.text),
                icon: const Icon(Icons.search),
                label: const Text('搜索')),
          ]);
}

class MissAvBrowseBody extends StatefulWidget {
  const MissAvBrowseBody(
      {required this.path,
      this.rendered = false,
      this.network,
      this.query = const {},
      this.header,
      this.onNavigation,
      this.asSliver = false,
      this.excludeVideoId,
      this.initialVideos = const [],
      super.key});
  final String path;
  final bool rendered;
  final MissAvNetwork? network;
  final Map<String, String> query;
  final Widget? header;
  final ValueChanged<List<MissAvLink>>? onNavigation;
  final bool asSliver;
  final String? excludeVideoId;
  final List<MissAvVideoBrief> initialVideos;
  @override
  State<MissAvBrowseBody> createState() => _MissAvBrowseBodyState();
}

class _MissAvBrowseBodyState extends State<MissAvBrowseBody> {
  late MissAvNetwork _network = widget.network ?? MissAvNetwork();
  final _videos = <MissAvVideoBrief>[];
  Future<Map<String, dynamic>?> Function(String, bool)? _sharedRecommendations;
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
  bool _verifying = false;
  bool _verificationWidget = false;
  bool get _browserInteractive => _verifying || _verificationWidget;
  String _lastSnapshot = 'not received';
  MissAvDocumentGate _documentGate = MissAvDocumentGate();
  bool _current(int run) => mounted && run == _generation && _network.available;
  String get _initialUrl {
    final safe = MissAvParser.siteUrl(_network.sitePath(widget.path));
    if (safe == null) return '';
    final uri = Uri.parse(safe);
    return uri.replace(
        queryParameters: {...uri.queryParameters, ...widget.query}).toString();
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

  Widget _localFilterBar(int visibleCount) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(children: [
        Expanded(
            child: Text('已加载 $visibleCount / ${_videos.length}',
                maxLines: 1, overflow: TextOverflow.ellipsis)),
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
            icon: Icon(Icons.timer_outlined,
                color: _durationFilter == MissAvDurationFilter.all
                    ? null
                    : Theme.of(context).colorScheme.primary)),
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
            icon: Icon(Icons.playlist_play,
                color: _playbackFilter == MissAvPlaybackFilter.all
                    ? null
                    : Theme.of(context).colorScheme.primary)),
        IconButton(
            tooltip: '清除本地筛选',
            onPressed: _durationFilter == MissAvDurationFilter.all &&
                    _playbackFilter == MissAvPlaybackFilter.all
                ? null
                : () => setState(() {
                      _durationFilter = MissAvDurationFilter.all;
                      _playbackFilter = MissAvPlaybackFilter.all;
                    }),
            icon: const Icon(Icons.filter_alt_off_outlined)),
      ]));

  @override
  void initState() {
    super.initState();
    _append(widget.initialVideos);
    if (widget.asSliver &&
        widget.excludeVideoId != null &&
        _network.available) {
      _sharedRecommendations = _network.browserSessions
          ?.forSource(_network.source!)
          ?.readRecommendations;
    }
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
      // Reuse recommendations already returned with this exact detail page.
      _loading = false;
      if (_sharedRecommendations != null)
        unawaited(_readSharedRecommendations());
    } else if (_sharedRecommendations != null) {
      unawaited(_readSharedRecommendations());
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

  Future<void> _readSharedRecommendations({bool more = false}) async {
    final read = _sharedRecommendations;
    final id = widget.excludeVideoId;
    if (read == null || id == null) return;
    final run = _generation;
    final started = DateTime.now();
    final gate = MissAvDocumentGate();
    var trigger = more;
    var emptyReads = 0;
    try {
      while (_current(run)) {
        final snapshot =
            await read(id, trigger).timeout(const Duration(seconds: 4));
        trigger = false;
        if (!_current(run)) return;
        if (snapshot == null) {
          _lastSnapshot = 'detail connection unavailable';
          _fail('相关推荐页面已失效，请重新打开详情');
          return;
        }
        _recordSnapshot(snapshot);
        final document = gate.inspect(snapshot);
        if (document == MissAvDocumentState.challenge) {
          _fail(CloudflareException(_initialUrl).toString());
          return;
        }
        if (snapshot['error'] != null ||
            document == MissAvDocumentState.foreign) {
          _fail('相关推荐暂时不可用，请重试');
          return;
        }
        if (document != MissAvDocumentState.pending &&
            snapshot['url'] is String &&
            MissAvParser.idOf(snapshot['url'] as String) != id) {
          _fail('相关推荐页面已变更，请重试');
          return;
        }
        final values = MissAvParser.videoList(snapshot['html'] as String? ?? '',
            pageUrl: _initialUrl);
        if (snapshot['cards'] is int &&
            snapshot['cards'] > 0 &&
            values.isEmpty) {
          _fail('无法解析相关推荐，请重试');
          return;
        }
        final elapsed = DateTime.now().difference(started);
        final empty = values.isEmpty &&
            document == MissAvDocumentState.ready &&
            snapshot['widget'] != true &&
            snapshot['loading'] == false &&
            snapshot['hasListHost'] == true &&
            snapshot['more'] == false;
        emptyReads = empty ? emptyReads + 1 : 0;
        final hasNewVideos =
            values.any((v) => !_videos.any((old) => old.id == v.id));
        final completed =
            snapshot['more'] != true && snapshot['loading'] != true;
        // Allow eight seconds of stable emptiness for the initial SDK batch.
        final stableEmpty = emptyReads >= 17;
        if (snapshot['widget'] == true ||
            document == MissAvDocumentState.pending) {
          if (elapsed > const Duration(seconds: 12)) {
            _fail('相关推荐暂时不可用，请重试');
            return;
          }
        } else if (values.isNotEmpty && (!more || completed || hasNewVideos) ||
            stableEmpty) {
          setState(() {
            if (!more) _videos.clear();
            _append(values);
            _loading = _loadingMore = false;
            _error = null;
            _more = snapshot['more'] == true;
            _next = null;
          });
          return;
        }
        if (elapsed > const Duration(seconds: 12)) {
          _fail('相关推荐加载超时，请重试');
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } catch (_) {
      if (_current(run)) _fail('相关推荐加载失败，请重试');
    }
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
        _verifying = false;
        _verificationWidget = false;
        _error = _network.sessionResetting ? '站点会话正在重置' : '漫画源已关闭或已变更';
        _loading = false;
      });
    unawaited(_stopBrowser());
  }

  Future<void> _stopBrowser() async {
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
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
        _loading = _more = _verifying = _browserPrepared = false;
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
    _verifying = false;
    _verificationWidget = false;
    _lastSnapshot = 'not received';
    Log.info('MissAV', 'Browser attached: ${Uri.parse(_expectedUrl).path}');
    _documentGate = MissAvDocumentGate();
    _poll?.cancel();
    _poll = Timer.periodic(
        const Duration(milliseconds: 750), (_) => unawaited(_read()));
  }

  void _fail(String message) {
    _network.browserSessions?.detach(this);
    _poll?.cancel();
    Log.warning('MissAV',
        'Browser failed: ${Uri.parse(_expectedUrl).path}; $message; $_lastSnapshot');
    if (mounted)
      setState(() {
        _verifying = false;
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
    if (!_browserInteractive && elapsed > const Duration(seconds: 25)) {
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
      if (document == MissAvDocumentState.challenge) {
        if (!_verifying) {
          Log.info('MissAV',
              'Verification in current browser: ${Uri.parse(_expectedUrl).path}');
          setState(() {
            _verifying = true;
            _error = null;
          });
        }
        return;
      }
      if (snapshot['widget'] == true) {
        if (!_verificationWidget) setState(() => _verificationWidget = true);
        return;
      }
      if (_browserInteractive) {
        Log.info('MissAV',
            'Verification document cleared: ${Uri.parse(_expectedUrl).path}');
        _started = DateTime.now();
        _stable = 0;
        _lastCount = -1;
        _network.browserSessions?.clearChallenge(_network.source!);
        setState(() {
          _verifying = false;
          _verificationWidget = false;
        });
      }
      final url = snapshot['url'];
      if (url is! String || snapshot['ready'] == 'loading') return;
      final uri = Uri.tryParse(url);
      if (uri == null) return;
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
      if (widget.asSliver && count == 0) {
        if (snapshot['hasListHost'] != true &&
            elapsed > const Duration(seconds: 8)) {
          _fail('未找到当前影片的相关推荐，请重试');
          return;
        }
        if (snapshot['more'] == true) {
          if (elapsed > const Duration(seconds: 12)) _fail('相关推荐暂时不可用，请重试');
          return;
        }
      }
      _stable = count == _lastCount ? _stable + 1 : 0;
      _lastCount = count;
      if (snapshot['loading'] == true && (_loadingMore || count == 0) ||
          _stable < 2 ||
          DateTime.now().difference(_started) <
              Duration(seconds: widget.asSliver ? 2 : 4)) return;
      if (count == 0 &&
          snapshot['hasListHost'] != true &&
          snapshot['sdkReady'] != true &&
          (!widget.asSliver || elapsed < const Duration(seconds: 8))) return;
      final values = MissAvParser.videoList(snapshot['html'] as String? ?? '',
          pageUrl: url);
      if (count > 0 && values.isEmpty) {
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
      if (!_captured && SingleInstanceCookieJar.instance != null) {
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
      _network.browserSessions?.attach(MissAvBrowserConnection(
          owner: this,
          source: _network.source!,
          isCurrent: () =>
              _current(run) &&
              _error == null &&
              identical(_controller, controller),
          fetch: (request) => fetchMissAvInBrowser(controller, request),
          invalidate: _stopBrowser));
      setState(() {
        if (!_loadingMore) _videos.clear();
        _append(values);
        _loading = false;
        _loadingMore = false;
        _error = null;
        _next = MissAvParser.siteUrl(snapshot['next'] as String?, base: url);
        _more = snapshot['more'] == true || _next != null;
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
          !_browserInteractive &&
          DateTime.now().difference(_started) > const Duration(seconds: 25))
        _fail('网页数据读取失败');
    } finally {
      if (run == _generation) _reading = false;
    }
  }

  Future<void> _nextPage() async {
    if (_loading || !_more || _removingId != null || !_network.available)
      return;
    if (_sharedRecommendations != null) {
      setState(() {
        _loading = _loadingMore = true;
        _error = null;
      });
      await _readSharedRecommendations(more: true);
      return;
    }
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
    if (_sharedRecommendations != null) {
      if (_loading || !_network.available) return;
      ++_generation;
      setState(() {
        _loading = true;
        _loadingMore = false;
        _error = null;
      });
      await _readSharedRecommendations();
      return;
    }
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
    setState(() {
      _controller = null;
      _reading = false;
      ++_browserKey;
      _loading = true;
      _loadingMore = false;
      _error = null;
      _expectedUrl = _initialUrl;
      _browserPrepared = false;
      _verifying = false;
      _verificationWidget = false;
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
          ignoring: !_browserInteractive,
          child: ExcludeSemantics(
              excluding: !_browserInteractive,
              child: AppWebview(
                  key: ValueKey(key),
                  embedded: true,
                  mainFrameNavigationOnly: true,
                  initialUrl: _expectedUrl,
                  userAgent: _browserUserAgent,
                  onStarted: (c) => _attach(c, key),
                  onLoadStop: (_) => unawaited(_read()),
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
              child: ClipRect(
                  child: SizedBox(
                      height: _browserInteractive ? 420 : 1,
                      child: OverflowBox(
                          alignment: Alignment.topLeft,
                          minHeight: 420,
                          maxHeight: 420,
                          child: Stack(fit: StackFit.expand, children: [
                            browser,
                            if (!_browserInteractive)
                              ColoredBox(
                                  color: Theme.of(context)
                                      .scaffoldBackgroundColor),
                          ]))))),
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
                            message: _error!,
                            retry: _network.available ? _retry : null,
                            withAppbar: false))
                    : _loading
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

  @override
  Widget build(BuildContext context) {
    final visibleVideos = _visibleVideos;
    final browser = _browserView();
    if (widget.asSliver) return _recommendations(context, browser);
    return Stack(children: [
      // Keep a real viewport and active rendering; Offstage breaks lazy cards.
      if (browser != null) Positioned.fill(child: browser),
      if (!_browserInteractive)
        Positioned.fill(
            child: Material(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: CustomScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          if (widget.header != null) widget.header!,
                          if (!_favorites)
                            SliverToBoxAdapter(
                                child: _localFilterBar(visibleVideos.length)),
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
                          SliverPadding(
                              padding: const EdgeInsets.all(16),
                              sliver: MissAvGrid(
                                  videos: visibleVideos,
                                  onReturn: () {
                                    if (mounted) setState(() {});
                                  },
                                  onRemove: _favorites
                                      ? (video) =>
                                          unawaited(_removeFavorite(video))
                                      : null,
                                  removingId: _removingId)),
                          SliverToBoxAdapter(
                              child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: _error != null
                                      ? Column(children: [
                                          SizedBox(
                                              height: 200,
                                              child: NetworkError(
                                                  message: _error!,
                                                  retry: _network.available
                                                      ? _retry
                                                      : null,
                                                  withAppbar: false)),
                                          if (_error!
                                              .toLowerCase()
                                              .contains('login'))
                                            TextButton.icon(
                                                onPressed: _login,
                                                icon: const Icon(Icons.login),
                                                label: const Text('登录')),
                                        ])
                                      : _loading
                                          ? const Center(
                                              child:
                                                  CircularProgressIndicator())
                                          : _videos.isEmpty
                                              ? const Center(
                                                  child: Text('没有结果'))
                                              : Column(children: [
                                                  if (visibleVideos.isEmpty)
                                                    const Text('没有符合筛选的影片'),
                                                  if (_more)
                                                    Center(
                                                        child: IconButton(
                                                            key: const Key(
                                                                'missav-load-more'),
                                                            tooltip: '下一页',
                                                            onPressed:
                                                                _nextPage,
                                                            icon: const Icon(Icons
                                                                .expand_more))),
                                                  if (!_more)
                                                    const SizedBox(height: 24),
                                                ]))),
                        ])))),
    ]);
  }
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

  Future<void> _languageChanged(String value) async {
    await _network.setLanguage(value);
    if (!mounted || !_network.available) return;
    _showLocal();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('MissAV 分类'), actions: [
        IconButton(
            tooltip: '刷新当前分类',
            onPressed: _loading ? null : () => unawaited(_load()),
            icon: const Icon(Icons.refresh)),
        MissAvLanguageButton(
            network: _network,
            onChanged: (value) => unawaited(_languageChanged(value))),
      ]),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.all(12),
            child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                      value: 'genres',
                      icon: Icon(Icons.label_outline),
                      label: Text('题材')),
                  ButtonSegment(
                      value: 'makers',
                      icon: Icon(Icons.business_outlined),
                      label: Text('制作商')),
                  ButtonSegment(
                      value: 'actresses',
                      icon: Icon(Icons.person_outline),
                      label: Text('演员')),
                ],
                selected: {
                  _kind
                },
                onSelectionChanged: (values) {
                  _kind = values.single;
                  _showLocal();
                })),
        Expanded(
            child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                          padding: const EdgeInsets.all(16),
                          child: LayoutBuilder(
                              builder: (context, constraints) =>
                                  Wrap(spacing: 8, runSpacing: 8, children: [
                                    for (final link in _links)
                                      ConstrainedBox(
                                          constraints: BoxConstraints(
                                              maxWidth: constraints.maxWidth),
                                          child: OutlinedButton(
                                              key: ValueKey(
                                                  'missav-category-${MissAvSite.routeKey(link.url)}'),
                                              style: OutlinedButton.styleFrom(
                                                  minimumSize:
                                                      const Size(48, 48),
                                                  shape: RoundedRectangleBorder(
                                                      borderRadius: BorderRadius.circular(
                                                          8))),
                                              onPressed: () => Navigator.of(context)
                                                  .push(MaterialPageRoute<void>(
                                                      builder: (_) => MissAvBrowsePage(
                                                          path: link.url,
                                                          title: link.bilingualName,
                                                          rendered: true,
                                                          network: _network))),
                                              child: Text(link.bilingualName))),
                                  ]))),
                      Padding(
                          padding: const EdgeInsets.all(16),
                          child: _error != null
                              ? SizedBox(
                                  height: 180,
                                  child: NetworkError(
                                      message: _error!,
                                      retry: () => unawaited(_failedMore
                                          ? _load(more: true)
                                          : _load()),
                                      withAppbar: false))
                              : _loading
                                  ? const Center(
                                      child: CircularProgressIndicator())
                                  : _next != null
                                      ? IconButton(
                                          tooltip: '下一页',
                                          icon: const Icon(Icons.expand_more),
                                          onPressed: () =>
                                              unawaited(_load(more: true)))
                                      : _links.isEmpty
                                          ? const Center(child: Text('目录尚未缓存'))
                                          : const SizedBox()),
                    ]))),
      ]));
}

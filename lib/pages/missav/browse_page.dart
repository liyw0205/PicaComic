import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/webview.dart';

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
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvBrowsePage(
            title: keyword.trim(),
            path: _network
                .sitePath('/cn/search/${Uri.encodeComponent(keyword.trim())}'),
            rendered: true,
            network: _network)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          MissAvLanguageButton(
              network: _network,
              onChanged: (value) => unawaited(_languageChanged(value))),
          IconButton(
              tooltip: '搜索',
              icon: const Icon(Icons.search),
              onPressed: _search),
          IconButton(
              tooltip: '分类',
              icon: const Icon(Icons.category_outlined),
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                      builder: (_) => MissAvCategoryPage(network: _network)))),
          if (!_favorites)
            IconButton(
                tooltip: '收藏',
                icon: const Icon(Icons.bookmark_border),
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => MissAvBrowsePage(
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
                  key: ValueKey((_path, _sort, _filter, _network)),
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
      super.key});
  final String path;
  final bool rendered;
  final MissAvNetwork? network;
  final Map<String, String> query;
  final Widget? header;
  final ValueChanged<List<MissAvLink>>? onNavigation;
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
  String? _browserUserAgent;
  bool _browserPrepared = false;
  bool _verifying = false;
  String _lastSnapshot = 'not received';
  int _browserRequestId = 0;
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

  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    if (_favorites &&
        _network.source?.account != null &&
        _network.source?.isLogin != true) {
      _loading = false;
      _error = 'Login expired';
    } else if (!widget.rendered) {
      unawaited(_load(reset: true));
    } else if (!_network.available || _initialUrl.isEmpty) {
      _loading = false;
      _error = _network.available ? 'Invalid MissAV URL' : '漫画源已关闭或已变更';
    } else {
      unawaited(_prepareBrowser());
    }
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
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    final run = ++_generation;
    _request?.cancel();
    _request = CancelToken();
    final target = reset ? 1 : _page + 1;
    if (reset) {
      _page = 0;
      _videos.clear();
    }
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
      final added = _append(result.data);
      _page = target;
      _more = added > 0 &&
          target < (result.subData is int ? result.subData as int : target);
    });
  }

  int _append(List<MissAvVideoBrief> values) {
    final seen = _videos.map((v) => v.id).toSet();
    final before = _videos.length;
    _videos.addAll(values.where((v) => seen.add(v.id)));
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
        _error = message;
      });
  }

  Future<void> _read() async {
    if (_reading || _controller == null || !_loading || !_network.available)
      return;
    final run = _generation, controller = _controller!;
    final elapsed = DateTime.now().difference(_started);
    if (!_verifying && elapsed > const Duration(seconds: 25)) {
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
          .evaluateJavascript(source: missAvBrowseSnapshot)
          .timeout(const Duration(seconds: 3)));
      if (!_current(run) || snapshot == null) return;
      _lastSnapshot = 'ready=${snapshot['ready']}; '
          'cards=${snapshot['cards']}; loading=${snapshot['loading']}; '
          'sdkReady=${snapshot['sdkReady']}; host=${snapshot['hasListHost']}; '
          'challenge=${snapshot['challenge']}';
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
      if (_verifying) {
        Log.info('MissAV',
            'Verification document cleared: ${Uri.parse(_expectedUrl).path}');
        _started = DateTime.now();
        _stable = 0;
        _lastCount = -1;
        setState(() => _verifying = false);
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
      _stable = count == _lastCount ? _stable + 1 : 0;
      _lastCount = count;
      if (snapshot['loading'] == true && (_loadingMore || count == 0) ||
          _stable < 2 ||
          DateTime.now().difference(_started) < const Duration(seconds: 4))
        return;
      if (count == 0 &&
          snapshot['hasListHost'] != true &&
          snapshot['sdkReady'] != true) return;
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
        _captured = true;
        try {
          final cookies =
              await controller.getHttpCookies(MissAvNetwork.baseUrl);
          if (!_current(run)) return;
          final userAgent =
              await controller.getUA().timeout(const Duration(seconds: 3));
          if (!_current(run)) return;
          if (userAgent?.trim().isNotEmpty == true) {
            await MissAvNetwork.publishWebSession(
                source: _network.source!,
                cookies: cookies,
                userAgent: userAgent!,
                authenticated: false,
                isCurrent: () => _current(run));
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
              !_verifying &&
              _error == null &&
              identical(_controller, controller),
          fetch: (request) => _fetchInBrowser(controller, request),
          invalidate: _stopBrowser));
      setState(() {
        _append(values);
        _loading = false;
        _loadingMore = false;
        _error = null;
        _next = MissAvParser.siteUrl(snapshot['next'] as String?, base: url);
        _more = snapshot['more'] == true || _next != null;
      });
      Log.info('MissAV', 'Browser list ready: ${uri.path}; cards=$count');
    } catch (_) {
      if (_current(run) &&
          !_verifying &&
          DateTime.now().difference(_started) > const Duration(seconds: 25))
        _fail('网页数据读取失败');
    } finally {
      if (run == _generation) _reading = false;
    }
  }

  Future<MissAvBrowserResponse> _fetchInBrowser(
      InAppWebViewController controller, MissAvBrowserRequest request) async {
    final id = ++_browserRequestId;
    var pending = true;
    unawaited(request.cancelToken.whenCancel.then((_) async {
      if (!pending) return;
      try {
        await controller.evaluateJavascript(
            source: 'window.__picaMissAvRequests?.get($id)?.abort();');
      } catch (_) {}
    }));
    final data = request.data;
    final body = data == null
        ? null
        : data is String
            ? data
            : request.form && data is Map
                ? Uri(
                    queryParameters: data
                        .map((key, value) => MapEntry('$key', '$value'))).query
                : jsonEncode(data);
    try {
      Log.info('MissAV',
          'Browser request: ${request.method} ${Uri.parse(request.url).path}');
      final result = await controller
          .callAsyncJavaScript(functionBody: missAvBrowserFetch, arguments: {
        'url': request.url,
        'method': request.method,
        'headers': {
          if (data != null)
            'Content-Type': request.form
                ? Headers.formUrlEncodedContentType
                : Headers.jsonContentType,
          ...request.headers
        },
        'body': body,
        'requestId': id,
        'timeoutMs': request.timeout.inMilliseconds
      }).timeout(request.timeout + const Duration(seconds: 3));
      final value = result?.value;
      if (result?.error != null ||
          value is! Map ||
          value['url'] is! String ||
          value['body'] is! String ||
          value['status'] is! int) {
        throw StateError('Invalid browser response');
      }
      Log.info('MissAV',
          'Browser response: ${request.method} ${Uri.parse(request.url).path}; HTTP ${value['status']}');
      return MissAvBrowserResponse(
          url: value['url'] as String,
          status: value['status'] as int,
          body: value['body'] as String,
          challenge: value['challenge'] == true);
    } finally {
      pending = false;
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
    if (controller == null) return;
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
    if (_loading && _browserPrepared) return;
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
      _videos.clear();
      _more = false;
      _next = null;
      _expectedUrl = _initialUrl;
      _browserPrepared = false;
      _verifying = false;
    });
    await _prepareBrowser();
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

  @override
  Widget build(BuildContext context) {
    final key = _browserKey;
    return Stack(children: [
      // Keep a real viewport and active rendering; Offstage breaks lazy cards.
      if (widget.rendered &&
          _browserPrepared &&
          _network.available &&
          _initialUrl.isNotEmpty)
        Positioned.fill(
            child: IgnorePointer(
                ignoring: !_verifying,
                child: ExcludeSemantics(
                    excluding: !_verifying,
                    child: AppWebview(
                        key: ValueKey(key),
                        embedded: true,
                        mainFrameNavigationOnly: true,
                        initialUrl: _initialUrl,
                        userAgent: _browserUserAgent,
                        onStarted: (c) => _attach(c, key),
                        onLoadStop: (_) => unawaited(_read()),
                        onNavigation: (url) =>
                            url != 'about:blank' &&
                            MissAvParser.siteUrl(url) == null)))),
      if (!_verifying)
        Positioned.fill(
            child: Material(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: CustomScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          if (widget.header != null) widget.header!,
                          if (_favorites)
                            SliverToBoxAdapter(
                                child: Wrap(
                                    alignment: WrapAlignment.end,
                                    children: [
                                  TextButton.icon(
                                      onPressed: _login,
                                      icon: const Icon(Icons.login),
                                      label: const Text('网页登录')),
                                  TextButton.icon(
                                      onPressed: _resetSession,
                                      icon: const Icon(Icons.restart_alt),
                                      label: const Text('重置站点会话'))
                                ])),
                          SliverPadding(
                              padding: const EdgeInsets.all(16),
                              sliver: MissAvGrid(
                                  videos: _videos,
                                  onRemove: _favorites
                                      ? (video) =>
                                          unawaited(_removeFavorite(video))
                                      : null,
                                  removingId: _removingId,
                                  onReturn: _favorites
                                      ? () => unawaited(_refresh())
                                      : null)),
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
                                          if (!_favorites &&
                                              _error!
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
                                              : _more
                                                  ? Center(
                                                      child: IconButton(
                                                          key: const Key(
                                                              'missav-load-more'),
                                                          tooltip: '下一页',
                                                          onPressed: _nextPage,
                                                          icon: const Icon(Icons
                                                              .expand_more)))
                                                  : const SizedBox(
                                                      height: 24))),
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
  int _generation = 0;
  CancelToken? _request;
  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    unawaited(_load());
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

  Future<void> _load({bool more = false}) async {
    final run = ++_generation;
    _request?.cancel();
    _request = CancelToken();
    _failedMore = more;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        _links.clear();
        _next = null;
      }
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
      final seen = _links.map((link) => link.url).toSet();
      final values =
          result.data.links.where((link) => seen.add(link.url)).toList();
      _links.addAll(values);
      _next = values.isEmpty ? null : result.data.nextUrl;
    });
  }

  Future<void> _languageChanged(String value) async {
    await _network.setLanguage(value);
    if (!mounted || !_network.available) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('MissAV 分类'), actions: [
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
                  unawaited(_load());
                })),
        Expanded(
            child: RefreshIndicator(
                onRefresh: _load,
                child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _links.length + 1,
                    itemBuilder: (context, index) {
                      if (index == _links.length)
                        return Padding(
                            padding: const EdgeInsets.all(16),
                            child: _error != null
                                ? SizedBox(
                                    height: 180,
                                    child: NetworkError(
                                        message: _error!,
                                        retry: () =>
                                            unawaited(_load(more: _failedMore)),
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
                                            ? const Center(child: Text('没有结果'))
                                            : const SizedBox());
                      final link = _links[index];
                      return ListTile(
                          title: Text(link.bilingualName),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) => MissAvBrowsePage(
                                      path: link.url,
                                      title: link.bilingualName,
                                      rendered: true,
                                      network: _network))));
                    }))),
      ]));
}

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/hanime/browser_session.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/hanime/parser.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/pages/webview.dart';

class HanimeBrowserHost extends StatefulWidget {
  const HanimeBrowserHost(
      {required this.network, required this.child, super.key});
  final HanimeNetwork network;
  final Widget child;

  @override
  State<HanimeBrowserHost> createState() => _HanimeBrowserHostState();
}

class _HanimeBrowserHostState extends State<HanimeBrowserHost> {
  final _queue = HanimeBrowserQueue();
  InAppWebViewController? _controller;
  var _created = Completer<InAppWebViewController>();
  Completer<Res<String>>? _response;
  Timer? _poll;
  Uri? _target;
  String? _ua;
  bool _prepared = false, _reading = false;
  int _generation = 0, _challengePolls = 0, _browserKey = 0;
  int _accountRevision = 0;
  DateTime _started = DateTime.now();

  bool get _current => mounted && widget.network.isAvailable;

  @override
  void initState() {
    super.initState();
    HanimeNetwork.accountSessionChanges.addListener(_accountChanged);
    final source = widget.network.source;
    if (source != null && widget.network.browserSessions != null) {
      widget.network.browserSessions!.attach(
          this,
          HanimeBrowserConnection(
              source: source,
              isCurrent: () => _current,
              load: (uri, token) => _queue.load(uri, token, _navigate),
              setSaved: (id, saved, token) =>
                  _queue.run(token, () => _setSaved(id, saved, token)),
              setSubscribed: (videoId, artistId, subscribed, token) =>
                  _queue.run(
                      token,
                      () => _setSubscribed(
                          videoId, artistId, subscribed, token))));
    }
  }

  Future<Res<bool>> _setSubscribed(String videoId, String artistId,
      bool subscribed, CancelToken token) async {
    final watch = Stopwatch()..start();
    var outcome = SourceRequestOutcome.network;
    try {
      final result =
          await _setSubscribedOnce(videoId, artistId, subscribed, token);
      outcome = _browserResultOutcome(result);
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      SourceNetworkPolicy.instance.recordRequest(
        sourceKey: hanimeKey,
        category: SourceRequestCategory.loginWrite,
        transport: SourceRequestTransport.webview,
        fallbackChain: const [SourceRequestTransport.webview],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  Future<Res<bool>> _setSubscribedOnce(String videoId, String artistId,
      bool subscribed, CancelToken token) async {
    final revision = HanimeNetwork.accountSessionRevision;
    bool current() =>
        _current &&
        !token.isCancelled &&
        revision == HanimeNetwork.accountSessionRevision;
    final uri = Uri.parse(hanimeVideoUrl(videoId));
    final page = await _navigate(uri, token);
    if (!current()) return const Res.error('Cancelled');
    if (page.error) return Res.fromErrorRes(page);
    if (HanimeParser.isLoggedOut(page.data)) {
      return const Res.error('Login expired');
    }
    final form = HanimeParser.subscribeForm(page.data);
    if (form == null || form.artistId != artistId) {
      return const Res.error('当前页面未提供关注入口，请刷新后重试');
    }
    if ((form.currentStatus == '1') == subscribed) return Res(subscribed);
    final csrf = form.token;
    if (csrf == null) return const Res.error('无法获取 Hanime 操作令牌');
    final controller = _controller;
    if (controller == null) return const Res.error('Cancelled');
    token.whenCancel.then((_) {
      if (identical(controller, _controller)) {
        unawaited(controller
            .evaluateJavascript(
                source: 'window.__picaHanimeSubscribeAbort?.abort();')
            .catchError((_) => null));
      }
    });
    try {
      final response = await controller.callAsyncJavaScript(
          functionBody: hanimeBrowserSubscribe,
          arguments: {
            'url': '$hanimeBaseUrl/subscribe',
            'referer': uri.toString(),
            'form': {
              '_token': csrf,
              'subscribe-user-id': form.userId,
              'subscribe-artist-id': form.artistId,
              'subscribe-status': form.currentStatus,
            },
          }).timeout(const Duration(seconds: 20));
      if (!current()) return const Res.error('Cancelled');
      final value = response?.value;
      if (value is! Map || response?.error != null) {
        return const Res.error('Hanime 关注操作未确认，请刷新后重试');
      }
      final status = value['status'] as int? ?? 0;
      final body = value['body'] as String? ?? '';
      if (value['challenge'] == true ||
          isCloudflareChallengePage(body, status)) {
        return Res.error(CloudflareException(uri.toString()).toString());
      }
      final responseUri = Uri.tryParse(value['url'] as String? ?? '');
      if (status == 401 ||
          responseUri?.path == '/login' ||
          (body.isNotEmpty && HanimeParser.isLoggedOut(body))) {
        return const Res.error('Login expired');
      }
      if (status == 419) return const Res.error('登录凭据已过期，请刷新后重试');
      if (responseUri?.origin != hanimeBaseUrl ||
          status < 200 ||
          status >= 300) {
        return const Res.error('Hanime 关注操作失败，请检查登录状态');
      }
      try {
        final decoded = jsonDecode(body);
        final buttonHtml =
            decoded is Map ? decoded['subscribeBtn'] as String? : null;
        final actual = buttonHtml == null
            ? null
            : HanimeParser.subscribeStatusFromButtonHtml(buttonHtml);
        if (actual != subscribed) {
          return const Res.error('关注操作已发送，状态核查失败，请刷新后重试');
        }
      } catch (_) {
        return const Res.error('关注操作已发送，状态核查失败，请刷新后重试');
      }
      return Res(subscribed);
    } catch (error) {
      Log.warning('Hanime', 'Subscribe write failed: ${error.runtimeType}');
      return const Res.error('Hanime 关注操作未确认，请刷新后重试');
    }
  }

  Future<Res<bool>> _setSaved(String id, bool saved, CancelToken token) async {
    final watch = Stopwatch()..start();
    var outcome = SourceRequestOutcome.network;
    try {
      final result = await _setSavedOnce(id, saved, token);
      outcome = _browserResultOutcome(result);
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      SourceNetworkPolicy.instance.recordRequest(
        sourceKey: hanimeKey,
        category: SourceRequestCategory.loginWrite,
        transport: SourceRequestTransport.webview,
        fallbackChain: const [SourceRequestTransport.webview],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  Future<Res<bool>> _setSavedOnce(
      String id, bool saved, CancelToken token) async {
    final revision = HanimeNetwork.accountSessionRevision;
    bool current() =>
        _current &&
        !token.isCancelled &&
        revision == HanimeNetwork.accountSessionRevision;
    final uri = Uri.parse(hanimeVideoUrl(id));
    final page = await _navigate(uri, token);
    if (!current()) return const Res.error('Cancelled');
    if (page.error) return Res.fromErrorRes(page);
    if (HanimeParser.isLoggedOut(page.data)) {
      return const Res.error('Login expired');
    }
    if (HanimeParser.video(page.data, id).isSaved == saved) return Res(saved);
    final csrf = HanimeParser.csrfToken(page.data);
    if (csrf == null) return const Res.error('无法获取 Hanime 操作令牌');
    final controller = _controller;
    if (controller == null) return const Res.error('Cancelled');
    token.whenCancel.then((_) {
      if (identical(controller, _controller)) {
        unawaited(controller
            .evaluateJavascript(
                source: 'window.__picaHanimeSaveAbort?.abort();')
            .catchError((_) => null));
      }
    });
    try {
      final response = await controller
          .callAsyncJavaScript(functionBody: hanimeBrowserSave, arguments: {
        'url': '$hanimeBaseUrl/save',
        'referer': uri.toString(),
        'form': {
          '_token': csrf,
          'input_id': 'save',
          'video_id': id,
          'is_checked': saved.toString(),
          'user_id': '',
        },
      }).timeout(const Duration(seconds: 20));
      if (!current()) return const Res.error('Cancelled');
      final value = response?.value;
      if (value is! Map || response?.error != null) {
        return const Res.error('Hanime 收藏操作未确认，请刷新后重试');
      }
      final status = value['status'] as int? ?? 0;
      final body = value['body'] as String? ?? '';
      if (value['challenge'] == true ||
          isCloudflareChallengePage(body, status)) {
        return Res.error(CloudflareException(uri.toString()).toString());
      }
      final responseUri = Uri.tryParse(value['url'] as String? ?? '');
      if (status == 401 ||
          responseUri?.path == '/login' ||
          HanimeParser.isLoggedOut(body)) {
        return const Res.error('Login expired');
      }
      if (status == 419) return const Res.error('登录凭据已过期，请刷新后重试');
      if (responseUri?.origin != hanimeBaseUrl ||
          status < 200 ||
          status >= 300) {
        return const Res.error('Hanime 收藏操作失败，请刷新后重试');
      }
      final verified = await _navigate(uri, token);
      if (!current()) return const Res.error('Cancelled');
      if (verified.error ||
          HanimeParser.video(verified.data, id).isSaved != saved) {
        // The POST may have succeeded: do not automatically send it again.
        return const Res.error('收藏操作已发送，状态核查失败，请刷新后重试');
      }
      return Res(saved);
    } catch (error) {
      Log.warning('Hanime', 'Favorite write failed: ${error.runtimeType}');
      return const Res.error('Hanime 收藏操作未确认，请刷新后重试');
    }
  }

  void _accountChanged() {
    if (!mounted) return;
    ++_generation;
    _poll?.cancel();
    if (_response?.isCompleted == false) {
      _response!.complete(const Res.error('Login state changed'));
    }
    _response = null;
    _reading = false;
    final controller = _controller;
    if (controller != null) {
      unawaited(controller.stopLoading().catchError((_) {}));
    }
    setState(() {
      _prepared = false;
      _controller = null;
      _created = Completer<InAppWebViewController>();
      ++_browserKey;
    });
  }

  SourceRequestOutcome _browserResultOutcome(Res<Object?> result) {
    if (!result.error) return SourceRequestOutcome.success;
    final message = result.errorMessage ?? '';
    if (message.contains('Cancelled')) return SourceRequestOutcome.cancelled;
    if (message.contains('Cloudflare')) return SourceRequestOutcome.challenge;
    if (message == 'Login expired') return SourceRequestOutcome.loginExpired;
    if (message.contains('超时') || message.contains('Timeout')) {
      return SourceRequestOutcome.timeout;
    }
    return SourceRequestOutcome.network;
  }

  Future<Res<String>> _navigate(Uri uri, CancelToken token) async {
    final watch = Stopwatch()..start();
    var outcome = SourceRequestOutcome.network;
    try {
      final result = await _navigateOnce(uri, token);
      outcome = _browserResultOutcome(result);
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      SourceNetworkPolicy.instance.recordRequest(
        sourceKey: hanimeKey,
        category: inferSourceRequestCategory('GET', uri.path),
        transport: SourceRequestTransport.webview,
        fallbackChain: const [SourceRequestTransport.webview],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  Future<Res<String>> _navigateOnce(Uri uri, CancelToken token) async {
    if (!_current || uri.origin != hanimeBaseUrl) {
      return const Res.error('Cancelled');
    }
    final run = ++_generation;
    _accountRevision = HanimeNetwork.accountSessionRevision;
    Log.info('Hanime',
        'Browser request navigation: run=$run path=${uri.path} prepared=$_prepared');
    final response = _response = Completer<Res<String>>();
    _target = uri;
    _started = DateTime.now();
    _challengePolls = 0;
    try {
      if (!_prepared) {
        final ua = await savedCloudflareUserAgent(uri);
        if (!_current || token.isCancelled || run != _generation) {
          return const Res.error('Cancelled');
        }
        setState(() {
          _ua = ua;
          _prepared = true;
        });
        await _created.future.timeout(const Duration(seconds: 10));
      } else {
        final controller = _controller ??
            await _created.future.timeout(const Duration(seconds: 10));
        if (!_current || token.isCancelled || run != _generation) {
          return const Res.error('Cancelled');
        }
        // Ignore the previous DOM, including refreshes of exactly the same URL.
        await controller.evaluateJavascript(
            source: 'window.__picaHanimeLeaving = true;');
        if (!_current || token.isCancelled || run != _generation) {
          return const Res.error('Cancelled');
        }
        await controller.loadUrl(
            urlRequest: URLRequest(url: WebUri(uri.toString())));
      }
      if (!_current || token.isCancelled || run != _generation) {
        return const Res.error('Cancelled');
      }
      _poll?.cancel();
      _poll = Timer.periodic(
          const Duration(milliseconds: 500), (_) => unawaited(_read(run)));
      final result = await Future.any([
        response.future,
        token.whenCancel.then<Res<String>>((_) => const Res.error('Cancelled')),
      ]);
      return result;
    } catch (_) {
      return const Res.error('Hanime 网页加载失败，请重试');
    } finally {
      if (run == _generation) {
        ++_generation;
        _poll?.cancel();
        _response = null;
        _reading = false;
      }
    }
  }

  Future<void> _read(int run) async {
    final controller = _controller;
    final response = _response;
    if (!_current ||
        run != _generation ||
        _reading ||
        controller == null ||
        response == null ||
        response.isCompleted) {
      return;
    }
    _reading = true;
    try {
      final raw = await controller
          .evaluateJavascript(source: hanimeBrowserSnapshot)
          .timeout(const Duration(seconds: 3));
      if (!_current || run != _generation) return;
      Object? value = raw;
      for (var i = 0; i < 3 && value is String; i++) {
        value = jsonDecode(value);
      }
      if (value is! Map) return;
      final url = Uri.tryParse(value['url'] as String? ?? '');
      final target = _target!;
      if (url?.origin == target.origin &&
          (url?.path == '/login' || url?.path == '/login/') &&
          target.path.startsWith('/user/')) {
        response.complete(const Res.error('Login expired'));
        return;
      }
      String normalizedPath(Uri value) => value.path.length > 1
          ? value.path.replaceFirst(RegExp(r'/+$'), '')
          : value.path;
      if (url == null ||
          url.origin != target.origin ||
          normalizedPath(url) != normalizedPath(target) ||
          url.query != target.query ||
          value['pending'] == true) {
        return;
      }
      if (value['challenge'] == true) {
        if (++_challengePolls >= 3) {
          response.complete(
              Res.error(CloudflareException(target.toString()).toString()));
          // The independent verification route must own the only challenge view.
          unawaited(controller.stopLoading().catchError((_) {}));
          setState(() {
            _prepared = false;
            _controller = null;
            _created = Completer<InAppWebViewController>();
            ++_browserKey;
          });
        }
        return;
      }
      _challengePolls = 0;
      if (value['html'] is String) {
        await _saveVerifiedSession(controller, target, _accountRevision);
        if (!_current || run != _generation) return;
      }
      if (value['error'] is String) {
        response.complete(Res.error(value['error'] as String));
        return;
      }
      if (value['html'] is String) {
        response.complete(Res(value['html'] as String));
      }
    } catch (_) {
      // Navigation can invalidate an in-flight JavaScript evaluation.
    } finally {
      if (run == _generation) _reading = false;
      if (_current &&
          run == _generation &&
          !response.isCompleted &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        response.complete(const Res.error('Hanime 页面加载超时，请重试'));
      }
    }
  }

  Future<void> _saveVerifiedSession(
      InAppWebViewController controller, Uri uri, int accountRevision) async {
    try {
      if (accountRevision != HanimeNetwork.accountSessionRevision) return;
      final browserCookies = await controller
          .getHttpCookies('${uri.origin}/')
          .timeout(const Duration(seconds: 3));
      final siteCookies = browserCookies.where((cookie) {
        var domain = cookie.domain?.toLowerCase();
        if (domain?.startsWith('.') == true) domain = domain!.substring(1);
        return (domain == null || domain == uri.host) &&
            cookie.value.isNotEmpty;
      }).toList();
      final jar = SingleInstanceCookieJar.instance;
      if (accountRevision != HanimeNetwork.accountSessionRevision) return;
      if (jar != null && siteCookies.isNotEmpty) {
        // Laravel may rotate the account session and CSRF cookies on a page read.
        jar.saveVerifiedCookies(uri, siteCookies,
            replaceNames: siteCookies.map((cookie) => cookie.name).toSet());
      }
      final userAgent =
          await controller.getUA().timeout(const Duration(seconds: 3));
      if (userAgent?.trim().isNotEmpty == true) {
        await saveCloudflareUserAgent(uri, userAgent!);
      }
    } catch (_) {
      // Browser requests still work in this session if persistence is unavailable.
    }
  }

  @override
  void dispose() {
    HanimeNetwork.accountSessionChanges.removeListener(_accountChanged);
    ++_generation;
    _poll?.cancel();
    _queue.close();
    if (_response?.isCompleted == false) {
      _response!.complete(const Res.error('Cancelled'));
    }
    widget.network.browserSessions?.detach(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = _browserKey;
    return Stack(children: [
      Positioned.fill(child: widget.child),
      if (_prepared)
        Positioned.fill(
            child: IgnorePointer(
                child: ExcludeSemantics(
                    child: Opacity(
                        opacity: 0,
                        child: AppWebview(
                            key: ValueKey(key),
                            embedded: true,
                            mainFrameNavigationOnly: true,
                            synchronousNavigationPattern:
                                '^${RegExp.escape(hanimeBaseUrl)}(?::443)?(?:[/?#].*)?\$',
                            initialUrl: _target!.toString(),
                            userAgent: _ua,
                            onNavigation: (url) =>
                                url != 'about:blank' &&
                                Uri.tryParse(url)?.origin != hanimeBaseUrl,
                            onStarted: (controller) {
                              if (!_current || key != _browserKey) return;
                              _controller = controller;
                              if (!_created.isCompleted) {
                                _created.complete(controller);
                              }
                            },
                            onLoadStop: (_) {
                              if (_current && key == _browserKey) {
                                unawaited(_read(_generation));
                              }
                            }))))),
    ]);
  }
}

const hanimeBrowserSave = r'''
  if (location.href !== referer || window.__picaHanimeLeaving)
    throw new Error('Hanime page changed');
  const controller = new AbortController();
  window.__picaHanimeSaveAbort = controller;
  const timeout = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(url, {
      method: 'POST', credentials: 'same-origin', signal: controller.signal,
      headers: {'Content-Type': 'application/x-www-form-urlencoded',
        'X-CSRF-TOKEN': form._token, 'Accept': 'text/html,application/json,*/*;q=0.8'},
      body: new URLSearchParams(form).toString()
    });
    return {url: response.url, status: response.status, body: await response.text(),
      challenge: response.headers.get('cf-mitigated') === 'challenge'};
  } finally {
    clearTimeout(timeout);
    delete window.__picaHanimeSaveAbort;
  }
''';

const hanimeBrowserSubscribe = r'''
  if (location.href !== referer || window.__picaHanimeLeaving)
    throw new Error('Hanime page changed');
  const controller = new AbortController();
  window.__picaHanimeSubscribeAbort = controller;
  const timeout = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(url, {
      method: 'POST', credentials: 'same-origin', signal: controller.signal,
      headers: {'Content-Type': 'application/x-www-form-urlencoded',
        'X-CSRF-TOKEN': form._token, 'X-Requested-With': 'XMLHttpRequest',
        'Accept': 'application/json,*/*;q=0.8'},
      body: new URLSearchParams(form).toString()
    });
    return {url: response.url, status: response.status, body: await response.text(),
      challenge: response.headers.get('cf-mitigated') === 'challenge'};
  } finally {
    clearTimeout(timeout);
    delete window.__picaHanimeSubscribeAbort;
  }
''';

const hanimeBrowserSnapshot = r'''(() => {
  const url=location.href;
  if(window.__picaHanimeLeaving || url==='about:blank' ||
      document.readyState==='loading' || !document.body) return JSON.stringify({url,pending:true});
  const status=performance.getEntriesByType('navigation')[0]?.responseStatus || 0;
  const detail=location.pathname==='/watch';
  const savedList=/^\/user\/[1-9][0-9]*\/saves\/?$/.test(location.pathname);
  const content=document.querySelector(detail
    ? '#player,video,#video-details,.video-details-wrapper,.video-description-panel'
    : savedList
      ? '.user-tab-item-wrapper,.content-padding-new,.home-rows-videos-wrapper,#home-rows-wrapper,#search-results,a[href*="/watch?v="],.no-results'
      : '.home-rows-videos-wrapper,#home-rows-wrapper,.search-results,#search-results,.search-doujin-videos,.no-results');
  const visible=e=>e.getClientRects().length && getComputedStyle(e).visibility!=='hidden';
  const stage=[...document.querySelectorAll('#challenge-form,#challenge-running,#challenge-stage,#cf-browser-verification')]
    .some(e=>e.textContent.trim() && visible(e));
  if((/^(Just a moment|请稍[候等]|請稍[候等])/i.test(document.title.trim()) || stage) && !content)
    return JSON.stringify({url,challenge:true});
  if(status>=400 && !content) return JSON.stringify({url,error:'HTTP '+status});
  if(!content) return JSON.stringify({url,pending:true});
  if(!detail && document.readyState!=='complete' &&
      !document.querySelector('a[href*="/watch?v="],.no-results'))
    return JSON.stringify({url,pending:true});
  document.querySelectorAll('video').forEach(v=>v.pause());
  return JSON.stringify({url,html:document.documentElement.outerHTML});
})()''';

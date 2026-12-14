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
import 'package:pica_comic/network/res.dart';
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
  DateTime _started = DateTime.now();

  bool get _current => mounted && widget.network.isAvailable;

  @override
  void initState() {
    super.initState();
    final source = widget.network.source;
    if (source != null && widget.network.browserSessions != null) {
      widget.network.browserSessions!.attach(
          this,
          HanimeBrowserConnection(
              source: source,
              isCurrent: () => _current,
              load: (uri, token) => _queue.load(uri, token, _navigate)));
    }
  }

  Future<Res<String>> _navigate(Uri uri, CancelToken token) async {
    if (!_current || uri.origin != hanimeBaseUrl) {
      return const Res.error('Cancelled');
    }
    final run = ++_generation;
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
      if (url == null ||
          url.origin != target.origin ||
          url.path != target.path ||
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
        await _saveVerifiedSession(controller, target);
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
      InAppWebViewController controller, Uri uri) async {
    try {
      final browserCookies = await controller
          .getHttpCookies('${uri.origin}/')
          .timeout(const Duration(seconds: 3));
      final cfCookies = browserCookies.where((cookie) {
        var domain = cookie.domain?.toLowerCase();
        if (domain?.startsWith('.') == true) domain = domain!.substring(1);
        return const {'cf_clearance', '__cf_bm', '_cfuvid'}
                .contains(cookie.name) &&
            (domain == null ||
                domain == uri.host ||
                uri.host.endsWith('.$domain')) &&
            cookie.value.isNotEmpty;
      }).toList();
      final jar = SingleInstanceCookieJar.instance;
      if (jar != null &&
          cfCookies.any((cookie) => cookie.name == 'cf_clearance')) {
        jar.saveVerifiedCookies(uri, cfCookies,
            replaceNames: const {'cf_clearance'});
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

const hanimeBrowserSnapshot = r'''(() => {
  const url=location.href;
  if(window.__picaHanimeLeaving || url==='about:blank' ||
      document.readyState==='loading' || !document.body) return JSON.stringify({url,pending:true});
  const status=performance.getEntriesByType('navigation')[0]?.responseStatus || 0;
  const detail=location.pathname==='/watch';
  const content=document.querySelector(detail
    ? '#player,video,#video-details,.video-details-wrapper,.video-description-panel'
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

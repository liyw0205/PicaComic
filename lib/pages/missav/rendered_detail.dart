import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/missav/browser_bridge.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/webview.dart';

/// Keeps verified browser transport alive for history-originated detail pages.
class MissAvRenderedDetail extends StatefulWidget {
  const MissAvRenderedDetail(
      {required this.id,
      required this.network,
      required this.onDetail,
      required this.onError,
      super.key});
  final String id;
  final MissAvNetwork network;
  final ValueChanged<MissAvVideo> onDetail;
  final ValueChanged<String> onError;
  @override
  State<MissAvRenderedDetail> createState() => _MissAvRenderedDetailState();
}

class _MissAvRenderedDetailState extends State<MissAvRenderedDetail> {
  late final String? _videoId = MissAvParser.idOf(widget.id);
  InAppWebViewController? _controller;
  Timer? _poll;
  String? _ua;
  bool _prepared = false, _reading = false, _done = false;
  DateTime _started = DateTime.now();
  final _gate = MissAvDocumentGate();
  bool get _current => mounted && widget.network.available;
  String get _url => widget.network.sitePath(
      MissAvVideoUrl.urlFor(widget.id, language: widget.network.language));
  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    if (_videoId == null) {
      widget.onError('Invalid MissAV video URL');
      return;
    }
    final ua = await widget.network.browserUserAgent();
    if (!_current) return;
    setState(() {
      _ua = ua;
      _prepared = true;
    });
  }

  Future<void> _read() async {
    final controller = _controller;
    if (!_current || _reading || _done || controller == null) return;
    _reading = true;
    try {
      final snapshot = decodeMissAvSnapshot(await controller
          .evaluateJavascript(source: missAvDetailSnapshot)
          .timeout(const Duration(seconds: 3)));
      if (!_current || snapshot == null) return;
      final state = _gate.inspect(snapshot);
      if (state == MissAvDocumentState.challenge ||
          snapshot['widget'] == true) {
        CloudflareChallengeCenter.instance
            .setPageOwnedChallenge(_url, true);
        _done = true;
        _poll?.cancel();
        unawaited(controller.stopLoading().catchError((_) {}));
        setState(() => _prepared = false);
        widget.onError(CloudflareException(_url).toString());
        return;
      }
      if (state == MissAvDocumentState.pending) return;
      if (state == MissAvDocumentState.foreign) {
        throw const FormatException('页面跳转到其他站点');
      }
      if (snapshot['error'] is String) {
        throw FormatException('站点返回 ${snapshot['error']}，请稍后重试');
      }
      final html = snapshot['html'], url = snapshot['url'];
      if (html is! String ||
          url is! String ||
          MissAvParser.idOf(url) != _videoId) return;
      final video = widget.network.parseDetailDocument(html, url);
      widget.network.browserSessions?.clearChallenge(widget.network.source!);
      widget.network.browserSessions?.attach(MissAvBrowserConnection(
          owner: this,
          source: widget.network.source!,
          detailVideoId: _videoId,
          isCurrent: () => _current && identical(_controller, controller),
          fetch: (request) => fetchMissAvInBrowser(controller, request),
          readRecommendations: (id, more) async {
            if (id != _videoId || !_current) return null;
            final snapshot = decodeMissAvSnapshot(await controller
                .evaluateJavascript(
                    source: missAvReadRecommendations(more: more))
                .timeout(const Duration(seconds: 3)));
            return _current && identical(_controller, controller)
                ? snapshot
                : null;
          },
          readMedia: (id) async {
            if (id != _videoId || !_current) return null;
            final media = decodeMissAvSnapshot(await controller
                .evaluateJavascript(source: missAvMediaSnapshot)
                .timeout(const Duration(seconds: 3)));
            return _current && media?['url'] is String
                ? media!['url'] as String
                : null;
          }));
      _done = true;
      _poll?.cancel();
      widget.onDetail(video);
    } on FormatException catch (error) {
      if (_current) {
        _done = true;
        _poll?.cancel();
        widget.onError(error.message);
      }
    } catch (_) {
      // An in-flight navigation can invalidate a JavaScript result.
    } finally {
      _reading = false;
      if (_current &&
          !_done &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        _done = true;
        _poll?.cancel();
        widget.onError('影片详情加载超时');
      }
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    widget.network.browserSessions?.detach(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_prepared
      ? const SizedBox()
      : IgnorePointer(
          child: ExcludeSemantics(
              child: Opacity(
                  opacity: 0,
                  child: AppWebview(
                      embedded: true,
                      mainFrameNavigationOnly: true,
                      synchronousNavigationPattern:
                          MissAvParser.browserNavigationPattern(
                              videoId: _videoId),
                      initialUrl: _url,
                      userAgent: _ua,
                      onNavigation: (url) =>
                          MissAvParser.blocksVideoNavigation(url, _videoId!),
                      onStarted: (controller) {
                        if (!_current || _done) return;
                        _controller = controller;
                        _started = DateTime.now();
                        _poll = Timer.periodic(const Duration(seconds: 1),
                            (_) => unawaited(_read()));
                      },
                      onLoadStop: (_) => unawaited(_read())))));
}

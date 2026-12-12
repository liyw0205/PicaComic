import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/pages/webview.dart';

class MissAvPlayerPage extends StatefulWidget {
  const MissAvPlayerPage(
      {required this.video, required this.network, super.key});
  final MissAvVideo video;
  final MissAvNetwork network;
  @override
  State<MissAvPlayerPage> createState() => _MissAvPlayerPageState();
}

class _MissAvPlayerPageState extends State<MissAvPlayerPage>
    with WidgetsBindingObserver {
  late MissAvNetwork _network = widget.network;
  InAppWebViewController? _controller;
  Timer? _poll;
  DateTime _started = DateTime.now();
  bool _reading = false,
      _ready = false,
      _hasMedia = false,
      _verifying = false,
      _playingLogged = false,
      _fullscreen = false,
      _active = true;
  Future<void> _systemUi = Future<void>.value();
  String? _error;
  int _generation = 0, _webviewKey = 0;
  String? _browserUserAgent;
  bool _browserPrepared = false;
  MissAvDocumentGate _documentGate = MissAvDocumentGate();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    if (!_network.available) _error = '漫画源已关闭或已变更';
    if (_network.available) unawaited(_prepareBrowser());
  }

  Future<void> _prepareBrowser() async {
    final run = _generation;
    final userAgent = await _network.browserUserAgent();
    if (!mounted || run != _generation || !_network.available) return;
    setState(() {
      _browserUserAgent = userAgent;
      _browserPrepared = true;
    });
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _poll?.cancel();
    unawaited(_pause());
    if (mounted) setState(() => _error = '漫画源已关闭或已变更');
  }

  void _sessionChanged() {
    if (!mounted || !_network.canRenewSession) return;
    setState(() {
      _network = _network.renewedSession();
      _browserPrepared = false;
      _controller = null;
      _error = '站点会话已重置，请重载播放器';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) unawaited(_pause());
    // Returning to the app never silently resumes media.
  }

  Future<void> _pause() async {
    try {
      await _controller
          ?.evaluateJavascript(source: missAvPausePlayback)
          .timeout(const Duration(seconds: 2));
    } catch (_) {/* The platform view may already have been destroyed. */}
  }

  void _attach(InAppWebViewController controller) {
    _controller = controller;
    ++_generation;
    _reading = false;
    _started = DateTime.now();
    _ready = false;
    _hasMedia = false;
    _verifying = false;
    _playingLogged = false;
    Log.info('MissAV', 'Player attached: ${widget.video.brief.id}');
    _documentGate = MissAvDocumentGate();
    _poll?.cancel();
    _poll =
        Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_probe()));
  }

  Future<void> _probe() async {
    if (_reading || !_active || _error != null || !_network.available) return;
    final controller = _controller;
    if (controller == null) return;
    final run = _generation;
    _reading = true;
    try {
      final result = decodeMissAvSnapshot(await controller
          .evaluateJavascript(source: missAvPlayerBootstrap)
          .timeout(const Duration(seconds: 3)));
      if (!mounted || run != _generation) return;
      if (result?['challenge'] == true) {
        if (!_verifying) {
          Log.info('MissAV', 'Verification in player browser');
          setState(() {
            _verifying = true;
            _ready = false;
            _hasMedia = false;
            _playingLogged = false;
          });
        }
        return;
      }
      final document = _documentGate.inspect(result ?? {'pending': true});
      if (document == MissAvDocumentState.foreign) {
        _fail('播放器跳转到其他站点');
        return;
      }
      if (_verifying && document == MissAvDocumentState.ready) {
        _started = DateTime.now();
        setState(() => _verifying = false);
        Log.info('MissAV', 'Player verification document cleared');
      }
      if (document == MissAvDocumentState.ready && result?['error'] is String) {
        _fail(result!['error'] as String);
        return;
      }
      if (document == MissAvDocumentState.ready &&
          result?['initialized'] == true) {
        if (!_ready) {
          Log.info('MissAV', 'Player initialized');
          setState(() => _ready = true);
        }
      }
      if (!_hasMedia && result?['ready'] == true) {
        _hasMedia = true;
        Log.info(
            'MissAV', 'Player media ready; state=${result?['readyState']}');
      }
      if (!_playingLogged &&
          result?['paused'] == false &&
          (result?['currentTime'] as num? ?? 0) > 0 &&
          (result?['width'] as num? ?? 0) > 0) {
        _playingLogged = true;
        Log.info(
            'MissAV',
            'Player progressing; '
                '${result?['width']}x${result?['height']}');
      }
      if (!_verifying &&
          !_hasMedia &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        _fail('播放源加载超时');
      }
    } catch (_) {
      if (mounted &&
          run == _generation &&
          !_verifying &&
          !_hasMedia &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        _fail('播放器初始化失败');
      }
    } finally {
      if (run == _generation) _reading = false;
    }
  }

  void _fail(String message) {
    _poll?.cancel();
    Log.warning('MissAV', 'Player failed: $message');
    unawaited(_pause());
    setState(() => _error = message);
  }

  void _fullscreenChanged(bool value) {
    if (!mounted || _fullscreen == value) return;
    setState(() => _fullscreen = value);
    _systemUi = _systemUi.then((_) async {
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        await SystemChrome.setPreferredOrientations(value
            ? [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight
              ]
            : DeviceOrientation.values);
      }
      await SystemChrome.setEnabledSystemUIMode(
          value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    }).catchError((_) {});
  }

  void _exitFullscreen() {
    unawaited(_controller?.evaluateJavascript(
        source: 'document.exitFullscreen?.().catch(()=>{});'));
    _fullscreenChanged(false);
  }

  void _retry() {
    if (!_network.available) return;
    unawaited(_pause());
    ++_generation;
    _poll?.cancel();
    setState(() {
      _error = null;
      _ready = false;
      _hasMedia = false;
      _verifying = false;
      _playingLogged = false;
      _controller = null;
      _browserPrepared = false;
      ++_webviewKey;
    });
    unawaited(_prepareBrowser());
  }

  @override
  void dispose() {
    ++_generation;
    _poll?.cancel();
    unawaited(_pause());
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_fullscreen) {
      _systemUi = _systemUi.then((_) async {
        if (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) {
          await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        }
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }).catchError((_) {});
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_fullscreen,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            unawaited(_pause());
          } else if (_fullscreen) {
            _exitFullscreen();
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: _fullscreen
              ? null
              : AppBar(
                  title: Text(widget.video.brief.id.toUpperCase()),
                  actions: [
                      IconButton(
                          tooltip: '重载',
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh)),
                      IconButton(
                          tooltip: '全屏',
                          onPressed: () => _fullscreenChanged(true),
                          icon: const Icon(Icons.fullscreen)),
                    ]),
          body: SafeArea(
              top: !_fullscreen,
              bottom: !_fullscreen,
              child: Stack(children: [
                if (_network.available && _browserPrepared && _error == null)
                  Positioned.fill(
                      child: AppWebview(
                    key: ValueKey(_webviewKey),
                    embedded: true,
                    mainFrameNavigationOnly: true,
                    enableMediaPlayback: true,
                    initialUrl: widget.video.url,
                    userAgent: _browserUserAgent,
                    onStarted: _attach,
                    onLoadStop: (_) => unawaited(_probe()),
                    onNavigation: (url) =>
                        url != 'about:blank' &&
                        (MissAvParser.siteUrl(url) == null ||
                            MissAvParser.idOf(url) != widget.video.brief.id),
                    onFullscreenChanged: _fullscreenChanged,
                  )),
                if (_error != null)
                  Positioned.fill(
                      child: NetworkError(
                          message: _error!,
                          retry: _network.available ? _retry : null,
                          withAppbar: false))
                else if (!_ready && !_verifying)
                  const Positioned.fill(
                      child: ColoredBox(
                          color: Colors.black,
                          child: Center(child: CircularProgressIndicator()))),
                if (_fullscreen)
                  Positioned(
                      top: 8,
                      right: 8,
                      child: IconButton.filledTonal(
                          tooltip: '退出全屏',
                          onPressed: _exitFullscreen,
                          icon: const Icon(Icons.fullscreen_exit))),
              ])),
        ),
      );
}

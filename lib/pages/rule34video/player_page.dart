import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'playback.dart';

class R34PlayerPage extends StatefulWidget {
  const R34PlayerPage(
      {required this.video,
      required this.playback,
      this.onProgress,
      this.onSaveForSwitch,
      this.exitResult,
      this.externalOpener,
      super.key});

  final PlayableVideo video;
  final R34Playback playback;
  final ValueChanged<R34Playback>? onProgress;
  final Future<void> Function()? onSaveForSwitch;
  final Future<bool>? exitResult;
  final Future<bool> Function()? externalOpener;

  @override
  State<R34PlayerPage> createState() => R34PlayerPageState();
}

class R34PlayerPageState extends State<R34PlayerPage>
    with WidgetsBindingObserver {
  static R34PlayerPageState? active;
  TransitionRoute<dynamic>? route;
  String get videoId => widget.video.id;
  String get sourceKey => widget.video.sourceKey;
  Future<bool> get exited => widget.exitResult ?? Future<bool>.value(false);

  Future<bool> saveForSwitch() async {
    if (_departed || widget.onSaveForSwitch == null) return false;
    try {
      await widget.onSaveForSwitch!();
      return !_departed;
    } catch (error) {
      Log.warning('Video', 'Watch state save failed: ${error.runtimeType}');
      return false;
    }
  }

  R34Playback get _playback => widget.playback;
  bool _fullscreen = false;
  bool _changedSystemUi = false;
  bool _pausedForLifecycle = false;
  bool _openingExternal = false;
  bool _departed = false;
  Duration? _preview;
  int _seekGeneration = 0;
  Future<void> _systemUi = Future<void>.value();

  @override
  void initState() {
    super.initState();
    active = this;
    WidgetsBinding.instance.addObserver(this);
    _playback.addListener(_changed);
    unawaited(_playback.load());
  }

  void _changed() {
    if (!mounted || _departed) return;
    widget.onProgress?.call(_playback);
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.of(context);
    route = current is TransitionRoute<dynamic> ? current : null;
  }

  @override
  void didUpdateWidget(covariant R34PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.playback, widget.playback)) {
      oldWidget.playback.removeListener(_changed);
      oldWidget.playback.dispose();
      _preview = null;
      ++_seekGeneration;
      _playback.addListener(_changed);
      unawaited(_playback.load());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_departed) return;
    if (state == AppLifecycleState.resumed) {
      if (_pausedForLifecycle && ModalRoute.of(context)?.isActive != false) {
        _pausedForLifecycle = false;
        unawaited(_playback.setPlaying(true));
      }
    } else {
      _pausedForLifecycle |= _playback.wantsPlaying;
      unawaited(_playback.setPlaying(false));
    }
  }

  Future<void> _setSystemUi(bool fullscreen) {
    if (!{TargetPlatform.android, TargetPlatform.iOS}
        .contains(defaultTargetPlatform)) {
      return Future<void>.value();
    }
    _changedSystemUi = true;
    return _systemUi = _systemUi.then((_) async {
      await SystemChrome.setPreferredOrientations(fullscreen
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(
          fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    }).catchError((Object error) {
      Log.warning('Video', 'Player orientation failed: ${error.runtimeType}');
    });
  }

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    unawaited(_setSystemUi(_fullscreen));
  }

  Future<void> _commitSeek(Duration position) async {
    final run = ++_seekGeneration;
    await _playback.seekTo(position);
    if (mounted && !_departed && run == _seekGeneration) {
      setState(() => _preview = null);
    }
  }

  Future<void> _openExternal() async {
    if (_openingExternal) return;
    setState(() => _openingExternal = true);
    await _playback.setPlaying(false);
    if (!mounted || _departed) return;
    var opened = false;
    try {
      if (widget.externalOpener != null) {
        opened = await widget.externalOpener!();
      } else {
        final local = _playback.localFile;
        if (local != null && await File(local).exists()) {
          if (!mounted || _departed) return;
          if (Platform.isAndroid || Platform.isIOS) {
            final box = context.findRenderObject();
            final origin = box is RenderBox && box.hasSize
                ? box.localToGlobal(Offset.zero) & box.size
                : null;
            final result = await Share.shareXFiles(
                [XFile(local, mimeType: 'video/mp4')],
                text: widget.video.title, sharePositionOrigin: origin);
            opened = result.status != ShareResultStatus.unavailable;
          } else {
            opened = await launchUrl(Uri.file(local),
                mode: LaunchMode.externalApplication);
          }
        } else {
          opened = await launchUrl(Uri.parse(widget.video.publicUrl),
              mode: LaunchMode.externalApplication);
        }
      }
    } catch (error) {
      Log.warning('Video', 'External playback failed: ${error.runtimeType}');
    } finally {
      if (mounted && !_departed) {
        setState(() => _openingExternal = false);
        if (!opened) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('链接打开失败'.tl)));
        }
      }
    }
  }

  @override
  void dispose() {
    _departed = true;
    if (identical(active, this)) active = null;
    WidgetsBinding.instance.removeObserver(this);
    _playback.removeListener(_changed);
    widget.onProgress?.call(_playback);
    _playback.dispose();
    if (_changedSystemUi) unawaited(_setSystemUi(false));
    super.dispose();
  }

  Widget _image(String url) => AnimatedImage(
      image: CachedImageProvider(url, headers: widget.video.imageHeaders),
      fit: BoxFit.contain);

  Widget _scene() {
    final value = _playback.value;
    return LayoutBuilder(builder: (context, constraints) {
      final timeline = (_playback.video ?? widget.video).timeline;
      final preview = _preview == null ? null : timeline?.at(_preview!);
      return Stack(fit: StackFit.expand, children: [
        if (value.isInitialized && !value.hasError)
          Center(
              child: AspectRatio(
                  aspectRatio: value.aspectRatio,
                  child: _playback.buildVideo()))
        else if (_playback.canLoadRemoteImages &&
            widget.video.poster.isNotEmpty)
          _image(widget.video.poster),
        if (value.hasError)
          Center(
              child: SingleChildScrollView(
                  child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(
                  _playback.challenge == null
                      ? '视频播放失败'.tl
                      : '需要进行Cloudflare验证'.tl,
                  textAlign: TextAlign.center),
              const SizedBox(height: 8),
              TextButton.icon(
                  key: const Key('r34-player-retry'),
                  onPressed: () {
                    final challenge = _playback.challenge;
                    if (challenge == null) {
                      unawaited(_playback.load());
                    } else {
                      unawaited(passCloudflare(challenge, () {
                        if (mounted && !_departed) unawaited(_playback.load());
                      }));
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: Text(_playback.challenge == null ? '重试'.tl : '继续'.tl)),
            ]),
          ))),
        if (_playback.loading || (value.isBuffering && !value.hasError))
          const Center(child: CircularProgressIndicator()),
        if (_playback.canLoadRemoteImages &&
            preview != null &&
            constraints.maxHeight >= 100)
          Positioned(
              bottom: 8,
              left: (constraints.maxWidth - 160) / 2,
              child: SizedBox(
                  width: 160,
                  height: 90,
                  child:
                      ColoredBox(color: Colors.black, child: _image(preview)))),
      ]);
    });
  }

  Widget _controls() {
    final value = _playback.value;
    final enabled =
        value.isInitialized && !value.hasError && !_playback.loading;
    final duration = value.duration.inMilliseconds
        .toDouble()
        .clamp(1.0, double.infinity)
        .toDouble();
    final current = (_preview ?? value.position)
        .inMilliseconds
        .toDouble()
        .clamp(0.0, duration)
        .toDouble();
    final sources = (_playback.video ?? widget.video).sources;
    return SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Slider(
              key: const Key('r34-seek'),
              min: 0,
              max: duration,
              value: current,
              onChangeStart: enabled
                  ? (position) => setState(() {
                        ++_seekGeneration;
                        _preview = Duration(milliseconds: position.round());
                      })
                  : null,
              onChanged: enabled
                  ? (position) => setState(
                      () => _preview = Duration(milliseconds: position.round()))
                  : null,
              onChangeEnd: enabled
                  ? (position) => unawaited(
                      _commitSeek(Duration(milliseconds: position.round())))
                  : null),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Text(_time(_preview ?? value.position)),
                const Spacer(),
                Text(_time(value.duration)),
              ])),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton(
                tooltip: '后退10秒'.tl,
                icon: const Icon(Icons.replay_10),
                onPressed: enabled
                    ? () => unawaited(_playback
                        .seekTo(value.position - const Duration(seconds: 10)))
                    : null),
            IconButton(
                key: const Key('r34-play-pause'),
                tooltip: (value.isPlaying ? '暂停' : '播放').tl,
                icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
                onPressed: enabled
                    ? () => unawaited(_playback.setPlaying(!value.isPlaying))
                    : null),
            IconButton(
                tooltip: '快进10秒'.tl,
                icon: const Icon(Icons.forward_10),
                onPressed: enabled
                    ? () => unawaited(_playback
                        .seekTo(value.position + const Duration(seconds: 10)))
                    : null),
            PopupMenuButton<double>(
                key: const Key('r34-player-speed'),
                tooltip: '${'倍速'.tl}: ${_playback.speed}x',
                icon: const Icon(Icons.speed),
                onSelected: (speed) => unawaited(_playback.setSpeed(speed)),
                itemBuilder: (_) => [
                      for (final speed in R34Playback.speeds)
                        CheckedPopupMenuItem(
                            value: speed,
                            checked: speed == _playback.speed,
                            child: Text('${speed}x'))
                    ]),
            if (!_playback.isLocal && sources.isNotEmpty)
              PopupMenuButton<String>(
                  key: const Key('r34-player-quality'),
                  tooltip: '${'视频清晰度'.tl}: ${_playback.quality}',
                  icon: const Icon(Icons.high_quality_outlined),
                  onSelected: (quality) {
                    if (quality != _playback.quality) {
                      unawaited(_playback.load(quality: quality));
                    }
                  },
                  itemBuilder: (_) => [
                        for (final source in sources)
                          CheckedPopupMenuItem(
                              value: source.label,
                              checked: source.label == _playback.quality,
                              child: Text(source.label))
                      ]),
            IconButton(
                key: const Key('r34-fullscreen'),
                tooltip: (_fullscreen ? '退出全屏' : '全屏').tl,
                icon: Icon(
                    _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
                onPressed: _toggleFullscreen),
          ]),
        ]));
  }

  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(),
          textTheme: Theme.of(context)
              .textTheme
              .apply(bodyColor: Colors.white, displayColor: Colors.white),
          iconTheme: const IconThemeData(color: Colors.white),
          scaffoldBackgroundColor: Colors.black,
          appBarTheme: const AppBarTheme(
              backgroundColor: Colors.black, foregroundColor: Colors.white)),
      child: PopScope(
          canPop: !_fullscreen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              _departed = true;
              unawaited(_playback.close());
            } else if (_fullscreen) {
              _toggleFullscreen();
            }
          },
          child: Scaffold(
            appBar: AppBar(
                title: Text(widget.video.title,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                leading: _fullscreen
                    ? IconButton(
                        tooltip: '退出全屏'.tl,
                        icon: const Icon(Icons.fullscreen_exit),
                        onPressed: _toggleFullscreen)
                    : null,
                actions: [
                  IconButton(
                      key: const Key('r34-external-open'),
                      tooltip: '外部打开'.tl,
                      icon: const Icon(Icons.open_in_new),
                      onPressed: _openingExternal
                          ? null
                          : () => unawaited(_openExternal()))
                ]),
            body: Column(children: [Expanded(child: _scene()), _controls()]),
          )));

  static String _time(Duration value) {
    final seconds = value.inSeconds.clamp(0, 2147483647);
    final minutes = (seconds ~/ 60 % 60).toString().padLeft(2, '0');
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    return seconds >= 3600
        ? '${seconds ~/ 3600}:$minutes:$remainder'
        : '$minutes:$remainder';
  }
}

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
      this.episodes = const [],
      this.onEpisodeSelected,
      super.key});

  final PlayableVideo video;
  final R34Playback playback;
  final ValueChanged<R34Playback>? onProgress;
  final Future<void> Function()? onSaveForSwitch;
  final Future<bool>? exitResult;
  final Future<bool> Function()? externalOpener;
  final List<VideoEpisode> episodes;
  final Future<void> Function(VideoEpisode)? onEpisodeSelected;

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
  AppLifecycleState? _lifecycle;
  bool _openingExternal = false;
  bool _departed = false;
  Duration? _preview;
  final _transform = TransformationController();
  bool _controlsVisible = true;
  bool _holdingSpeed = false;
  double? _heldSpeed;
  Timer? _hideControls;
  Timer? _fullscreenUiRetry;
  int _seekGeneration = 0;
  bool _selectingEpisode = false;
  bool _episodeResumeIntent = false;
  bool _handledCompletion = false;
  final _episodesAnchor = GlobalKey();
  Future<void> _systemUi = Future<void>.value();

  @override
  void initState() {
    super.initState();
    active = this;
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = WidgetsBinding.instance.lifecycleState;
    _playback.addListener(_changed);
    _scheduleControlsHide();
    _loadPlayback();
  }

  bool get _foreground =>
      _lifecycle == null || _lifecycle == AppLifecycleState.resumed;

  void _loadPlayback() {
    final wantsPlaying = _playback.wantsPlaying;
    _pausedForLifecycle = !_foreground && wantsPlaying;
    unawaited(_playback.load(autoplay: _foreground && wantsPlaying));
  }

  void _changed() {
    if (!mounted || _departed) return;
    widget.onProgress?.call(_playback);
    setState(() {});
    if (!_playback.value.isCompleted && !_selectingEpisode) {
      _handledCompletion = false;
    }
    if (_playback.value.isCompleted && !_handledCompletion) {
      _handledCompletion = true;
      final next = _adjacentEpisode(1);
      if (next != null) unawaited(_selectEpisode(next));
    }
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
      _handledCompletion = false;
      ++_seekGeneration;
      _playback.addListener(_changed);
      _loadPlayback();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_departed) return;
    _lifecycle = state;
    if (state == AppLifecycleState.resumed) {
      if (_selectingEpisode) return;
      if (_pausedForLifecycle && ModalRoute.of(context)?.isActive != false) {
        _pausedForLifecycle = false;
        unawaited(_playback.setPlaying(true));
      }
    } else {
      _pausedForLifecycle |= _playback.wantsPlaying || _episodeResumeIntent;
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
      _fullscreenUiRetry?.cancel();
      await SystemChrome.setPreferredOrientations(fullscreen
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(
          fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
          overlays: fullscreen ? const [] : SystemUiOverlay.values);
      if (fullscreen) _scheduleFullscreenUiRetry();
    }).catchError((Object error) {
      Log.warning('Video', 'Player orientation failed: ${error.runtimeType}');
    });
  }

  void _scheduleFullscreenUiRetry() {
    _fullscreenUiRetry?.cancel();
    _fullscreenUiRetry = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || !_fullscreen) return;
      _systemUi = _systemUi.then((_) async {
        if (mounted && _fullscreen) {
          await SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.immersiveSticky,
              overlays: const []);
        }
      }).catchError((Object _) {});
    });
  }

  @override
  void didChangeMetrics() {
    if (_fullscreen) _scheduleFullscreenUiRetry();
  }

  void _toggleFullscreen() {
    setState(() {
      _fullscreen = !_fullscreen;
      _transform.value = Matrix4.identity();
      _controlsVisible = true;
    });
    _showControls();
    unawaited(_setSystemUi(_fullscreen));
  }

  bool get _enabled =>
      _playback.value.isInitialized &&
      !_playback.value.hasError &&
      !_playback.loading &&
      !_selectingEpisode;

  void _scheduleControlsHide() {
    _hideControls?.cancel();
    _hideControls = Timer(const Duration(seconds: 15), () {
      if (mounted && !_departed && _preview == null && !_holdingSpeed) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (mounted) setState(() => _controlsVisible = true);
    _scheduleControlsHide();
  }

  void _togglePlaying() {
    if (!_enabled) return;
    _showControls();
    if (_playback.value.isCompleted) _handledCompletion = false;
    unawaited(_playback.setPlaying(!_playback.wantsPlaying));
  }

  // Keep the existing double-tap seek gestures; only the bottom buttons are
  // repurposed for previous/next episode navigation.
  void _seekBy(int seconds) {
    if (!_enabled) return;
    _showControls();
    final target =
        (_preview ?? _playback.value.position) + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : target > _playback.value.duration
            ? _playback.value.duration
            : target;
    setState(() => _preview = clamped);
    unawaited(_commitSeek(clamped));
  }

  int get _episodeIndex =>
      widget.episodes.indexWhere((episode) => episode.id == widget.video.id);

  VideoEpisode? _adjacentEpisode(int offset) {
    if (widget.onEpisodeSelected == null || _episodeIndex < 0) return null;
    final index = _episodeIndex + offset;
    return index >= 0 && index < widget.episodes.length
        ? widget.episodes[index]
        : null;
  }

  Future<void> _selectEpisode(VideoEpisode episode) async {
    if (_departed ||
        _selectingEpisode ||
        episode.id == widget.video.id ||
        widget.onEpisodeSelected == null) {
      return;
    }
    _showControls();
    _episodeResumeIntent = _playback.wantsPlaying;
    setState(() => _selectingEpisode = true);
    try {
      await widget.onEpisodeSelected!(episode);
    } catch (error) {
      Log.warning('Video', 'Episode switch failed: ${error.runtimeType}');
      if (mounted && !_departed) showToast(message: '选集切换失败，请重试'.tl);
    } finally {
      if (mounted && !_departed) {
        _episodeResumeIntent = false;
        setState(() => _selectingEpisode = false);
        if (_foreground && _pausedForLifecycle) {
          _pausedForLifecycle = false;
          unawaited(_playback.setPlaying(true));
        }
      }
    }
  }

  Future<void> _showEpisodes() async {
    _hideControls?.cancel();
    final anchor = _episodesAnchor.currentContext?.findRenderObject();
    final overlay = Overlay.of(context).context.findRenderObject();
    if (anchor is! RenderBox || overlay is! RenderBox) return;
    final topLeft = anchor.localToGlobal(Offset.zero, ancestor: overlay);
    final maxHeight = topLeft.dy.clamp(48.0, 360.0);
    final menuWidth = (overlay.size.width - 32).clamp(96.0, 320.0);
    final textStyle =
        Theme.of(context).textTheme.labelLarge ?? const TextStyle(fontSize: 14);
    final heights = [
      for (final episode in widget.episodes)
        _episodeHeight(episode, textStyle, menuWidth - 58),
    ];
    final menuHeight = (heights.fold<double>(16, (sum, height) => sum + height))
        .clamp(0.0, maxHeight);
    // showMenu positions from the top edge, rather than treating bottom as an
    // anchor. Reserve the actual menu height above the button explicitly.
    final selection = await showMenu<VideoEpisode>(
        context: context,
        constraints: BoxConstraints(
            minWidth: menuWidth, maxWidth: menuWidth, maxHeight: maxHeight),
        position: RelativeRect.fromLTRB(
            topLeft.dx,
            topLeft.dy - menuHeight,
            overlay.size.width - topLeft.dx - anchor.size.width,
            overlay.size.height - topLeft.dy),
        items: [
          for (var index = 0; index < widget.episodes.length; index++)
            PopupMenuItem<VideoEpisode>(
                height: heights[index],
                key: Key('r34-episode-${widget.episodes[index].id}'),
                value: widget.episodes[index],
                enabled: index != _episodeIndex,
                child: Row(children: [
                  if (index == _episodeIndex)
                    const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: Icon(Icons.play_arrow, size: 18)),
                  Expanded(
                      child: Text(widget.episodes[index].title,
                          style: textStyle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis)),
                ])),
        ]);
    if (!mounted || _departed) return;
    _showControls();
    if (selection != null) await _selectEpisode(selection);
  }

  double _episodeHeight(VideoEpisode episode, TextStyle style, double width) {
    final painter = TextPainter(
        text: TextSpan(text: episode.title, style: style),
        maxLines: 2,
        ellipsis: '…',
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context))
      ..layout(maxWidth: width);
    final height = (painter.height + 32).clamp(64.0, double.infinity);
    painter.dispose();
    return height;
  }

  void _holdSpeed(bool holding) {
    if (holding && !_holdingSpeed && _enabled) {
      _heldSpeed = _playback.speed;
      setState(() => _holdingSpeed = true);
      unawaited(_playback.setSpeed(2));
    } else if (!holding && _holdingSpeed) {
      final speed = _heldSpeed ?? 1;
      _heldSpeed = null;
      setState(() => _holdingSpeed = false);
      unawaited(_playback.setSpeed(speed));
      _showControls();
    }
  }

  Widget _gestures(Widget child) => LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
          key: const Key('r34-video-gestures'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_controlsVisible) {
              _hideControls?.cancel();
              setState(() => _controlsVisible = false);
            } else {
              _showControls();
            }
          },
          onDoubleTapDown: (details) {
            final point = details.localPosition;
            final zone = point.dx / constraints.maxWidth;
            final seekZoneWidth = _fullscreen ? 1 / 5 : 1 / 3;
            if (zone < seekZoneWidth) {
              _seekBy(-10);
            } else if (zone > 1 - seekZoneWidth) {
              _seekBy(10);
            } else {
              setState(() {
                _transform.value = _transform.value.getMaxScaleOnAxis() > 1
                    ? Matrix4.identity()
                    : Matrix4.identity()
                  ..translateByDouble(-constraints.maxWidth * 0.25,
                      -constraints.maxHeight * 0.25, 0, 1)
                  ..scaleByDouble(1.5, 1.5, 1, 1);
              });
            }
          },
          onDoubleTap: () {},
          onLongPressStart: (details) {
            final zone = details.localPosition.dx / constraints.maxWidth;
            if (zone < 1 / 3 || zone > 2 / 3) _holdSpeed(true);
          },
          onLongPressEnd: (_) => _holdSpeed(false),
          onLongPressCancel: () => _holdSpeed(false),
          child: InteractiveViewer(
              transformationController: _transform,
              minScale: 1,
              maxScale: 2.5,
              scaleEnabled: true,
              panEnabled: _transform.value.getMaxScaleOnAxis() > 1,
              onInteractionUpdate: (_) {
                if (_transform.value.getMaxScaleOnAxis() > 1 && mounted) {
                  setState(() {});
                }
              },
              child: child)));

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
    _hideControls?.cancel();
    _fullscreenUiRetry?.cancel();
    _transform.dispose();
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
      final viewportAspect = constraints.maxWidth / constraints.maxHeight;
      final coverWidth = viewportAspect > value.aspectRatio
          ? constraints.maxWidth
          : constraints.maxHeight * value.aspectRatio;
      final coverHeight = coverWidth / value.aspectRatio;
      return Stack(fit: StackFit.expand, children: [
        if (value.isInitialized && !value.hasError)
          _gestures(_fullscreen
              ? ClipRect(
                  child: SizedBox.expand(
                      child: OverflowBox(
                          minWidth: coverWidth,
                          maxWidth: coverWidth,
                          minHeight: coverHeight,
                          maxHeight: coverHeight,
                          child: _playback.buildVideo())))
              : Center(
                  child: AspectRatio(
                      aspectRatio: value.aspectRatio,
                      child: _playback.buildVideo())))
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
        if (_selectingEpisode ||
            _playback.loading ||
            (value.isBuffering && !value.hasError))
          const Center(child: CircularProgressIndicator()),
        if (_playback.canLoadRemoteImages &&
            preview != null &&
            constraints.maxHeight >= 100)
          Positioned(
              bottom: 112,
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
    final enabled = value.isInitialized &&
        !value.hasError &&
        !_playback.loading &&
        !_selectingEpisode;
    final previous = _adjacentEpisode(-1);
    final next = _adjacentEpisode(1);
    final duration = value.duration.inMilliseconds
        .toDouble()
        .clamp(1.0, double.infinity)
        .toDouble();
    final current = (_preview ?? value.position)
        .inMilliseconds
        .toDouble()
        .clamp(0.0, duration)
        .toDouble();
    return Material(
        color: Colors.black.withValues(alpha: 0.72),
        child: SafeArea(
            top: false,
            bottom: _fullscreen,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Text(_time(_preview ?? value.position),
                        style: const TextStyle(fontSize: 12)),
                    Expanded(
                        child: Slider(
                            key: const Key('r34-seek'),
                            min: 0,
                            max: duration,
                            value: current,
                            onChangeStart: enabled
                                ? (position) => setState(() {
                                      _hideControls?.cancel();
                                      ++_seekGeneration;
                                      _preview = Duration(
                                          milliseconds: position.round());
                                    })
                                : null,
                            onChanged: enabled
                                ? (position) => setState(() => _preview =
                                    Duration(milliseconds: position.round()))
                                : null,
                            onChangeEnd: enabled
                                ? (position) {
                                    _showControls();
                                    unawaited(_commitSeek(Duration(
                                        milliseconds: position.round())));
                                  }
                                : null)),
                    Text(_time(value.duration),
                        style: const TextStyle(fontSize: 12)),
                  ]),
                  Builder(builder: (context) {
                    final tight = MediaQuery.sizeOf(context).width < 380 &&
                        (previous != null || next != null);
                    final constraints = BoxConstraints(
                        minWidth: tight ? 32 : 40, minHeight: 48);
                    return Row(children: [
                      if (widget.episodes.length > 1 &&
                          widget.onEpisodeSelected != null)
                        IconButton(
                            key: _episodesAnchor,
                            padding: const EdgeInsets.all(2),
                            constraints: constraints,
                            tooltip: '选集'.tl,
                            icon: const Icon(Icons.playlist_play),
                            onPressed: _selectingEpisode
                                ? null
                                : () => unawaited(_showEpisodes())),
                      IconButton(
                          key: const Key('r34-play-pause'),
                          padding: const EdgeInsets.all(2),
                          constraints: constraints,
                          tooltip: (_playback.wantsPlaying ? '暂停' : '播放').tl,
                          icon: value.isBuffering ||
                                  _playback.loading ||
                                  _selectingEpisode
                              ? const SizedBox.square(
                                  key: Key('r34-bottom-loading'),
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white))
                              : Icon(_playback.wantsPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow),
                          onPressed: enabled ? _togglePlaying : null),
                      IconButton(
                          key: const Key('r34-previous-episode'),
                          padding: const EdgeInsets.all(2),
                          constraints: constraints,
                          tooltip: '上一集'.tl,
                          icon: const Icon(Icons.skip_previous),
                          onPressed: !_selectingEpisode && previous != null
                              ? () => unawaited(_selectEpisode(previous))
                              : null),
                      IconButton(
                          key: const Key('r34-next-episode'),
                          padding: const EdgeInsets.all(2),
                          constraints: constraints,
                          tooltip: '下一集'.tl,
                          icon: const Icon(Icons.skip_next),
                          onPressed: !_selectingEpisode && next != null
                              ? () => unawaited(_selectEpisode(next))
                              : null),
                      IconButton(
                          key: const Key('r34-volume'),
                          padding: const EdgeInsets.all(2),
                          constraints: constraints,
                          tooltip: (_playback.volume == 0 ? '取消静音' : '静音').tl,
                          icon: Icon(_playback.volume == 0
                              ? Icons.volume_off
                              : Icons.volume_up),
                          onPressed: enabled
                              ? () => unawaited(_playback
                                  .setVolume(_playback.volume == 0 ? 1 : 0))
                              : null),
                      Expanded(
                          child: Align(
                              alignment: Alignment.centerLeft,
                              child: SizedBox(
                                  width: _fullscreen ? 120 : (tight ? 88 : 96),
                                  child: Slider(
                                      key: const Key('r34-volume-slider'),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 12),
                                      value: _playback.volume,
                                      onChanged: enabled
                                          ? (volume) {
                                              _showControls();
                                              unawaited(
                                                  _playback.setVolume(volume));
                                            }
                                          : null)))),
                      IconButton(
                          key: const Key('r34-fullscreen'),
                          padding: const EdgeInsets.all(2),
                          constraints: constraints,
                          tooltip: (_fullscreen ? '退出全屏' : '全屏').tl,
                          icon: Icon(_fullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen),
                          onPressed: _toggleFullscreen),
                    ]);
                  }),
                ]))));
  }

  Widget _centerPlayPause() => Positioned.fill(
      child: Align(
          alignment: Alignment.center,
          child: Semantics(
              button: true,
              label: (_playback.wantsPlaying ? '暂停' : '播放').tl,
              child: Material(
                  color: Colors.black.withValues(alpha: 0.62),
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                      key: const Key('r34-center-play-pause'),
                      onTap: _togglePlaying,
                      onDoubleTap: _togglePlaying,
                      customBorder: const CircleBorder(),
                      child: SizedBox.square(
                          dimension: 76,
                          child: Icon(
                              _playback.wantsPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow,
                              color: Colors.white,
                              size: 38)))))));

  Widget _moreMenu() => PopupMenuButton<String>(
      key: const Key('r34-more'),
      tooltip: '更多'.tl,
      icon: const Icon(Icons.more_vert),
      onSelected: (option) {
        if (option == 'external') {
          unawaited(_openExternal());
        } else if (option == 'reload') {
          unawaited(_playback.load());
        } else if (option.startsWith('speed:')) {
          final speed = double.tryParse(option.substring('speed:'.length));
          if (speed != null) unawaited(_playback.setSpeed(speed));
        } else if (option.startsWith('quality:')) {
          final quality = option.substring('quality:'.length);
          if (quality != _playback.quality) {
            unawaited(_playback.load(quality: quality));
          }
        }
      },
      itemBuilder: (_) {
        final sources = (_playback.video ?? widget.video).sources;
        return [
          PopupMenuItem<String>(enabled: false, child: Text('倍速'.tl)),
          for (final speed in R34Playback.speeds)
            CheckedPopupMenuItem<String>(
                key: Key('r34-speed-$speed'),
                value: 'speed:$speed',
                checked: speed == _playback.speed,
                child: Text('${speed}x')),
          if (!_playback.isLocal && sources.isNotEmpty)
            PopupMenuItem<String>(enabled: false, child: Text('视频清晰度'.tl)),
          if (!_playback.isLocal)
            for (final source in sources)
              CheckedPopupMenuItem<String>(
                  key: Key('r34-quality-${source.label}'),
                  value: 'quality:${source.label}',
                  checked: source.label == _playback.quality,
                  child: Text(source.label)),
          PopupMenuItem(
              value: 'reload',
              child: ListTile(
                  leading: const Icon(Icons.refresh), title: Text('重载'.tl))),
          PopupMenuItem(
              key: const Key('r34-external-open'),
              value: 'external',
              enabled: !_openingExternal,
              child: ListTile(
                  leading: const Icon(Icons.open_in_new),
                  title: Text('外部打开'.tl))),
        ];
      });

  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(),
          textTheme: Theme.of(context)
              .textTheme
              .apply(bodyColor: Colors.white, displayColor: Colors.white),
          iconTheme: const IconThemeData(color: Colors.white),
          scaffoldBackgroundColor: Colors.black),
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
            extendBody: _fullscreen,
            resizeToAvoidBottomInset: false,
            appBar: _fullscreen
                ? null
                : AppBar(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                    surfaceTintColor: Colors.transparent,
                    title: Text(widget.video.title,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: Colors.black, fontSize: 8, height: 1.2),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    actions: [_moreMenu()]),
            body: _fullscreen
                ? Stack(fit: StackFit.expand, children: [
                    _scene(),
                    if (_holdingSpeed)
                      const Positioned(
                          top: 64,
                          left: 0,
                          right: 0,
                          child: Center(
                              child: Text('2.0x',
                                  style: TextStyle(color: Colors.white)))),
                    if (_controlsVisible)
                      Positioned(
                          left: 0, right: 0, bottom: 0, child: _controls()),
                    if ((_controlsVisible || !_playback.wantsPlaying) &&
                        _enabled &&
                        !_playback.value.isBuffering &&
                        !_selectingEpisode)
                      _centerPlayPause(),
                    if (_controlsVisible)
                      Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SafeArea(
                              bottom: false,
                              child: Row(children: [
                                IconButton(
                                    tooltip: '退出全屏'.tl,
                                    onPressed: _toggleFullscreen,
                                    icon: const Icon(Icons.arrow_back)),
                                Expanded(
                                    child: Text(widget.video.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 8, height: 1.2))),
                                _moreMenu(),
                              ]))),
                  ])
                : Stack(fit: StackFit.expand, children: [
                    _scene(),
                    if (_holdingSpeed)
                      const Positioned(
                          top: 64,
                          left: 0,
                          right: 0,
                          child: Center(
                              child: Text('2.0x',
                                  style: TextStyle(color: Colors.white)))),
                    if ((_controlsVisible || !_playback.wantsPlaying) &&
                        _enabled &&
                        !_playback.value.isBuffering &&
                        !_selectingEpisode)
                      _centerPlayPause(),
                    if (_controlsVisible)
                      Positioned(
                          left: 0, right: 0, bottom: 0, child: _controls()),
                  ]),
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

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:video_player/video_player.dart';

class MissAvOfflinePlayer extends StatefulWidget {
  const MissAvOfflinePlayer(
      {required this.path, required this.title, super.key});
  final String path, title;
  @override
  State<MissAvOfflinePlayer> createState() => _MissAvOfflinePlayerState();
}

class _MissAvOfflinePlayerState extends State<MissAvOfflinePlayer> {
  late final _player = VideoPlayerController.file(File(widget.path));
  late final VideoPlayerPreferences _preferences;
  String? _error;
  bool _fullscreen = false, _controlsVisible = true;
  final _transform = TransformationController();
  Timer? _hideControls;
  Offset? _lastDoubleTap;
  @override
  void initState() {
    super.initState();
    _player.addListener(_changed);
    _scheduleControlsHide();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      _preferences = await VideoPlayerPreferences.load();
      if (!mounted) return;
      await _player.initialize().timeout(const Duration(seconds: 25));
      if (!mounted) return;
      await _player.setVolume(_preferences.volume);
      if (!mounted) return;
      await _player.setPlaybackSpeed(_preferences.speed ?? 1);
      if (mounted) await _player.play();
    } catch (_) {
      if (mounted) setState(() => _error = '离线视频加载失败');
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _toggle() =>
      unawaited(_player.value.isPlaying ? _player.pause() : _player.play());

  void _toggleMute() {
    _showControls();
    _preferences
        .saveVolume(_preferences.muted ? _preferences.audibleVolume : 0);
    unawaited(_player.setVolume(_preferences.volume));
  }

  Widget _speedMenu() => PopupMenuButton<double>(
      tooltip: '倍速',
      icon: const Icon(Icons.speed, color: Colors.white),
      onSelected: (speed) {
        _showControls();
        _preferences.saveSpeed(speed);
        unawaited(_player.setPlaybackSpeed(speed));
      },
      itemBuilder: (_) => [
            for (final speed in VideoPlayerPreferences.speeds)
              CheckedPopupMenuItem(
                  value: speed,
                  checked: _player.value.playbackSpeed == speed,
                  child: Text('${speed}x')),
          ]);

  void _scheduleControlsHide() {
    _hideControls?.cancel();
    _hideControls = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  void _showControls() {
    setState(() => _controlsVisible = true);
    _scheduleControlsHide();
  }

  void _toggleFullscreen() {
    setState(() {
      _fullscreen = !_fullscreen;
      _transform.value = Matrix4.identity();
      _controlsVisible = true;
    });
    _showControls();
    unawaited(SystemChrome.setPreferredOrientations(_fullscreen
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : DeviceOrientation.values));
    unawaited(SystemChrome.setEnabledSystemUIMode(
        _fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge));
  }

  void _seek(int seconds) {
    final target = _player.value.position + Duration(seconds: seconds);
    unawaited(_player.seekTo(target < Duration.zero
        ? Duration.zero
        : target > _player.value.duration
            ? _player.value.duration
            : target));
  }

  @override
  void dispose() {
    _hideControls?.cancel();
    _transform.dispose();
    _player.removeListener(_changed);
    unawaited(_player.dispose());
    if (_fullscreen) {
      unawaited(
          SystemChrome.setPreferredOrientations(DeviceOrientation.values));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final initialized = _player.value.isInitialized;
    final isPlaying = _player.value.isPlaying;
    return PopScope(
        canPop: !_fullscreen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _fullscreen) _toggleFullscreen();
        },
        child: Scaffold(
            backgroundColor: Colors.black,
            appBar: _fullscreen
                ? null
                : AppBar(
                    title: Text(widget.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
            body: SafeArea(
                top: !_fullscreen,
                bottom: !_fullscreen,
                child: Stack(fit: StackFit.expand, children: [
                  if (_error != null)
                    Center(
                        child: Text(_error!,
                            style: const TextStyle(color: Colors.white)))
                  else if (!initialized)
                    const Center(child: CircularProgressIndicator())
                  else
                    LayoutBuilder(builder: (context, constraints) {
                      final size = constraints.biggest;
                      return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            if (_controlsVisible) {
                              _hideControls?.cancel();
                              setState(() => _controlsVisible = false);
                            } else {
                              _showControls();
                            }
                          },
                          onDoubleTapDown: (details) =>
                              _lastDoubleTap = details.localPosition,
                          onDoubleTap: () => _doubleTapIn(size),
                          child: Stack(fit: StackFit.expand, children: [
                            Center(
                                child: InteractiveViewer(
                                    transformationController: _transform,
                                    minScale: 1,
                                    maxScale: 5.0,
                                    scaleEnabled: true,
                                    panEnabled:
                                        _transform.value.getMaxScaleOnAxis() >
                                            1,
                                    child: AspectRatio(
                                        aspectRatio: _player.value.aspectRatio,
                                        child: VideoPlayer(_player)))),
                            if (_controlsVisible || !isPlaying)
                              _buildCenterToggle(isPlaying),
                          ]));
                    }),
                  if (_controlsVisible && initialized)
                    Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Material(
                            color: Colors.black.withValues(alpha: .72),
                            child: SafeArea(
                                top: false,
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      VideoProgressIndicator(_player,
                                          allowScrubbing: true,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16, vertical: 8),
                                          colors: VideoProgressColors(
                                              playedColor: Theme.of(context)
                                                  .colorScheme
                                                  .primary)),
                                      Row(children: [
                                        IconButton(
                                            color: Colors.white,
                                            tooltip: '后退 10 秒',
                                            onPressed: () => _seek(-10),
                                            icon: const Icon(Icons.replay_10)),
                                        IconButton(
                                            color: Colors.white,
                                            tooltip: isPlaying ? '暂停' : '播放',
                                            onPressed: _toggle,
                                            icon: Icon(isPlaying
                                                ? Icons.pause
                                                : Icons.play_arrow)),
                                        IconButton(
                                            color: Colors.white,
                                            tooltip: '前进 10 秒',
                                            onPressed: () => _seek(10),
                                            icon: const Icon(Icons.forward_10)),
                                        const Spacer(),
                                        IconButton(
                                            tooltip: _preferences.muted
                                                ? '取消静音'
                                                : '静音',
                                            color: Colors.white,
                                            onPressed: _toggleMute,
                                            icon: Icon(_preferences.muted
                                                ? Icons.volume_off
                                                : Icons.volume_up)),
                                        _speedMenu(),
                                        IconButton(
                                            tooltip:
                                                _fullscreen ? '退出全屏' : '全屏',
                                            color: Colors.white,
                                            onPressed: _toggleFullscreen,
                                            icon: Icon(_fullscreen
                                                ? Icons.fullscreen_exit
                                                : Icons.fullscreen)),
                                      ])
                                    ]))))
                ]))));
  }

  void _doubleTapIn(Size size) {
    final point = _lastDoubleTap;
    if (point == null) return;
    if (point.dx < size.width / 5) {
      _seek(-10);
    } else if (point.dx > size.width * 4 / 5) {
      _seek(10);
    } else if ((point.dx - size.width / 2).abs() <= 44 &&
        (point.dy - size.height / 2).abs() <= 44) {
      _toggle();
    } else {
      setState(() {
        _transform.value = _transform.value.getMaxScaleOnAxis() > 1
            ? Matrix4.identity()
            : Matrix4.identity()
          ..translateByDouble(-size.width * .25, -size.height * .25, 0, 1)
          ..scaleByDouble(2.0, 2.0, 1, 1);
      });
    }
    _showControls();
  }

  Widget _buildCenterToggle(bool isPlaying) => Center(
        child: Semantics(
          button: true,
          label: isPlaying ? '暂停' : '播放',
          child: Material(
            color: Colors.black.withValues(alpha: .62),
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: _toggle,
              onDoubleTap: _toggle,
              customBorder: const CircleBorder(),
              child: SizedBox.square(
                dimension: 76,
                child: Icon(
                  isPlaying ? Icons.pause : Icons.play_arrow,
                  color: Colors.white,
                  size: 38,
                ),
              ),
            ),
          ),
        ),
      );
}

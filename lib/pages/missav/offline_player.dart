import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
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
  String? _error;
  @override
  void initState() {
    super.initState();
    _player.addListener(_changed);
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _player.initialize().timeout(const Duration(seconds: 25));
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
    _player.removeListener(_changed);
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
          title:
              Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: SafeArea(
          child: Column(children: [
        Expanded(
            child: Center(
                child: _error != null
                    ? Text(_error!, style: const TextStyle(color: Colors.white))
                    : !_player.value.isInitialized
                        ? const CircularProgressIndicator()
                        : GestureDetector(
                            onDoubleTap: _toggle,
                            child: AspectRatio(
                                aspectRatio: _player.value.aspectRatio,
                                child: VideoPlayer(_player))))),
        if (_player.value.isInitialized) ...[
          VideoProgressIndicator(_player,
              allowScrubbing: true,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              colors: VideoProgressColors(
                  playedColor: Theme.of(context).colorScheme.primary)),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
                color: Colors.white,
                tooltip: '后退 10 秒',
                onPressed: () => _seek(-10),
                icon: const Icon(Icons.replay_10)),
            IconButton(
                color: Colors.white,
                tooltip: _player.value.isPlaying ? '暂停' : '播放',
                onPressed: _toggle,
                icon: Icon(
                    _player.value.isPlaying ? Icons.pause : Icons.play_arrow)),
            IconButton(
                color: Colors.white,
                tooltip: '前进 10 秒',
                onPressed: () => _seek(10),
                icon: const Icon(Icons.forward_10)),
          ]),
        ],
      ])));
}

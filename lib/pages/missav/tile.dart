import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:video_player/video_player.dart';

import 'video_page.dart';

Map<String, String> get missAvImageHeaders => {
      'User-Agent':
          ComicSource.find(missavKey)?.data['userAgent'] as String? ?? webUA,
      'Referer': '${MissAvVideoUrl.baseUrl}/',
    };

final _activeMissAvCards = <_MissAvVideoCardState>{};

Future<void> stopMissAvPreview() async {
  await Future.wait(_activeMissAvCards.toList().map((card) => card._stop()));
}

class MissAvVideoTile extends ComicTile {
  const MissAvVideoTile(
      {required this.video, this.addonMenuOptions, super.key});
  final MissAvVideoBrief video;
  @override
  bool get videoTile => true;
  @override
  final List<ComicTileMenuOption>? addonMenuOptions;
  @override
  String get title => video.title;
  @override
  String get subTitle => video.id;
  @override
  String get description => video.info;
  @override
  String? get badge => video.duration.isEmpty ? null : video.duration;
  @override
  String get comicID => video.id;
  @override
  Widget get image => video.cover.isEmpty
      ? const ColoredBox(
          color: Colors.black12,
          child: Center(child: Icon(Icons.movie_outlined)))
      : VideoCover(
          image: CachedImageProvider(video.cover, headers: missAvImageHeaders));
  @override
  FavoriteItem? get favoriteItem => FavoriteItem(
      target: video.id,
      name: video.title,
      coverPath: video.cover,
      author: '',
      type: FavoriteType(missavSourceId),
      tags: const []);
  @override
  void onTap_() {
    App.mainNavigatorKey?.currentContext?.to(() => MissAvVideoPage(
        id: video.url,
        cover: video.cover,
        previewUrl: video.previewUrl,
        previewMimeType: video.previewMimeType));
  }
}

/// Shared landscape card for MissAV lists.
///
/// Uses the same [VideoLandscapeCard] surface as the other video sources while
/// keeping MissAV-only affordances: inline preview playback (video or GIF) and
/// the remove-from-favorites action.
class MissAvVideoCard extends StatefulWidget {
  const MissAvVideoCard(
      {required this.video,
      required this.onOpen,
      this.onRemove,
      this.removing = false,
      super.key});

  final MissAvVideoBrief video;
  final VoidCallback onOpen;
  final ValueChanged<MissAvVideoBrief>? onRemove;
  final bool removing;

  @override
  State<MissAvVideoCard> createState() => _MissAvVideoCardState();
}

class _MissAvVideoCardState extends State<MissAvVideoCard> {
  VideoPlayerController? _controller;
  bool _loading = false;
  bool _previewing = false;

  MissAvVideoBrief get _video => widget.video;

  bool get _isGif {
    final mime = _video.previewMimeType?.toLowerCase();
    final path =
        Uri.tryParse(_video.previewUrl ?? '')?.path.toLowerCase() ?? '';
    return mime == 'image/gif' || path.endsWith('.gif');
  }

  @override
  void didUpdateWidget(MissAvVideoCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.id != _video.id ||
        oldWidget.video.previewUrl != _video.previewUrl) {
      unawaited(_stop());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) unawaited(_stop());
  }

  @override
  void dispose() {
    _activeMissAvCards.remove(this);
    unawaited(_stop(notify: false));
    super.dispose();
  }

  Future<void> _stop({bool notify = true}) async {
    _activeMissAvCards.remove(this);
    final controller = _controller;
    _controller = null;
    if (notify && mounted) {
      setState(() {
        _previewing = false;
        _loading = false;
      });
    } else {
      _previewing = false;
      _loading = false;
    }
    await controller?.dispose();
  }

  Future<void> _toggle() async {
    final url = _video.previewUrl;
    if (url == null || url.isEmpty) return;
    if (_previewing) {
      await _stop();
      return;
    }
    _activeMissAvCards.add(this);
    if (_isGif) {
      setState(() {
        _previewing = true;
        _loading = false;
      });
      return;
    }
    final controller = VideoPlayerController.networkUrl(Uri.parse(url),
        httpHeaders: missAvImageHeaders,
        // Muting alone does not prevent Android from taking audio focus.
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    setState(() {
      _controller = controller;
      _previewing = true;
      _loading = true;
    });
    try {
      await controller.initialize();
      await controller.setVolume(0);
      await controller.setLooping(true);
      await controller.play();
      if (!mounted || !identical(_controller, controller)) return;
      setState(() => _loading = false);
    } catch (_) {
      if (identical(_controller, controller)) await _stop();
    }
  }

  Widget _cover(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final previewUrl = _video.previewUrl;
    final controller = _controller;
    final initialized = controller?.value.isInitialized == true;
    return Stack(fit: StackFit.expand, children: [
      if (_previewing && _isGif && previewUrl != null)
        VideoCover(
            image: CachedImageProvider(previewUrl, headers: missAvImageHeaders),
            shrinkToFit: false)
      else if (_previewing && initialized)
        FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(
                size: controller!.value.size, child: VideoPlayer(controller)))
      else if (_video.cover.isNotEmpty)
        VideoCover(
            image:
                CachedImageProvider(_video.cover, headers: missAvImageHeaders),
            shrinkToFit: false)
      else
        ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: const Icon(Icons.movie_outlined)),
      if (_loading)
        const Center(
            child: SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2))),
      if (previewUrl != null && previewUrl.isNotEmpty)
        Positioned(
            left: 2,
            top: 2,
            child: IconButton(
                key: ValueKey('missav-preview-${_video.id}'),
                tooltip: _previewing ? '停止预览' : '播放预览',
                onPressed: () => unawaited(_toggle()),
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 48, height: 48),
                icon: SizedBox.square(
                    key: ValueKey('missav-preview-visual-${_video.id}'),
                    dimension: 24,
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: scheme.secondaryContainer),
                        child: Icon(_previewing ? Icons.stop : Icons.play_arrow,
                            size: 19))))),
      if (widget.onRemove != null)
        Positioned(
            right: 4,
            top: 4,
            child: IconButton.filledTonal(
                key: ValueKey('missav-remove-${_video.id}'),
                tooltip: '取消收藏',
                iconSize: 18,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 36, height: 36),
                onPressed:
                    widget.removing ? null : () => widget.onRemove!(_video),
                icon: widget.removing
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.bookmark_remove_outlined))),
    ]);
  }

  @override
  Widget build(BuildContext context) => VideoLandscapeCard(
        key: ValueKey('missav-video-${_video.id}'),
        title: _video.title,
        subtitle: _video.id.toUpperCase(),
        coverUrl: _video.cover,
        headers: missAvImageHeaders,
        durationLabel: _video.duration.isEmpty ? null : _video.duration,
        coverChild: _cover(context),
        onTap: widget.onOpen,
      );
}

class MissAvGrid extends StatefulWidget {
  const MissAvGrid(
      {required this.videos,
      this.onReturn,
      this.onRemove,
      this.removingId,
      super.key});
  final List<MissAvVideoBrief> videos;
  final VoidCallback? onReturn;
  final ValueChanged<MissAvVideoBrief>? onRemove;
  final String? removingId;

  @override
  State<MissAvGrid> createState() => _MissAvGridState();
}

class _MissAvGridState extends State<MissAvGrid> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _openVideo(MissAvVideoBrief video) async {
    await stopMissAvPreview();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvVideoPage(
            id: video.url,
            cover: video.cover,
            previewUrl: video.previewUrl,
            previewMimeType: video.previewMimeType)));
    if (mounted) widget.onReturn?.call();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SliverLayoutBuilder(builder: (context, constraints) {
        final hideBlocked = appdata.appSettings.fullyHideBlockedWorks;
        final visible = hideBlocked
            ? widget.videos.where((video) => isBlocked(video) == null).toList()
            : widget.videos;
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final columns = videoListColumns();
        final width =
            (constraints.crossAxisExtent - 16 * (columns - 1)) / columns;
        return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: width * 9 / 16 + 72 * scale,
                crossAxisSpacing: 16,
                mainAxisSpacing: 12),
            itemCount: visible.length,
            itemBuilder: (context, i) {
              final blocked = isBlocked(visible[i]);
              if (blocked != null) {
                return Center(child: Text('${'屏蔽'.tl}: $blocked'));
              }
              final video = visible[i];
              return MissAvVideoCard(
                video: video,
                onOpen: () => unawaited(_openVideo(video)),
                onRemove: widget.onRemove,
                removing: widget.removingId == video.id,
              );
            });
      });
}

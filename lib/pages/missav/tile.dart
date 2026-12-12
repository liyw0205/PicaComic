import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:video_player/video_player.dart';

import 'video_page.dart';

Map<String, String> get missAvImageHeaders => {
      'User-Agent':
          ComicSource.find(missavKey)?.data['userAgent'] as String? ?? webUA,
      'Referer': '${MissAvVideoUrl.baseUrl}/',
    };

_MissAvGridState? _activeMissAvGrid;

Future<void> stopMissAvPreview() async {
  await _activeMissAvGrid?._stopPreview();
}

class MissAvVideoTile extends ComicTile {
  const MissAvVideoTile(
      {required this.video, this.addonMenuOptions, super.key});
  final MissAvVideoBrief video;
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
  Widget get image => AnimatedImage(
      image: CachedImageProvider(video.cover, headers: missAvImageHeaders),
      fit: BoxFit.cover);
  @override
  FavoriteItem? get favoriteItem => FavoriteItem(
      target: video.id,
      name: video.title,
      coverPath: video.cover,
      author: '',
      type: FavoriteType(missavKey.hashCode),
      tags: const []);
  @override
  void onTap_() {
    App.mainNavigatorKey?.currentContext
        ?.to(() => MissAvVideoPage(id: video.url, cover: video.cover));
  }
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
  String? _previewId;
  VideoPlayerController? _previewController;
  bool _previewLoading = false;
  int _previewGeneration = 0;

  bool _isGif(MissAvVideoBrief video) {
    final mime = video.previewMimeType?.toLowerCase();
    final path = Uri.tryParse(video.previewUrl ?? '')?.path.toLowerCase() ?? '';
    return mime == 'image/gif' || path.endsWith('.gif');
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(MissAvGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_previewId != null &&
        !widget.videos.any((video) => video.id == _previewId)) {
      unawaited(_stopPreview());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_stopPreview());
  }

  Future<void> _togglePreview(MissAvVideoBrief video) async {
    final url = video.previewUrl;
    if (url == null || url.isEmpty) return;
    if (_previewId == video.id) {
      await _stopPreview();
      return;
    }
    final activeGrid = _activeMissAvGrid;
    if (activeGrid != null) {
      unawaited(activeGrid._stopPreview().catchError((Object error) {
        debugPrint('MissAV preview disposal failed');
      }));
    }
    final generation = ++_previewGeneration;
    setState(() {
      _previewId = video.id;
      _previewLoading = !_isGif(video);
    });
    _activeMissAvGrid = this;
    if (!mounted || generation != _previewGeneration || _isGif(video)) return;

    final controller =
        VideoPlayerController.networkUrl(Uri.parse(url), httpHeaders: {
      'User-Agent':
          ComicSource.find(missavKey)?.data['userAgent'] as String? ?? webUA,
      'Referer': '${MissAvVideoUrl.baseUrl}/',
    });
    _previewController = controller;
    try {
      await controller.initialize().timeout(const Duration(seconds: 12));
      if (!mounted || generation != _previewGeneration) {
        await controller.dispose();
        return;
      }
      await controller.setLooping(true);
      await controller.setVolume(0);
      await controller.play();
      if (!mounted || generation != _previewGeneration) return;
      setState(() => _previewLoading = false);
    } catch (_) {
      if (mounted && generation == _previewGeneration) {
        _previewController = null;
        if (identical(_activeMissAvGrid, this)) _activeMissAvGrid = null;
        setState(() {
          _previewId = null;
          _previewLoading = false;
        });
      }
      await controller.dispose();
    }
  }

  Future<void> _stopPreview() async {
    if (_previewId == null && _previewController == null && !_previewLoading)
      return;
    ++_previewGeneration;
    final controller = _previewController;
    _previewController = null;
    if (identical(_activeMissAvGrid, this)) _activeMissAvGrid = null;
    if (mounted) {
      setState(() {
        _previewId = null;
        _previewLoading = false;
      });
    }
    if (controller != null) await controller.dispose();
  }

  Future<void> _openVideo(MissAvVideoBrief video) async {
    await _stopPreview();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvVideoPage(id: video.url, cover: video.cover)));
    if (mounted) widget.onReturn?.call();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_previewGeneration;
    final controller = _previewController;
    _previewController = null;
    if (identical(_activeMissAvGrid, this)) _activeMissAvGrid = null;
    if (controller != null) unawaited(controller.dispose());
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
        final columns =
            (constraints.crossAxisExtent / (180 * scale)).floor().clamp(1, 6);
        final width =
            (constraints.crossAxisExtent - 16 * (columns - 1)) / columns;
        return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: width * 9 / 16 + 76 * scale,
                crossAxisSpacing: 16,
                mainAxisSpacing: 12),
            itemCount: visible.length,
            itemBuilder: (context, i) {
              final blocked = isBlocked(visible[i]);
              if (blocked != null) {
                return Center(child: Text('${'屏蔽'.tl}: $blocked'));
              }
              final video = visible[i];
              final previewing = _previewId == video.id;
              final previewUrl = video.previewUrl;
              final previewController = previewing ? _previewController : null;
              return InkWell(
                  key: ValueKey('missav-video-${video.id}'),
                  onTap: () => unawaited(_openVideo(video)),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AspectRatio(
                            aspectRatio: 16 / 9,
                            child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Stack(fit: StackFit.expand, children: [
                                  if (previewing && _isGif(video))
                                    ThumbnailImage(
                                        image: CachedImageProvider(previewUrl!,
                                            headers: missAvImageHeaders),
                                        fit: BoxFit.cover)
                                  else if (previewing &&
                                      previewController?.value.isInitialized ==
                                          true)
                                    Positioned.fill(
                                        child: FittedBox(
                                            fit: BoxFit.cover,
                                            child: SizedBox(
                                                width: previewController!
                                                    .value.size.width,
                                                height: previewController
                                                    .value.size.height,
                                                child: VideoPlayer(
                                                    previewController))))
                                  else if (video.cover.isNotEmpty)
                                    ThumbnailImage(
                                        image: CachedImageProvider(video.cover,
                                            headers: missAvImageHeaders),
                                        fit: BoxFit.cover)
                                  else
                                    const ColoredBox(
                                        color: Colors.black12,
                                        child: Icon(Icons.movie_outlined)),
                                  if (_previewLoading && previewing)
                                    const Center(
                                        child: CircularProgressIndicator()),
                                  if (previewUrl?.isNotEmpty == true)
                                    Positioned(
                                        left: 4,
                                        top: 4,
                                        child: IconButton(
                                            key: ValueKey(
                                                'missav-preview-${video.id}'),
                                            tooltip:
                                                previewing ? '停止预览' : '播放预览',
                                            onPressed: () => unawaited(
                                                _togglePreview(video)),
                                            padding: const EdgeInsets.all(12),
                                            constraints: const BoxConstraints.tightFor(
                                                width: 48, height: 48),
                                            icon: SizedBox.square(
                                                key: ValueKey(
                                                    'missav-preview-visual-${video.id}'),
                                                dimension: 24,
                                                child: DecoratedBox(
                                                    decoration: BoxDecoration(
                                                        shape: BoxShape.circle,
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .secondaryContainer),
                                                    child: Icon(
                                                        previewing ? Icons.stop : Icons.play_arrow,
                                                        size: 12))))),
                                  if (video.duration.isNotEmpty)
                                    Positioned(
                                        right: 4,
                                        bottom: 4,
                                        child: ColoredBox(
                                            color: Colors.black87,
                                            child: Padding(
                                                padding:
                                                    const EdgeInsets.all(3),
                                                child: Text(video.duration,
                                                    style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 11))))),
                                  if (widget.onRemove != null)
                                    Positioned(
                                        right: 4,
                                        top: 4,
                                        child: IconButton.filledTonal(
                                            key: ValueKey(
                                                'missav-remove-${video.id}'),
                                            tooltip: '取消收藏',
                                            onPressed: widget.removingId != null
                                                ? null
                                                : () => widget.onRemove!(video),
                                            icon: widget.removingId == video.id
                                                ? const SizedBox.square(
                                                    dimension: 20,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2))
                                                : const Icon(Icons
                                                    .bookmark_remove_outlined))),
                                ]))),
                        const SizedBox(height: 6),
                        Text(video.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium),
                        Text(video.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall),
                      ]));
            });
      });
}

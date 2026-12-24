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

final _activeMissAvGrids = <_MissAvGridState>{};

Future<void> stopMissAvPreview() async {
  await Future.wait(
      _activeMissAvGrids.toList().map((grid) => grid._stopPreview()));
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
      : AnimatedImage(
          image: CachedImageProvider(video.cover, headers: missAvImageHeaders),
          cacheWidth: 480,
          fit: BoxFit.cover);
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

class _MissAvPreview {
  _MissAvPreview(this.url, this.controller);
  final String url;
  final VideoPlayerController? controller;
  bool loading = true;
  Future<void>? _disposal;

  Future<void> dispose() =>
      _disposal ??= controller?.dispose() ?? Future.value();
}

class _MissAvGridState extends State<MissAvGrid> with WidgetsBindingObserver {
  final _previews = <String, _MissAvPreview>{};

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
    for (final entry in _previews.entries.toList()) {
      if (!widget.videos.any((video) =>
          video.id == entry.key && video.previewUrl == entry.value.url)) {
        unawaited(_stopPreview(entry.key));
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_stopPreview());
  }

  Future<void> _togglePreview(MissAvVideoBrief video) async {
    final url = video.previewUrl;
    if (url == null || url.isEmpty) return;
    if (_previews.containsKey(video.id)) {
      await _stopPreview(video.id);
      return;
    }
    final controller = _isGif(video)
        ? null
        : VideoPlayerController.networkUrl(Uri.parse(url),
            httpHeaders: missAvImageHeaders,
            // Muting alone does not prevent Android from taking audio focus.
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    final preview = _MissAvPreview(url, controller)
      ..loading = controller != null;
    setState(() => _previews[video.id] = preview);
    _activeMissAvGrids.add(this);
    bool current() => mounted && identical(_previews[video.id], preview);
    if (controller == null) return;
    try {
      await controller.initialize().timeout(const Duration(seconds: 12));
      if (!current()) {
        await preview.dispose();
        return;
      }
      await controller.setLooping(true);
      if (!current()) return;
      await controller.setVolume(0);
      if (!current()) return;
      await controller.play();
      if (current()) setState(() => preview.loading = false);
    } catch (_) {
      if (current()) {
        setState(() => _previews.remove(video.id));
        if (_previews.isEmpty) _activeMissAvGrids.remove(this);
      }
      await preview.dispose();
    }
  }

  Future<void> _stopPreview([String? id]) async {
    final previews = id == null
        ? _previews.values.toList()
        : [if (_previews[id] != null) _previews[id]!];
    if (previews.isEmpty) return;
    void clear() {
      if (id == null) {
        _previews.clear();
      } else {
        _previews.remove(id);
      }
    }

    if (mounted) {
      setState(clear);
    } else {
      clear();
    }
    if (_previews.isEmpty) _activeMissAvGrids.remove(this);
    await Future.wait(previews.map((preview) => preview.dispose()));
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
    final previews = _previews.values.toList();
    _previews.clear();
    _activeMissAvGrids.remove(this);
    for (final preview in previews) {
      unawaited(preview.dispose());
    }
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
            (constraints.crossAxisExtent / (180 * scale)).floor().clamp(2, 6);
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
              final preview = _previews[video.id];
              final previewing = preview != null;
              final previewUrl = video.previewUrl;
              final previewController = preview?.controller;
              final scheme = Theme.of(context).colorScheme;
              return Material(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('missav-video-${video.id}'),
                  onTap: () => unawaited(_openVideo(video)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (previewing && _isGif(video))
                              ThumbnailImage(
                                  image: CachedImageProvider(previewUrl!,
                                      headers: missAvImageHeaders),
                                  fit: BoxFit.cover)
                            else if (previewing &&
                                previewController?.value.isInitialized == true)
                              FittedBox(
                                  fit: BoxFit.cover,
                                  child: SizedBox(
                                      width:
                                          previewController!.value.size.width,
                                      height:
                                          previewController.value.size.height,
                                      child: VideoPlayer(previewController)))
                            else if (video.cover.isNotEmpty)
                              ThumbnailImage(
                                  image: CachedImageProvider(video.cover,
                                      headers: missAvImageHeaders),
                                  fit: BoxFit.cover)
                            else
                              ColoredBox(
                                  color: scheme.surfaceContainerHighest,
                                  child: const Icon(Icons.movie_outlined)),
                            if (preview?.loading == true)
                              const Center(child: CircularProgressIndicator()),
                            if (previewUrl?.isNotEmpty == true)
                              Positioned(
                                  left: 2,
                                  top: 2,
                                  child: IconButton(
                                      key: ValueKey(
                                          'missav-preview-${video.id}'),
                                      tooltip: previewing ? '停止预览' : '播放预览',
                                      onPressed: () =>
                                          unawaited(_togglePreview(video)),
                                      padding: EdgeInsets.zero,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 48, height: 48),
                                      icon: SizedBox.square(
                                          key: ValueKey(
                                              'missav-preview-visual-${video.id}'),
                                          dimension: 24,
                                          child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: scheme
                                                      .secondaryContainer),
                                              child: Icon(
                                                  previewing
                                                      ? Icons.stop
                                                      : Icons.play_arrow,
                                                  size: 19))))),
                            if (video.duration.isNotEmpty)
                              Positioned(
                                  right: 6,
                                  bottom: 6,
                                  child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.black
                                            .withValues(alpha: 0.68),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(video.duration,
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10.5)))),
                            if (widget.onRemove != null)
                              Positioned(
                                  right: 4,
                                  top: 4,
                                  child: IconButton.filledTonal(
                                      key:
                                          ValueKey('missav-remove-${video.id}'),
                                      tooltip: '取消收藏',
                                      iconSize: 18,
                                      padding: EdgeInsets.zero,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 36, height: 36),
                                      onPressed: widget.removingId != null
                                          ? null
                                          : () => widget.onRemove!(video),
                                      icon: widget.removingId == video.id
                                          ? const SizedBox.square(
                                              dimension: 18,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))
                                          : const Icon(
                                              Icons.bookmark_remove_outlined))),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(video.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13,
                                    height: 1.22,
                                    fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            Text(video.id.toUpperCase(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            });
      });
}

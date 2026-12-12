import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/tools/translations.dart';

import 'video_page.dart';

Map<String, String> get missAvImageHeaders => {
      'User-Agent':
          ComicSource.find(missavKey)?.data['userAgent'] as String? ?? webUA,
      'Referer': '${MissAvVideoUrl.baseUrl}/',
    };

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

class MissAvGrid extends StatelessWidget {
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
  Widget build(BuildContext context) =>
      SliverLayoutBuilder(builder: (context, constraints) {
        final hideBlocked = appdata.appSettings.fullyHideBlockedWorks;
        final visible = hideBlocked
            ? videos.where((video) => isBlocked(video) == null).toList()
            : videos;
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
              return InkWell(
                  key: ValueKey('missav-video-${visible[i].id}'),
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => MissAvVideoPage(
                            id: visible[i].url, cover: visible[i].cover)));
                    if (context.mounted) onReturn?.call();
                  },
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AspectRatio(
                            aspectRatio: 16 / 9,
                            child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Stack(fit: StackFit.expand, children: [
                                  if (visible[i].cover.isNotEmpty)
                                    ThumbnailImage(
                                        image: CachedImageProvider(
                                            visible[i].cover,
                                            headers: missAvImageHeaders),
                                        fit: BoxFit.cover)
                                  else
                                    const ColoredBox(
                                        color: Colors.black12,
                                        child: Icon(Icons.movie_outlined)),
                                  if (visible[i].duration.isNotEmpty)
                                    Positioned(
                                        right: 4,
                                        bottom: 4,
                                        child: ColoredBox(
                                            color: Colors.black87,
                                            child: Padding(
                                                padding:
                                                    const EdgeInsets.all(3),
                                                child: Text(visible[i].duration,
                                                    style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 11))))),
                                  if (onRemove != null)
                                    Positioned(
                                        right: 4,
                                        top: 4,
                                        child: IconButton.filledTonal(
                                            key: ValueKey(
                                                'missav-remove-${visible[i].id}'),
                                            tooltip: '取消收藏',
                                            onPressed: removingId != null
                                                ? null
                                                : () => onRemove!(visible[i]),
                                            icon: removingId == visible[i].id
                                                ? const SizedBox.square(
                                                    dimension: 20,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2))
                                                : const Icon(Icons
                                                    .bookmark_remove_outlined))),
                                ]))),
                        const SizedBox(height: 6),
                        Text(visible[i].title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium),
                        Text(visible[i].id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall),
                      ]));
            });
      });
}

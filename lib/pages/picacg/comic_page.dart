import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/comic_source/built_in/picacg.dart';
import 'package:pica_comic/components/chapter_download_panel.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/category_comics_page.dart';
import 'package:pica_comic/pages/picacg/comments_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/components/components.dart';
import '../../network/picacg_network/picacg_download_model.dart';
import '../comic_page.dart';

class PicacgComicPage extends BaseComicPage<ComicItem> {
  @override
  final String id;

  final String? _cover;

  const PicacgComicPage(this.id, this._cover, {super.key});

  @override
  String? get cover => _cover ?? data?.thumbUrl;

  @override
  ActionFunc? get onLike => () {
        network.likeOrUnlikeComic(id);
        data!.isLiked = !data!.isLiked;
        update();
      };

  @override
  String? get likeCount => data?.likes.toString();

  @override
  bool get isLiked => data!.isLiked;

  @override
  void openFavoritePanel() {
    favoriteComic(FavoriteComicWidget(
      havePlatformFavorite: picacg.isLogin,
      needLoadFolderData: false,
      folders: const {"Picacg": "Picacg"},
      initialFolder: data!.isFavourite ? null : "Picacg",
      favoriteOnPlatform: data!.isFavourite,
      localFavoriteItem: toLocalFavoriteItem(),
      setFavorite: (b) {
        if (favorite != b) {
          favorite = b;
          update();
        }
      },
      cancelPlatformFavorite: () async {
        var res = await network.favouriteOrUnfavouriteComic(id);
        if (res) {
          data!.isFavourite = false;
          return const Res(true);
        }
        return Res.error("网络错误".tl);
      },
      selectFolderCallback: (name, p) async {
        if (p == 0) {
          var res = await network.favouriteOrUnfavouriteComic(id);
          if (res) {
            data!.isFavourite = true;
            update();
            return const Res(true);
          } else {
            return Res.error("网络错误".tl);
          }
        } else {
          await LocalFavoritesManager().addComic(name, toLocalFavoriteItem());
          return const Res(true);
        }
      },
    ));
  }

  @override
  ActionFunc? get openComments => () => showComments(App.globalContext!, id);

  @override
  String? get commentsCount => data!.comments.toString();

  @override
  void download() {
    final logic =
        StateController.findOrNull<ComicPageLogic<ComicItem>>(tag: tag);
    final comic = logic?.data;
    if (logic == null || logic.isDisposed || comic == null) return;
    unawaited(_downloadComic(comic, App.globalContext!,
            isCurrent: () => !logic.isDisposed && identical(logic.data, comic))
        .catchError((Object error, StackTrace stack) {
      LogManager.addLog(LogLevel.error, 'UI',
          'Failed to prepare Picacg download: ${safeNetworkError(error)}\n$stack');
      if (App.globalContext?.mounted == true) {
        showToast(message: '无法读取下载状态，请重试'.tl);
      }
    }));
  }

  @override
  EpsData? get eps {
    return EpsData(
      data!.eps,
      (i) async {
        await History.findOrCreate(data!);
        App.globalTo(() => ComicReadingPage.picacg(
            id, i + 1, data!.eps, data!.title,
            chapterIds: data!.chapterIdsFor(data!.eps)));
      },
    );
  }

  @override
  String? get introduction => data?.description;

  @override
  Future<Res<ComicItem>> loadData() => network.getComicInfo(id);

  @override
  int? get pages => data?.pagesCount;

  @override
  ReadingData? get translationBook => data == null
      ? null
      : PicacgReadingData(data!.title, id, data!.eps,
          chapterIds: data!.chapterIdsFor(data!.eps));

  @override
  void read(History? history) {
    unawaited(_read(history));
  }

  Future<void> _read(History? history) async {
    final logic =
        StateController.findOrNull<ComicPageLogic<ComicItem>>(tag: tag);
    final comic = logic?.data;
    if (logic == null || logic.isDisposed || comic == null) return;
    try {
      history = await History.createIfNull(history, comic);
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "UI",
          "Failed to save PicACG reading history: ${safeNetworkError(error)}\n$stack");
      return;
    }
    if (logic.isDisposed ||
        !identical(logic.data, comic) ||
        App.globalContext?.mounted != true) {
      return;
    }
    App.globalTo(
      () => ComicReadingPage.picacg(
        comic.id,
        history!.ep,
        comic.eps,
        comic.title,
        initialPage: history.page,
        chapterIds: comic.chapterIdsFor(comic.eps),
      ),
    );
  }

  @override
  Widget recommendationBuilder(data) =>
      SliverGridComics(comics: data.recommendation, sourceKey: sourceKey);

  @override
  String get tag => "Picacg Comic Page $id";

  @override
  Map<String, List<String>>? get tags => {
        "作者".tl: data!.author.toList(),
        "汉化".tl: data!.chineseTeam.toList(),
        "分类".tl: data!.categories,
        "标签".tl: data!.tags
      };

  @override
  void tapOnTag(String tag, String key) {
    if (data!.categories.contains(tag)) {
      context.to(
        () => CategoryComicsPage(
          category: tag,
          categoryKey: "picacg",
        ),
      );
    } else if (data!.author == tag) {
      context.to(
        () => CategoryComicsPage(
          category: tag,
          param: "a",
          categoryKey: "picacg",
        ),
      );
    } else {
      context.to(
        () => SearchResultPage(
          keyword: tag,
          sourceKey: sourceKey,
        ),
      );
    }
  }

  @override
  ThumbnailsData? get thumbnailsCreator => null;

  @override
  String? get title => data?.title;

  @override
  Future<bool> loadFavorite(ComicItem data) async {
    return data.isFavourite ||
        (await LocalFavoritesManager().findWithModel(toLocalFavoriteItem()))
            .isNotEmpty;
  }

  @override
  Card? get uploaderInfo => Card(
        elevation: 0,
        color: context.colorScheme.inversePrimary,
        child: SizedBox(
          height: 60,
          child: Row(
            children: [
              Expanded(
                flex: 0,
                child: Avatar(
                  size: 50,
                  avatarUrl: data!.creator.avatarUrl,
                  frame: data!.creator.frameUrl,
                  couldBeShown: true,
                  name: data!.creator.name,
                  slogan: data!.creator.slogan,
                  level: data!.creator.level,
                ),
              ),
              Expanded(
                flex: 3,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(15, 10, 0, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        data!.creator.name,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      Text(
                          "${data!.time.substring(0, 10)} ${data!.time.substring(11, 19)}更新")
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  @override
  String get source => "Picacg";

  @override
  FavoriteItem toLocalFavoriteItem() => FavoriteItem(
        target: id,
        name: data!.title,
        coverPath: data!.thumbUrl,
        author: data!.author,
        type: FavoriteType.picacg,
        tags: data!.tags,
      );

  @override
  String get downloadedId => id;

  @override
  String get sourceKey => "picacg";
}

Future<void> _downloadComic(ComicItem comic, BuildContext context,
    {required bool Function() isCurrent}) async {
  final manager = DownloadManager();
  final snapshot = ComicItem.fromJson(comic.toJson());
  final eps = snapshot.eps;
  final chapterIds = snapshot.chapterIdsFor(eps);
  for (var i in manager.downloading) {
    if (i.id == snapshot.id) {
      showToast(message: "下载中".tl);
      return;
    }
  }
  if (!context.mounted || !isCurrent()) return;
  await showChapterDownloadPanel(
      context,
      ChapterDownloadPanel(
        chapters: eps,
        scope: PicacgReadingData(snapshot.title, snapshot.id, eps,
                chapterIds: chapterIds)
            .chapterReadScope,
        downloadId: snapshot.id,
        isCurrent: () =>
            context.mounted &&
            isCurrent() &&
            comic.id == snapshot.id &&
            listEquals(comic.eps, eps) &&
            listEquals(comic.chapterIds, snapshot.chapterIds),
        loadDownloaded: () async {
          if (!manager.isExists(snapshot.id)) return [];
          final stored = await manager.getComicOrNull(snapshot.id);
          if (stored is! DownloadedComic || stored.id != snapshot.id) {
            throw StateError('Downloaded comic identity mismatch');
          }
          return refreshPicacgDownloadedChapters(stored, eps,
                  chapterIds: chapterIds)
              .downloadedEps;
        },
        enqueue: (indexes) => manager.addPicDownload(snapshot, indexes),
      ));
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/jm.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/chapter_download_panel.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_image.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/translations.dart';

import '../../foundation/app.dart';
import '../../foundation/history.dart';
import '../../foundation/local_favorites.dart';
import '../../foundation/log.dart';
import '../../network/download.dart';
import '../../network/jm_network/jm_models.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/network_logging.dart';
import 'jm_comments_page.dart';

class JmComicPage extends BaseComicPage<JmComicInfo> {
  const JmComicPage(this.id, {super.key, this.comicCover});

  @override
  final String id;
  final String? comicCover;

  @override
  ActionFunc? get onLike => () {
        if (!data!.liked) {
          jmNetwork.likeComic(data!.id);
        }
        data!.liked = true;
        update();
      };

  @override
  bool get isLiked => data!.liked;

  @override
  String? get likeCount => data!.likes.toString().replaceLast("000", "K");

  @override
  void openFavoritePanel() {
    favoriteComic(FavoriteComicWidget(
      havePlatformFavorite: jm.isLogin,
      needLoadFolderData: true,
      multiFolder: true,
      setFavorite: (b) {
        if (favorite != b) {
          favorite = b;
          update();
        }
      },
      foldersLoader: () async {
        var res = await jmNetwork.getFolders();
        if (res.error) {
          return res;
        } else {
          var resData = <String, String>{"0": "全部收藏".tl};
          resData.addAll(res.data);
          return Res(resData);
        }
      },
      localFavoriteItem: toLocalFavoriteItem(),
      favoriteOnPlatform: data!.favorite,
      selectFolderCallback: (folder, page) async {
        if (page == 0) {
          var res = await jmNetwork.favorite(id, folder);
          if (res.success) {
            data!.favorite = true;
          }
          return res;
        } else {
          await LocalFavoritesManager().addComic(
            folder,
            toLocalFavoriteItem(),
          );
          return const Res(true);
        }
      },
      cancelPlatformFavorite: () async {
        var res = await jmNetwork.favorite(id, null);
        if (res.success) {
          data!.favorite = false;
        }
        return res;
      },
    ));
  }

  @override
  ActionFunc? get openComments => () {
        showComments(App.globalContext!, id, data!.comments);
      };

  @override
  String get cover =>
      comicCover?.isNotEmpty == true ? comicCover! : getJmCoverUrl(id);

  @override
  void download() {
    final logic =
        StateController.findOrNull<ComicPageLogic<JmComicInfo>>(tag: tag);
    final comic = logic?.data;
    if (logic == null || logic.isDisposed || comic == null) return;
    downloadComic(comic, App.globalContext!,
        isCurrent: () => !logic.isDisposed && identical(logic.data, comic));
  }

  String _getEpName(int index) {
    final epName = data!.epNames.elementAtOrNull(index);
    if (epName != null) {
      return epName;
    }
    var name = "第 @c 章".tlParams({"c": (index + 1).toString()});
    return name;
  }

  @override
  EpsData? get eps {
    return EpsData(
      List<String>.generate(
          data!.series.values.length, (index) => _getEpName(index)),
      (i) async {
        await History.findOrCreate(data!);
        App.globalTo(() => ComicReadingPage.jmComic(data!, i + 1));
      },
    );
  }

  @override
  String? get introduction => data!.description;

  @override
  Future<Res<JmComicInfo>> loadData() => JmNetwork().getComicInfo(id);

  @override
  int get loadRetryAttempts => 3;

  @override
  Duration get loadRetryDelay => const Duration(milliseconds: 350);

  @override
  int? get pages => null;

  @override
  Future<bool> loadFavorite(JmComicInfo data) async {
    return data.favorite ||
        (await LocalFavoritesManager().findWithModel(toLocalFavoriteItem()))
            .isNotEmpty;
  }

  @override
  ReadingData? get translationBook => data == null
      ? null
      : JmReadingData(
          data!.name, data!.id, data!.series.values.toList(), data!.epNames);

  @override
  void read(History? history) {
    unawaited(_read(history));
  }

  Future<void> _read(History? history) async {
    final logic =
        StateController.findOrNull<ComicPageLogic<JmComicInfo>>(tag: tag);
    final comic = logic?.data;
    if (logic == null || logic.isDisposed || comic == null) return;
    try {
      history = await History.createIfNull(history, comic);
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "UI",
          "Failed to save JM reading history: ${safeNetworkError(error)}\n$stack");
      return;
    }
    if (logic.isDisposed ||
        !identical(logic.data, comic) ||
        App.globalContext?.mounted != true) {
      return;
    }
    App.globalTo(
      () => ComicReadingPage.jmComic(
        comic,
        history!.ep,
        initialPage: history.page,
      ),
    );
  }

  @override
  Widget recommendationBuilder(JmComicInfo data) =>
      SliverGridComics(comics: data.relatedComics, sourceKey: 'jm');

  @override
  String get tag => "Jm ComicPage $id";

  @override
  Map<String, List<String>>? get tags => {
        "ID": "JM${data!.id}".toList(),
        "作者".tl: (data!.author.isEmpty) ? "未知".tl.toList() : data!.author,
        if (data!.works.isNotEmpty) "作品".tl: data!.works,
        if (data!.actors.isNotEmpty) "登场人物".tl: data!.actors,
        if (data!.tags.isNotEmpty) "标签".tl: data!.tags
      };

  @override
  void tapOnTag(String tag, String key) => context.to(() => SearchResultPage(
        keyword: tag,
        sourceKey: "jm",
      ));

  @override
  ThumbnailsData? get thumbnailsCreator => null;

  @override
  String? get title => data?.name;

  @override
  Card? get uploaderInfo => null;

  @override
  String get source => "禁漫天堂".tl;

  @override
  FavoriteItem toLocalFavoriteItem() => FavoriteItem.fromJmComic(JmComicBrief(
      id,
      data!.author.elementAtOrNull(0) ?? "",
      data!.name,
      data!.description, []));

  @override
  String get downloadedId => "jm${data!.id}";

  @override
  String get sourceKey => "jm";
}

void downloadComic(JmComicInfo comic, BuildContext context,
    {bool Function()? isCurrent}) {
  unawaited(_downloadComic(comic, context, isCurrent: isCurrent)
      .catchError((Object error, StackTrace stack) {
    LogManager.addLog(LogLevel.error, 'UI',
        'Failed to prepare JM download: ${safeNetworkError(error)}\n$stack');
    if (context.mounted) showToast(message: '无法读取下载状态，请重试'.tl);
  }));
}

Future<void> _downloadComic(JmComicInfo comic, BuildContext context,
    {bool Function()? isCurrent}) async {
  final manager = DownloadManager();
  final snapshot = JmComicInfo.fromMap(comic.toJson());
  final downloadId = 'jm${snapshot.id}';
  for (var i in manager.downloading) {
    if (i.id == downloadId) {
      showToast(message: "下载中".tl);
      return;
    }
  }

  List<String> eps = [];
  if (comic.series.isEmpty) {
    eps.add("第1章".tl);
  } else {
    eps = List<String>.generate(comic.series.length,
        (index) => "第 @c 章".tlParams({"c": (index + 1).toString()}));
  }

  refreshJmDownloadedChapters(DownloadedJmComic(snapshot, null, []), snapshot);
  if (!context.mounted || isCurrent?.call() == false) return;
  await showChapterDownloadPanel(
      context,
      ChapterDownloadPanel(
        chapters: eps,
        scope: JmReadingData(
                snapshot.name,
                snapshot.id,
                snapshot.series.isEmpty
                    ? [snapshot.id]
                    : snapshot.series.values.toList(),
                snapshot.epNames)
            .chapterReadScope,
        downloadId: downloadId,
        isCurrent: () =>
            context.mounted &&
            isCurrent?.call() != false &&
            comic.id == snapshot.id &&
            listEquals(
                comic.series.keys.toList(), snapshot.series.keys.toList()) &&
            listEquals(comic.series.values.toList(),
                snapshot.series.values.toList()) &&
            listEquals(comic.epNames, snapshot.epNames),
        loadDownloaded: () async {
          if (!manager.isExists(downloadId)) return [];
          final stored = await manager.getComicOrNull(downloadId);
          if (stored is! DownloadedJmComic) {
            throw StateError('Downloaded comic identity mismatch');
          }
          return refreshJmDownloadedChapters(stored, snapshot).downloadedEps;
        },
        enqueue: (indexes) => manager.addJmDownload(snapshot, indexes),
      ));
}

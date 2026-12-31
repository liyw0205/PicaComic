import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/comment_snapshots/download_identity.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_download_model.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/htmanga_network/ht_download_model.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/video_extra_download.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/pages/missav/offline_player.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/picacg/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/io_extensions.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/tools/pdf.dart';
import 'package:pica_comic/tools/cbz.dart';
import 'package:pica_comic/tools/cbz_export.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart'
    show showDownloadQueueSheet;
import 'package:pica_comic/components/app_update_tasks_section.dart';
import 'package:pica_comic/pages/ehentai/eh_gallery_page.dart';
import 'package:pica_comic/pages/hitomi/hitomi_comic_page.dart';
import 'package:pica_comic/pages/jm/jm_comic_page.dart';
import 'package:pica_comic/pages/nhentai/comic_page.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/eh_network/eh_download_model.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/components/components.dart';

import 'htmanga/ht_comic_page.dart';
import 'saved_comments_page.dart';

extension ReadComic on DownloadedItem {
  Future<void> read({int? ep}) async {
    final comic = this;
    if (comic is MissAvDownloadedVideo) {
      final root = DownloadManager().path;
      if (root == null) return;
      await Navigator.of(App.globalContext!).push(MaterialPageRoute<void>(
          builder: (_) => MissAvOfflinePlayer(
              path: comic.filePath(root), title: comic.name)));
    } else if (comic is R34DownloadedVideo) {
      await openR34VideoPlayer(App.globalContext!, comic.video,
          downloaded: comic, allowNetwork: false);
    } else if (comic is ExtraVideoDownloadedItem) {
      final root = DownloadManager().path;
      if (root == null) return;
      await Navigator.of(App.globalContext!).push(MaterialPageRoute<void>(
          builder: (_) => MissAvOfflinePlayer(
              path: comic.filePath(root), title: comic.name)));
    } else if (comic.type == DownloadType.picacg) {
      var history =
          await History.findOrCreate((comic as DownloadedComic).comicItem);
      App.globalTo(
        () => ComicReadingPage.picacg(
          comic.id,
          ep ?? history.ep,
          comic.eps,
          comic.name,
          initialPage: ep == null ? history.page : 0,
          chapterIds: comic.comicItem.chapterIdsFor(comic.eps),
        ),
      );
    } else if (comic.type == DownloadType.ehentai) {
      var history =
          await History.findOrCreate((comic as DownloadedGallery).gallery);
      App.globalTo(
        () => ComicReadingPage.ehentai(
          (comic).gallery,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.jm) {
      var history =
          await History.findOrCreate((comic as DownloadedJmComic).comic);
      App.globalTo(
        () => ComicReadingPage.jmComic(
          comic.comic,
          ep ?? history.ep,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.hitomi) {
      var history =
          await History.findOrCreate((comic as DownloadedHitomiComic).comic);
      App.globalTo(
        () => ComicReadingPage.hitomi(
          comic.comic,
          comic.link,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.htmanga) {
      var history =
          await History.findOrCreate((comic as DownloadedHtComic).comic);
      App.globalTo(
        () => ComicReadingPage.htmanga(
          comic.comic.id,
          comic.comic.title,
          initialPage: ep == null ? history.page : 0,
          initialEp: ep ?? history.ep,
          chapters: comic.comic.chapters,
        ),
      );
    } else if (comic.type == DownloadType.nhentai) {
      var nc = NhentaiComic(
          comic.id.replaceFirst("nhentai", ""),
          comic.name,
          comic.subTitle,
          (comic as NhentaiDownloadedComic).cover,
          {},
          false,
          [],
          [],
          "");
      var history = await History.findOrCreate(nc);
      App.globalTo(
        () => ComicReadingPage.nhentai(
          comic.id.replaceFirst("nhentai", ""),
          comic.title,
          initialPage: ep == null ? history.page : 0,
        ),
      );
    } else if (comic.type == DownloadType.other) {
      comic as CustomDownloadedItem;
      var data = ComicInfoData(
        name,
        subTitle,
        comic.cover,
        null,
        {},
        null,
        null,
        null,
        0,
        null,
        comic.sourceKey,
        comic.comicId,
      );
      var history = await History.findOrCreate(data);
      App.globalTo(
        () => ComicReadingPage(
          CustomReadingData(
            data.target,
            data.title,
            ComicSource.find(comic.sourceKey),
            comic.chapters,
            sourceKeyOverride: comic.sourceKey,
            downloadIdOverride: comic.id,
          ),
          ep == null ? history.page : 0,
          ep ?? history.ep,
        ),
      );
    }
  }
}

List<DownloadedItem> comicExportItems(Iterable<DownloadedItem> comics) =>
    comics.where((comic) => !comic.type.isVideo).toList();

class DownloadPageLogic extends StateController {
  ///是否正在加载
  bool loading = true;

  ///是否处于选择状态
  bool selecting = false;

  ///已选择的数量
  int selectedNum = 0;

  ///已选择的漫画
  var selected = <bool>[];

  ///已下载的漫画
  var comics = <DownloadedItem>[];

  var baseComics = <DownloadedItem>[];

  bool searchMode = false;

  bool searchInit = false;

  String keyword = "";
  String keyword_ = "";

  void change() {
    loading = !loading;
    try {
      update();
    } catch (e) {
      //忽视
    }
  }

  void find() {
    if (keyword == keyword_) {
      return;
    }
    keyword_ = keyword;
    comics.clear();
    if (keyword == "") {
      comics.addAll(baseComics);
    } else {
      for (var element in baseComics) {
        if (element.name.toLowerCase().contains(keyword) ||
            element.subTitle.toLowerCase().contains(keyword)) {
          comics.add(element);
        }
      }
    }
    resetSelected(comics.length);
  }

  @override
  void refresh() {
    searchMode = false;
    selecting = false;
    selectedNum = 0;
    selected.clear();
    comics.clear();
    change();
  }

  void resetSelected(int length) {
    selected = List.generate(length, (index) => false);
    selectedNum = 0;
  }

  void removeDeletedComics(Iterable<String> ids) {
    final deletedIds = ids.toSet();
    baseComics.removeWhere((comic) => deletedIds.contains(comic.id));
    comics = baseComics.toList();
    searchMode = false;
    selecting = false;
    keyword = "";
    keyword_ = "";
    resetSelected(comics.length);
    update();
  }
}

/// Runs the font download and turns Dio cancellation into a normal result.
///
/// A user-initiated cancellation is not a failed download and should not
/// surface an error toast from the page. Other Dio errors still propagate so
/// callers can report them consistently.
Future<bool> runFontDownload(
  Future<void> Function(CancelToken cancelToken) download,
  CancelToken cancelToken,
) async {
  try {
    await download(cancelToken);
    return true;
  } on DioException catch (error) {
    if (CancelToken.isCancel(error)) {
      return false;
    }
    rethrow;
  }
}

class DownloadPage extends StatelessWidget {
  const DownloadPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return StateBuilder<DownloadPageLogic>(
        init: DownloadPageLogic(),
        builder: (logic) {
          if (logic.loading) {
            Future.wait([
              getComics(logic),
              Future.delayed(const Duration(milliseconds: 300))
            ]).then((v) {
              logic.resetSelected(logic.comics.length);
              logic.change();
            });
            return const Scaffold(
              body: Center(
                child: CircularProgressIndicator(),
              ),
            );
          } else {
            return Scaffold(
              floatingActionButton: buildFAB(context, logic),
              body: SmoothCustomScrollView(
                slivers: [
                  buildAppbar(context, logic),
                  buildComics(context, logic)
                ],
              ),
            );
          }
        });
  }

  Widget buildComics(BuildContext context, DownloadPageLogic logic) {
    logic.find();
    final comics = logic.comics;
    return SliverMainAxisGroup(slivers: [
      const SliverToBoxAdapter(child: AppUpdateTasksSection()),
      SliverGrid(
        delegate: SliverChildBuilderDelegate(childCount: comics.length,
            (context, index) {
          return buildItem(context, logic, index);
        }),
        gridDelegate: SliverGridDelegateWithItemHeight(
          itemCount: comics.length,
          heightForIndex: (index, _) => comics[index].type.isVideo ? 104 : 164,
        ),
      ),
    ]);
  }

  Future<void> getComics(DownloadPageLogic logic) async {
    var order = '', direction = 'desc';
    switch (appdata.settings[26][0]) {
      case "0":
        order = 'time';
      case "1":
        order = 'title';
      case "2":
        order = 'subtitle';
      case "3":
        order = 'size';
      default:
        throw UnimplementedError();
    }
    if (appdata.settings[26][1] == "1") {
      direction = 'asc';
    }
    logic.comics = DownloadManager().getAll(order, direction);
    logic.baseComics = logic.comics.toList();
  }

  Future<void> export(DownloadPageLogic logic) async {
    final selectedComics = <DownloadedItem>[];
    for (int i = 0; i < logic.selected.length; i++) {
      if (logic.selected[i]) {
        selectedComics.add(logic.comics[i]);
      }
    }
    final comics = comicExportItems(selectedComics);
    if (comics.isEmpty) {
      if (selectedComics.isNotEmpty) {
        showToast(message: "视频不能导出为漫画格式".tl);
      }
      return;
    }
    if (comics.length != selectedComics.length) {
      showToast(message: "已跳过视频文件".tl);
    }
    ComicExportResult res;
    if (comics.length > 1) {
      res = await exportComics(comics);
    } else {
      res = await exportComic(
          comics.first.id, comics.first.name, comics.first.eps);
    }
    App.globalBack();
    if (res == ComicExportResult.failed) {
      showToast(message: "导出失败".tl);
    }
  }

  Future<void> downloadFont() async {
    bool canceled = false;
    var cancelToken = CancelToken();
    var controller = showLoadingDialog(
      App.globalContext!,
      onCancel: () {
        canceled = true;
        cancelToken.cancel();
      },
      barrierDismissible: false,
      allowCancel: true,
      message: "Downloading",
    );
    var dio = logDio();
    var completed = false;
    try {
      completed = await runFontDownload(
        (token) => dio.download(
          "https://raw.githubusercontent.com/liyw0205/PicaComic/master/fonts/NotoSansSC-Regular.ttf",
          "${App.dataPath}/font.ttf",
          cancelToken: token,
        ),
        cancelToken,
      );
    } catch (e) {
      showToast(message: "下载失败".tl);
      return;
    } finally {
      controller.close();
    }
    if (!canceled && completed) {
      showToast(message: "下载完成".tl);
    }
  }

  Future<void> exportAsPdf(
      DownloadedItem? comic, DownloadPageLogic logic) async {
    if (comic == null) {
      for (int i = 0; i < logic.selected.length; i++) {
        if (logic.selected[i] && !logic.comics[i].type.isVideo) {
          comic = logic.comics[i];
        }
      }
    }
    if (comic == null) {
      showToast(
          message: logic.selectedNum == 0 ? "请选择一个漫画".tl : "视频不能导出为漫画格式".tl);
      return;
    }
    if (comic.type.isVideo) {
      showToast(message: "视频不能导出为漫画格式".tl);
      return;
    }
    var file = File("${App.dataPath}/font.ttf");
    if (!App.isWindows && !await file.exists()) {
      showConfirmDialog(App.globalContext!, "缺少字体".tl,
          "需要下载字体文件(10.1MB), 是否继续?".tl, downloadFont);
    } else {
      final cancellation = PdfExportCancellation();
      var controller = showLoadingDialog(
        App.globalContext!,
        onCancel: cancellation.cancel,
        allowCancel: true,
      );
      late final String fileName;
      try {
        fileName = "${sanitizeFileName(comic.name, maxLength: 251)}.pdf";
        await createPdfFromComicWithIsolate(
            title: comic.name,
            comicPath:
                "${downloadManager.path}/${downloadManager.getDirectory(comic.id)}",
            savePath: "${App.cachePath}/$fileName",
            chapters: comic.eps,
            chapterIndexes: comic.downloadedEps,
            cancellation: cancellation);
      } on PdfExportCancelledException {
        return;
      } catch (_) {
        showToast(message: "导出失败".tl);
        return;
      } finally {
        controller.close();
      }
      if (!cancellation.isCancelled) {
        await exportPdf("${App.cachePath}/$fileName");
      }
    }
  }

  Future<void> exportAsCbz(
      DownloadedItem? comic, DownloadPageLogic logic) async {
    final selectedComics = comic != null
        ? [comic]
        : [
            for (var index = 0; index < logic.selected.length; index++)
              if (logic.selected[index]) logic.comics[index],
          ];
    final comics = comicExportItems(selectedComics);
    if (comics.isEmpty) {
      showToast(
          message: selectedComics.isEmpty ? "请选择一个漫画".tl : "视频不能导出为漫画格式".tl);
      return;
    }
    if (comics.length != selectedComics.length) {
      showToast(message: "已跳过视频文件".tl);
    }
    final cancellation = CbzExportCancellation();
    final controller = showLoadingDialog(
      App.globalContext!,
      onCancel: cancellation.cancel,
      barrierDismissible: false,
      allowCancel: true,
      message: 'CBZ',
    );
    try {
      await exportCbzComics(comics, cancellation: cancellation);
    } on CbzExportException catch (error) {
      showToast(
          message: error.saved == 0
              ? "导出失败".tl
              : "已导出@count本，剩余导出失败".tlParams({'count': '${error.saved}'}));
    } catch (_) {
      showToast(message: "导出失败".tl);
    } finally {
      controller.close();
    }
  }

  Widget buildItem(BuildContext context, DownloadPageLogic logic, int index) {
    bool selected = logic.selected[index];
    final currentItem = logic.comics[index];
    if (currentItem.type.isVideo) {
      final coverFile = downloadManager.getCover(currentItem.id);
      final hasCover = coverFile.existsSync();
      final sizeText = currentItem.comicSize != null
          ? '${currentItem.comicSize!.toStringAsFixed(1)} MB'
          : '';
      var typeLabel = currentItem.type.name;
      if (currentItem.type == DownloadType.other) {
        typeLabel = (currentItem as CustomDownloadedItem).sourceName;
      }
      return VideoLandscapeListRow(
        key: ValueKey(currentItem.id),
        title: currentItem.name,
        coverUrl: '',
        coverChild: hasCover ? VideoCover(image: FileImage(coverFile)) : null,
        subtitle: currentItem.subTitle.isNotEmpty
            ? currentItem.subTitle
            : currentItem.eps.join(', '),
        badge: typeLabel,
        trailingText: sizeText,
        downloaded: true,
        selected: selected,
        onTap: () {
          if (logic.selecting) {
            logic.selected[index] = !logic.selected[index];
            logic.selected[index] ? logic.selectedNum++ : logic.selectedNum--;
            if (logic.selectedNum == 0) logic.selecting = false;
            logic.update();
          } else {
            showInfo(index, logic, context);
          }
        },
        onLongPress: () {
          if (logic.selecting) return;
          logic.selected[index] = true;
          logic.selectedNum++;
          logic.selecting = true;
          logic.update();
        },
        onSecondaryTapDown: (details) {
          showDesktopMenu(App.globalContext!,
              Offset(details.globalPosition.dx, details.globalPosition.dy), [
            DesktopMenuEntry(
                text: '查看'.tl, onClick: () => showInfo(index, logic, context)),
            DesktopMenuEntry(
                text: '删除'.tl,
                onClick: () {
                  showConfirmDialog(context, '确认删除'.tl, '此操作无法撤销, 是否继续?'.tl,
                      () {
                    downloadManager.delete([currentItem.id]);
                    logic.comics.removeAt(index);
                    logic.selected.removeAt(index);
                    logic.update();
                  });
                }),
          ]);
        },
      );
    }
    var type = logic.comics[index].type.name;
    if (logic.comics[index].type == DownloadType.other) {
      type = (logic.comics[index] as CustomDownloadedItem).sourceName;
    }
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Container(
        decoration: BoxDecoration(
            color: selected
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : Colors.transparent,
            borderRadius: const BorderRadius.all(Radius.circular(16))),
        child: DownloadedComicTile(
          name: logic.comics[index].name,
          author: logic.comics[index].subTitle,
          imagePath: downloadManager.getCover(logic.comics[index].id),
          type: type,
          tag: logic.comics[index].tags,
          onTap: () async {
            if (logic.selecting) {
              logic.selected[index] = !logic.selected[index];
              logic.selected[index] ? logic.selectedNum++ : logic.selectedNum--;
              if (logic.selectedNum == 0) {
                logic.selecting = false;
              }
              logic.update();
            } else {
              showInfo(index, logic, context);
            }
          },
          size: () {
            if (logic.comics[index].comicSize != null) {
              return logic.comics[index].comicSize!.toStringAsFixed(2);
            } else {
              return "未知大小".tl;
            }
          }.call(),
          onLongTap: () {
            if (logic.selecting) return;
            logic.selected[index] = true;
            logic.selectedNum++;
            logic.selecting = true;
            logic.update();
          },
          onSecondaryTap: (details) {
            showDesktopMenu(App.globalContext!,
                Offset(details.globalPosition.dx, details.globalPosition.dy), [
              DesktopMenuEntry(
                text: "阅读".tl,
                onClick: () {
                  unawaited(logic.comics[index].read());
                },
              ),
              DesktopMenuEntry(
                text: "删除".tl,
                onClick: () {
                  showConfirmDialog(context, "确认删除".tl, "此操作无法撤销, 是否继续?".tl,
                      () {
                    downloadManager.delete([logic.comics[index].id]);
                    logic.comics.removeAt(index);
                    logic.selected.removeAt(index);
                    logic.update();
                  });
                },
              ),
              if (!logic.comics[index].type.isVideo)
                DesktopMenuEntry(
                  text: "导出".tl,
                  onClick: () =>
                      Future.delayed(const Duration(milliseconds: 200), () {
                    Future<void>.delayed(
                      const Duration(milliseconds: 200),
                      () => showDialog(
                        context: App.globalContext!,
                        barrierDismissible: false,
                        barrierColor: Colors.black26,
                        builder: (context) => SimpleDialog(
                          children: [
                            SizedBox(
                              width: 200,
                              height: 200,
                              child: Center(
                                child: SizedBox(
                                  width: 50,
                                  height: 80,
                                  child: Column(
                                    children: [
                                      const SizedBox(
                                        height: 10,
                                      ),
                                      const CircularProgressIndicator(),
                                      const SizedBox(
                                        height: 9,
                                      ),
                                      Text("打包中".tl)
                                    ],
                                  ),
                                ),
                              ),
                            )
                          ],
                        ),
                      ),
                    );
                    Future<void>.delayed(const Duration(milliseconds: 500),
                        () async {
                      var res = await exportComic(logic.comics[index].id,
                          logic.comics[index].name, logic.comics[index].eps);
                      App.globalBack();
                      if (res == ComicExportResult.failed) {
                        showToast(message: "导出失败".tl);
                      }
                    });
                  }),
                ),
              if (!logic.comics[index].type.isVideo)
                DesktopMenuEntry(
                  text: "导出为pdf".tl,
                  onClick: () =>
                      unawaited(exportAsPdf(logic.comics[index], logic)),
                ),
              if (!logic.comics[index].type.isVideo)
                DesktopMenuEntry(
                  text: "导出为CBZ".tl,
                  onClick: () =>
                      unawaited(exportAsCbz(logic.comics[index], logic)),
                ),
              DesktopMenuEntry(
                text: "查看漫画详情".tl,
                onClick: () {
                  Future.delayed(const Duration(milliseconds: 300), () {
                    toComicInfoPage(logic.comics[index]);
                  });
                },
              ),
              DesktopMenuEntry(
                text: "复制路径".tl,
                onClick: () {
                  Future.delayed(const Duration(milliseconds: 300), () {
                    var path =
                        "${downloadManager.path}/${downloadManager.getDirectory(logic.comics[index].id)}";
                    Clipboard.setData(ClipboardData(text: path));
                  });
                },
              ),
            ]);
          },
        ),
      ),
    );
  }

  void toComicInfoPage(DownloadedItem comic) => _toComicInfoPage(comic);

  void showInfo(int index, DownloadPageLogic logic, BuildContext context) {
    if (UiMode.m1(context)) {
      showModalBottomSheet(
          context: context,
          useRootNavigator: true,
          builder: (context) {
            return DownloadedComicInfoView(logic.comics[index], logic);
          });
    } else {
      showSideBar(App.globalContext!,
          DownloadedComicInfoView(logic.comics[index], logic),
          useSurfaceTintColor: true);
    }
  }

  Widget buildFAB(BuildContext context, DownloadPageLogic logic) =>
      FloatingActionButton(
        enableFeedback: true,
        onPressed: () {
          if (!logic.selecting) {
            logic.selecting = true;
            logic.update();
          } else {
            if (logic.selectedNum == 0) return;
            showDialog(
                context: context,
                builder: (dialogContext) {
                  return AlertDialog(
                    title: Text("删除".tl),
                    content: Text("要删除已选择的项目吗? 此操作无法撤销".tl),
                    actions: [
                      TextButton(
                          onPressed: () => App.globalBack(),
                          child: Text("取消".tl)),
                      TextButton(
                          onPressed: () async {
                            App.globalBack();
                            var comics = <String>[];
                            for (int i = 0; i < logic.selected.length; i++) {
                              if (logic.selected[i]) {
                                comics.add(logic.comics[i].id);
                              }
                            }
                            await downloadManager.delete(comics);
                            logic.removeDeletedComics(comics);
                          },
                          child: Text("确认".tl)),
                    ],
                  );
                });
          }
        },
        child: logic.selecting
            ? const Icon(Icons.delete_forever_outlined)
            : const Icon(Icons.checklist_outlined),
      );

  Widget buildTitle(BuildContext context, DownloadPageLogic logic) {
    if (logic.searchMode && !logic.selecting) {
      final FocusNode focusNode = FocusNode();
      focusNode.requestFocus();
      bool focus = logic.searchInit;
      logic.searchInit = false;
      return TextField(
        focusNode: focus ? focusNode : null,
        decoration:
            InputDecoration(border: InputBorder.none, hintText: "搜索".tl),
        onChanged: (s) {
          logic.keyword = s.toLowerCase();
          logic.update();
        },
      );
    } else {
      return logic.selecting
          ? Text("已选择 @num 个项目".tlParams({"num": logic.selectedNum.toString()}))
          : Text("已下载".tl);
    }
  }

  Widget buildAppbar(BuildContext context, DownloadPageLogic logic) {
    return SliverAppbar(
      radius: UiMode.m1(context) ? 0 : 16,
      color: logic.selecting
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
      leading: logic.selecting
          ? IconButton(
              onPressed: () {
                logic.selecting = false;
                logic.selectedNum = 0;
                for (int i = 0; i < logic.selected.length; i++) {
                  logic.selected[i] = false;
                }
                logic.update();
              },
              icon: const Icon(Icons.close))
          : IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.arrow_back)),
      title: buildTitle(context, logic),
      actions: buildActions(context, logic),
    );
  }

  List<Widget> buildActions(BuildContext context, DownloadPageLogic logic) {
    return [
      if (!logic.selecting && !logic.searchMode)
        IconButton(
          key: const ValueKey('download-queue-entry'),
          tooltip: '下载与队列'.tl,
          icon: const Icon(Icons.download_outlined),
          onPressed: () => unawaited(showDownloadQueueSheet(context)),
        ),
      if (!logic.selecting && !logic.searchMode)
        Tooltip(
          message: "排序".tl,
          child: IconButton(
            icon: const Icon(Icons.sort),
            onPressed: () async {
              bool changed = false;
              await showDialog(
                  context: context,
                  builder: (context) => SimpleDialog(
                        title: Text("漫画排序模式".tl),
                        children: [
                          SizedBox(
                            width: 400,
                            child: Column(
                              children: [
                                ListTile(
                                  title: Text("漫画排序模式".tl),
                                  trailing: Select(
                                    initialValue:
                                        int.parse(appdata.settings[26][0]),
                                    onChange: (i) {
                                      appdata.settings[26] = appdata
                                          .settings[26]
                                          .setValueAt(i.toString(), 0);
                                      appdata.updateSettings();
                                      changed = true;
                                    },
                                    values: ["时间", "漫画名", "作者名", "大小"].tl,
                                  ),
                                ),
                                ListTile(
                                  title: Text("倒序".tl),
                                  trailing: StatefulSwitch(
                                    initialValue:
                                        appdata.settings[26][1] == "1",
                                    onChanged: (b) {
                                      if (b) {
                                        appdata.settings[26] = appdata
                                            .settings[26]
                                            .setValueAt("1", 1);
                                      } else {
                                        appdata.settings[26] = appdata
                                            .settings[26]
                                            .setValueAt("0", 1);
                                      }
                                      appdata.updateSettings();
                                      changed = true;
                                    },
                                  ),
                                ),
                              ],
                            ),
                          )
                        ],
                      ));
              if (changed) {
                logic.refresh();
              }
            },
          ),
        ),
      if (!logic.selecting && !logic.searchMode)
        Tooltip(
          message: "下载管理器".tl,
          child: IconButton(
            icon: const Icon(Icons.download_for_offline),
            onPressed: () {
              showPopUpWidget(
                App.globalContext!,
                const DownloadingPage(),
              );
            },
          ),
        )
      else if (logic.selecting)
        Tooltip(
          message: "更多".tl,
          child: IconButton(
            icon: const Icon(Icons.more_horiz),
            onPressed: () {
              showMenu(
                  context: context,
                  position: RelativeRect.fromLTRB(
                      MediaQuery.of(context).size.width - 60,
                      50,
                      MediaQuery.of(context).size.width - 60,
                      50),
                  items: [
                    PopupMenuItem(
                      child: Text("全选".tl),
                      onTap: () {
                        for (int i = 0; i < logic.selected.length; i++) {
                          logic.selected[i] = true;
                        }
                        logic.selectedNum = logic.comics.length;
                        logic.update();
                      },
                    ),
                    PopupMenuItem(
                      child: Text("导出".tl),
                      onTap: () => exportSelectedComic(context, logic),
                    ),
                    PopupMenuItem(
                      child: Text("导出为pdf".tl),
                      onTap: () => unawaited(exportAsPdf(null, logic)),
                    ),
                    PopupMenuItem(
                      child: Text("导出为CBZ".tl),
                      onTap: () => unawaited(exportAsCbz(null, logic)),
                    ),
                    PopupMenuItem(
                      child: Text("查看漫画详情".tl),
                      onTap: () =>
                          Future.delayed(const Duration(milliseconds: 200), () {
                        if (logic.selectedNum != 1) {
                          showToast(message: "请选择一个漫画".tl);
                        } else {
                          for (int i = 0; i < logic.selected.length; i++) {
                            if (logic.selected[i]) {
                              toComicInfoPage(logic.comics[i]);
                            }
                          }
                        }
                      }),
                    ),
                    PopupMenuItem(
                      child: Text("添加至本地收藏".tl),
                      onTap: () => Future.delayed(
                        const Duration(milliseconds: 200),
                        () =>
                            addToLocalFavoriteFolder(App.globalContext!, logic),
                      ),
                    ),
                  ]);
            },
          ),
        ),
      if (!logic.selecting)
        Tooltip(
          message: "搜索".tl,
          child: IconButton(
            icon: const Icon(Icons.search),
            onPressed: () {
              logic.searchMode = !logic.searchMode;
              logic.searchInit = true;
              if (!logic.searchMode) {
                logic.keyword = "";
              }
              logic.update();
            },
          ),
        )
    ];
  }

  void exportSelectedComic(BuildContext context, DownloadPageLogic logic) {
    final selectedComics = [
      for (var i = 0; i < logic.selected.length; i++)
        if (logic.selected[i]) logic.comics[i],
    ];
    final comics = comicExportItems(selectedComics);
    if (comics.isEmpty && selectedComics.isNotEmpty) {
      showToast(message: "视频不能导出为漫画格式".tl);
      return;
    }
    if (logic.selectedNum == 0) {
      showToast(message: "请选择漫画".tl);
    } else {
      if (comics.length != selectedComics.length) {
        showToast(message: "已跳过视频文件".tl);
      }
      Future<void>.delayed(
        const Duration(milliseconds: 200),
        () => showDialog(
          context: App.globalContext!,
          barrierColor: Colors.black26,
          barrierDismissible: false,
          builder: (context) => const SimpleDialog(
            children: [
              SizedBox(
                width: 200,
                height: 200,
                child: Center(
                  child: SizedBox(
                    width: 50,
                    height: 75,
                    child: Column(
                      children: [
                        SizedBox(
                          height: 10,
                        ),
                        CircularProgressIndicator(),
                        SizedBox(
                          height: 9,
                        ),
                        Text("打包中")
                      ],
                    ),
                  ),
                ),
              )
            ],
          ),
        ),
      );
      Future<void>.delayed(
          const Duration(milliseconds: 500), () => export(logic));
    }
  }

  void addToLocalFavoriteFolder(BuildContext context, DownloadPageLogic logic) {
    String? folder;
    showDialog(
        context: App.globalContext!,
        builder: (context) => SimpleDialog(
              title: const Text("复制到..."),
              children: [
                SizedBox(
                  width: 400,
                  height: 132,
                  child: Column(
                    children: [
                      ListTile(
                        title: Text("收藏夹".tl),
                        trailing: Select(
                          width: 156,
                          values: LocalFavoritesManager().folderNames,
                          initialValue: null,
                          onChange: (i) =>
                              folder = LocalFavoritesManager().folderNames[i],
                        ),
                      ),
                      const Spacer(),
                      Center(
                        child: FilledButton(
                          child: Text("确认".tl),
                          onPressed: () {
                            if (folder == null) {
                              return;
                            }
                            for (int i = 0; i < logic.selected.length; i++) {
                              if (logic.selected[i]) {
                                var comic = logic.comics[i];
                                LocalFavoritesManager().addComic(
                                    folder!,
                                    switch (comic.type) {
                                      DownloadType.picacg =>
                                        FavoriteItem.fromPicacg(
                                            (comic as DownloadedComic)
                                                .comicItem
                                                .toBrief()),
                                      DownloadType.ehentai =>
                                        FavoriteItem.fromEhentai(
                                            (comic as DownloadedGallery)
                                                .gallery
                                                .toBrief()),
                                      DownloadType.jm =>
                                        FavoriteItem.fromJmComic(
                                            (comic as DownloadedJmComic)
                                                .comic
                                                .toBrief()),
                                      DownloadType.nhentai => FavoriteItem
                                          .fromNhentai(NhentaiComicBrief(
                                              comic.name,
                                              (comic as NhentaiDownloadedComic)
                                                  .cover,
                                              comic.id,
                                              "",
                                              const [])),
                                      DownloadType.hitomi =>
                                        FavoriteItem.fromHitomi((comic
                                                as DownloadedHitomiComic)
                                            .comic
                                            .toBrief(comic.link, comic.cover)),
                                      DownloadType.htmanga =>
                                        FavoriteItem.fromHtcomic(
                                            (comic as DownloadedHtComic)
                                                .comic
                                                .toBrief()),
                                      DownloadType.other => () {
                                          var c =
                                              (comic as CustomDownloadedItem);
                                          return FavoriteItem.custom(
                                              CustomComic(
                                                  c.name,
                                                  c.subTitle,
                                                  c.cover,
                                                  c.comicId,
                                                  c.tags,
                                                  "",
                                                  c.sourceKey));
                                        }(),
                                      DownloadType.favorite =>
                                        throw UnimplementedError(),
                                      DownloadType.rule34video =>
                                        FavoriteItem.custom(
                                            (comic as R34DownloadedVideo)
                                                .video
                                                .toBrief()),
                                      DownloadType.missav =>
                                        FavoriteItem.custom(
                                            (comic as MissAvDownloadedVideo)
                                                .video
                                                .brief),
                                      DownloadType.hanime ||
                                      DownloadType.iwara ||
                                      DownloadType.jable =>
                                        FavoriteItem.custom(CustomComic(
                                            comic.name,
                                            comic.subTitle,
                                            (comic as ExtraVideoDownloadedItem)
                                                .poster,
                                            comic.videoId,
                                            comic.tags,
                                            '',
                                            comic.sourceKey)),
                                    });
                              }
                            }
                            App.globalBack();
                          },
                        ),
                      ),
                      const SizedBox(
                        height: 16,
                      ),
                    ],
                  ),
                )
              ],
            ));
  }
}

class DownloadedComicInfoView extends StatefulWidget {
  const DownloadedComicInfoView(this.item, this.logic, {Key? key})
      : super(key: key);
  final DownloadedItem item;
  final DownloadPageLogic logic;

  @override
  State<DownloadedComicInfoView> createState() =>
      _DownloadedComicInfoViewState();
}

class _DownloadedComicInfoViewState extends State<DownloadedComicInfoView> {
  String name = "";
  List<String> eps = [];
  List<int> downloadedEps = [];
  late DownloadedItem comic = widget.item;
  bool _refreshingChapters = false;

  deleteEpisode(int i) {
    showConfirmDialog(context, "确认删除".tl, "要删除这个章节吗".tl, () async {
      var message = await DownloadManager().deleteEpisode(comic, i);
      if (message == null) {
        setState(() {});
      } else {
        showToast(message: message);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    getInfo();
    final commentIdentity = downloadedCommentIdentity(comic);
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 16, 0, 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(fontSize: 22),
                  ),
                ),
                if (commentIdentity != null)
                  IconButton(
                    tooltip: '已保存评论'.tl,
                    icon: const Icon(Icons.comment_outlined),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => SavedCommentsPage(
                                source: commentIdentity.$1,
                                comicId: commentIdentity.$2,
                                title: comic.name))),
                  ),
                if (comic is CustomDownloadedItem ||
                    comic is DownloadedComic ||
                    comic is DownloadedJmComic)
                  IconButton(
                    tooltip: "刷新章节".tl,
                    onPressed:
                        _refreshingChapters ? null : _refreshLatestChapters,
                    icon: _refreshingChapters
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
              ],
            ),
          ),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 300,
                childAspectRatio: 4,
              ),
              itemBuilder: (BuildContext context, int i) {
                return Padding(
                  padding: const EdgeInsets.all(4),
                  child: InkWell(
                    borderRadius: const BorderRadius.all(Radius.circular(16)),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                        color: downloadedEps.contains(i)
                            ? Theme.of(context).colorScheme.primaryContainer
                            : Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                      ),
                      child: Row(
                        children: [
                          const SizedBox(
                            width: 16,
                          ),
                          Expanded(
                            child: Text(
                              eps[i],
                            ),
                          ),
                          const SizedBox(
                            width: 4,
                          ),
                          if (downloadedEps.contains(i))
                            const Icon(Icons.download_done),
                          const SizedBox(
                            width: 16,
                          ),
                        ],
                      ),
                    ),
                    onTap: () => readSpecifiedEps(i),
                    onLongPress: () {
                      deleteEpisode(i);
                    },
                    onSecondaryTapDown: (details) {
                      deleteEpisode(i);
                    },
                  ),
                );
              },
              itemCount: eps.length,
            ),
          ),
          SizedBox(
              height: 50,
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton(
                        onPressed: () {
                          App.globalBack();
                          _toComicInfoPage(widget.item);
                        },
                        child: Text("查看详情".tl)),
                  ),
                  const SizedBox(
                    width: 16,
                  ),
                  Expanded(
                    child: FilledButton(
                        onPressed: () => read(), child: Text("阅读".tl)),
                  ),
                ],
              )),
          SizedBox(
            height: MediaQuery.of(context).padding.bottom,
          )
        ],
      ),
    );
  }

  void getInfo() {
    name = comic.name;
    eps = comic.eps;
    downloadedEps = comic.downloadedEps;
  }

  void read() {
    unawaited(comic.read());
  }

  void readSpecifiedEps(int i) {
    unawaited(comic.read(ep: i + 1));
  }

  Future<void> _refreshLatestChapters() async {
    if (_refreshingChapters ||
        (comic is! CustomDownloadedItem &&
            comic is! DownloadedComic &&
            comic is! DownloadedJmComic)) {
      return;
    }
    setState(() => _refreshingChapters = true);
    try {
      final current = comic;
      final manager = DownloadManager();
      final downloadPath = manager.path;
      late DownloadedItem updated;
      var changed = false;

      void refresh(DownloadedItem Function(DownloadedItem) transform) {
        if (!identical(manager, DownloadManager()) ||
            manager.path != downloadPath) {
          throw StateError('下载目录已变化，请重新打开下载详情');
        }
        updated = manager.updateComic(current.id, (latest) {
          if (latest.runtimeType != current.runtimeType ||
              latest.directory != current.directory ||
              latest.time != current.time) {
            throw StateError('下载记录已变化，已保留当前状态');
          }
          final item = transform(latest);
          changed = !identical(item, latest);
          return item;
        });
      }

      if (current is CustomDownloadedItem) {
        final source = ComicSource.find(current.sourceKey);
        if (source == null) throw '请先添加对应漫画源'.tl;
        final loadComicInfo = source.loadComicInfo;
        if (loadComicInfo == null) throw '漫画源不支持加载详情'.tl;

        final result = await loadComicInfo(current.comicId);
        if (!mounted) return;
        if (result.error) throw result.errorMessageWithoutNull;
        if (!identical(source, ComicSource.find(current.sourceKey))) {
          throw '请先添加对应漫画源'.tl;
        }
        if (result.data.sourceKey != current.sourceKey ||
            result.data.comicId != current.comicId) {
          throw StateError('漫画身份已变化，已保留旧下载章节');
        }
        final chapters = result.data.chapters;
        if (chapters == null || chapters.isEmpty) {
          throw '漫画源没有返回章节信息'.tl;
        }
        refresh((latest) {
          if (latest is! CustomDownloadedItem ||
              latest.sourceKey != current.sourceKey ||
              latest.comicId != current.comicId) {
            throw StateError('下载记录已变化，已保留当前状态');
          }
          return refreshCustomDownloadedChapters(latest, chapters);
        });
      } else if (current is DownloadedComic) {
        final result = await network.getEpisodes(current.id);
        if (!mounted) return;
        if (result.error) throw result.errorMessageWithoutNull;
        refresh((latest) => refreshPicacgDownloadedChapters(
            latest as DownloadedComic,
            result.data.map((episode) => episode.title).toList(),
            chapterIds: picacgChapterIds(result.data)));
      } else if (current is DownloadedJmComic) {
        final result = await JmNetwork().getComicInfo(current.comic.id);
        if (!mounted) return;
        if (result.error) throw result.errorMessageWithoutNull;
        refresh((latest) => refreshJmDownloadedChapters(
            latest as DownloadedJmComic, result.data));
      } else {
        return;
      }

      for (final items in [widget.logic.comics, widget.logic.baseComics]) {
        final index = items.indexWhere((item) => item.id == updated.id);
        if (index >= 0) items[index] = updated;
      }
      setState(() {
        comic = updated;
        name = updated.name;
        eps = updated.eps;
        downloadedEps = updated.downloadedEps;
      });
      showToast(message: changed ? '章节信息已更新'.tl : '章节信息没有变化'.tl);
    } catch (error) {
      if (mounted) {
        final message = error is StateError
            ? error.message.toString().tl
            : error is String
                ? error
                : '刷新章节失败，请重试'.tl;
        showToast(message: message);
      }
    } finally {
      if (mounted) setState(() => _refreshingChapters = false);
    }
  }
}

class DownloadedComicTile extends ComicTile {
  final String size;
  final File imagePath;
  final String author;
  final String name;
  final String type;
  final List<String> tag;
  final void Function() onTap;
  final void Function() onLongTap;
  final void Function(TapDownDetails details) onSecondaryTap;

  @override
  List<String>? get tags => tag
      .map((e) => App.locale.languageCode == "zh" ? e.translateTagsToCN : e)
      .toList();

  @override
  String get description => "${size}MB";

  @override
  Widget get image => Image.file(
        imagePath,
        fit: BoxFit.cover,
        height: double.infinity,
      );

  @override
  void onTap_() => onTap();

  @override
  String get subTitle => author;

  @override
  String get title => name;

  @override
  void onLongTap_() => onLongTap();

  @override
  void onSecondaryTap_(details) => onSecondaryTap(details);

  @override
  String? get badge => type;

  const DownloadedComicTile(
      {required this.size,
      required this.imagePath,
      required this.author,
      required this.name,
      required this.onTap,
      required this.onLongTap,
      required this.onSecondaryTap,
      required this.type,
      required this.tag,
      super.key});
}

void _toComicInfoPage(DownloadedItem comic) {
  var context = App.mainNavigatorKey!.currentContext!;
  if (comic is MissAvDownloadedVideo) {
    context
        .to(() => MissAvVideoPage(id: comic.video.brief.id, downloaded: comic));
  } else if (comic is R34DownloadedVideo) {
    context.to(() => R34VideoPage(
        id: comic.video.id, downloaded: comic, allowNetwork: false));
  } else if (comic is ExtraVideoDownloadedItem) {
    final root = DownloadManager().path;
    if (root == null) return;
    context.to(() =>
        MissAvOfflinePlayer(path: comic.filePath(root), title: comic.name));
  } else if (comic is DownloadedComic) {
    context.to(() => PicacgComicPage((comic).comicItem.id, null));
  } else if (comic is DownloadedGallery) {
    context.to(() => EhGalleryPage((comic).gallery.toBrief()));
  } else if (comic is DownloadedJmComic) {
    context.to(() => JmComicPage((comic).comic.id));
  } else if (comic is DownloadedHitomiComic) {
    context.to(() => HitomiComicPage(comic.toBrief()));
  } else if (comic is DownloadedHtComic) {
    context.to(() => HtComicPage(comic.id.replaceFirst('Ht', '')));
  } else if (comic is NhentaiDownloadedComic) {
    context.to(() => NhentaiComicPage(comic.id.replaceFirst("nhentai", "")));
  } else if (comic is CustomDownloadedItem) {
    context.to(() => ComicPage(sourceKey: comic.sourceKey, id: comic.comicId));
  }
}

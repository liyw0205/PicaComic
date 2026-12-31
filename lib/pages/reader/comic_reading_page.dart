library pica_reader;

import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';
import '../../foundation/page_translation/translation_glossary.dart';
import '../settings/translation_glossary_page.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/custom_slider.dart';
import 'package:pica_comic/components/select_download_eps.dart';
import 'package:pica_comic/components/scrollable_list/src/item_positions_listener.dart';
import 'package:pica_comic/components/scrollable_list/src/scrollable_positioned_list.dart';
import 'package:pica_comic/components/window_frame.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/image_loader/file_image_loader.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/tools/keep_screen_on.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/tools/save_image.dart';
import 'package:pica_comic/tools/time.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import '../../foundation/app.dart';
import '../../foundation/ui_mode.dart';
import '../../network/hitomi_network/hitomi_models.dart';
import '../../tools/key_down_event.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/tools/translations.dart';

import '../jm/jm_comments_page.dart';
import '../saved_comments_page.dart';
import 'reader_image_controller.dart';
import 'reader_status.dart';
import 'reader_image_display.dart';
import 'image_enhancement_dialog.dart';
import '../../foundation/image_enhancement_settings.dart';
import 'translation_settings_dialog.dart';
import 'translation_display_dialog.dart';
import 'page_translation_text_dialog.dart';
import '../../foundation/page_translation/translation_display_settings.dart';
import '../../foundation/page_translation/translation_provider.dart';
import '../../foundation/page_translation/page_translation.dart';
import '../../foundation/page_translation/ort.dart';
import '../../foundation/page_translation/chapter_tasks.dart';
import '../../foundation/page_translation/translation_preparation.dart';
import '../../foundation/reader_settings.dart' as reader_settings;
import '../../foundation/reader_settings_data.dart';
import '../../foundation/follow_updates/reading_intent.dart';
import '../../foundation/local_library/library.dart';
import '../../foundation/local_library/index.dart';
import '../../foundation/local_library/images.dart';
import '../../network/network_logging.dart';
import '../../foundation/log.dart';
import 'dart:convert' show jsonEncode;

part 'eps_view.dart';

part 'chapter_comments.dart';

part 'image_view.dart';

part 'image.dart';

part 'image_selection.dart';

part 'touch_control.dart';

part 'reading_logic.dart';

part 'tool_bar.dart';

part 'reading_type.dart';

part 'reading_settings.dart';

part 'reading_data.dart';

part 'local_reading_data.dart';

part 'chapter_translation.dart';

class _ReaderLifecycle {
  History? history;
  ModalRoute<dynamic>? route;
}

///阅读器
class ComicReadingPage extends StatelessWidget {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final ReadingData readingData;

  final _lifecycle = _ReaderLifecycle();
  late final History? history =
      _lifecycle.history ?? HistoryManager().findSync(readingData.id);

  static ComicReadingPage? active;
  ModalRoute<dynamic>? get route => _lifecycle.route;
  final _exited = Completer<bool>();

  Future<bool> get exited => _exited.future;

  Future<bool> saveForSwitch() => _updateHistory(
      StateController.findOrNull<ComicReadingPageLogic>(), false);

  final int initialPage;

  final int initialEp;

  ReadingType get type => readingData.type;

  ComicReadingPage(this.readingData, this.initialPage, this.initialEp,
      {super.key, History? history}) {
    _lifecycle.history = history;
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.picacg(
      String target, this.initialEp, List<String> eps, String title,
      {super.key, this.initialPage = 1, List<String>? chapterIds})
      : readingData =
            PicacgReadingData(title, target, eps, chapterIds: chapterIds) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.ehentai(Gallery gallery, {super.key, this.initialPage = 1})
      : initialEp = 1,
        readingData = EhReadingData(gallery) {
    StateController.put(ComicReadingPageLogic(
        1,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.jmComic(JmComicInfo comic, this.initialEp,
      {super.key, this.initialPage = 1})
      : readingData = JmReadingData(
          comic.name,
          comic.id,
          comic.series.values.toList(),
          comic.epNames,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.hitomi(HitomiComic comic, String link,
      {super.key, this.initialPage = 1})
      : initialEp = 1,
        readingData = HitomiReadingData(
          comic.title,
          comic.target,
          comic.files,
          link,
        ) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.htmanga(String target, String title,
      {super.key,
      this.initialPage = 1,
      int initialEp = 1,
      Map<String, String>? chapters})
      : initialEp = initialEp <= 0 ? 1 : initialEp,
        readingData = HtReadingData(title, target, chapters) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  ComicReadingPage.nhentai(String target, String title,
      {super.key, this.initialPage = 1})
      : initialEp = 1,
        readingData = NhentaiReadingData(title, target) {
    StateController.put(ComicReadingPageLogic(
        initialEp,
        readingData,
        initialPage,
        () => _updateHistory(
            StateController.find<ComicReadingPageLogic>(), false)));
  }

  Future<bool> _updateHistory(
      ComicReadingPageLogic? logic, bool updateMePage) async {
    try {
      if (logic == null || history == null) return true;
      Future<void>? localSave;
      if (readingData is LocalFolderReadingData) {
        if (logic.urls.isEmpty || logic.isLoading) return true;
        final (first, _) = logic.visibleImageRange;
        final local = readingData as LocalFolderReadingData;
        localSave =
            local.index.savePosition(local.book, logic.order, first + 1);
      }
      final position = logic.historyPosition;
      history!.ep = position.ep;
      history!.page = position.page;
      history!.maxPage = logic.length;
      final snapshot = History.fromMap(history!.toMap());
      await Future.wait([
        if (localSave != null) localSave,
        HistoryManager().saveReadHistory(snapshot, updateMePage),
      ]);
      return true;
    } catch (error) {
      Log.error('Reader', '阅读位置保存失败：${error.runtimeType}');
      return false;
    }
  }

  String readerSetting(int index) => reader_settings.ReaderSettings.instance
      .get(index, source: readingData.sourceKey, book: readingData.id);

  bool get useDarkBackground => readerSetting(81) == '1';

  @override
  Widget build(BuildContext context) {
    _lifecycle.route = ModalRoute.of(context);
    return StateBuilder<ComicReadingPageLogic>(initState: (logic) {
      active = this;
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
      logic.deviceSettingsActive = true;
      if (logic.setting(14) == "1") {
        unawaited(setKeepScreenOn());
      }
      if (logic.setting(76) == "1") {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight
        ]);
      } else if (logic.setting(76) == "2") {
        SystemChrome.setPreferredOrientations(
            [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
      }
      //进入阅读器时清除内存中的缓存, 并且增大限制
      BaseImageProvider.clearCache();
      BaseImageProvider.setCacheSizeLimit(100 * 1024 * 1024);
      logic.openEpsView = openEpsDrawer;
      if (useDarkBackground) {
        Future.microtask(() =>
            StateController.findOrNull<WindowFrameController>()
                ?.setDarkTheme());
      }
    }, dispose: (logic) {
      logic.releaseImageTasks();
      //清除缓存并减小最大缓存
      BaseImageProvider.clearCache();
      BaseImageProvider.setCacheSizeLimit(50 * 1024 * 1024);
      logic.clearPhotoViewControllers();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      if (logic.listenVolume != null) {
        logic.listenVolume!.stop();
      }
      unawaited(cancelKeepScreenOn());
      logic.stopAutoPageTurning();
      ComicImage.clear();
      StateController.remove<ComicReadingPageLogic>();
      // 更新本地收藏
      if (readingData is! LocalFolderReadingData) {
        unawaited(LocalFavoritesManager()
            .onReadEnd(readingData.favoriteId, readingData.favoriteType));
      }
      // 保存历史记录
      final saved = _updateHistory(logic, true);
      // 退出全屏
      if (logic.isFullScreen) {
        logic.fullscreen();
      }
      // 更新漫画详情页面
      Future.microtask(() {
        if (BaseComicPage.tagsStack.isNotEmpty) {
          BaseComicPage.tagsStack.last.updateHistory(history);
        }
      });
      if (logic.setting(76) != "0") {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
      if (useDarkBackground) {
        Future.microtask(() =>
            StateController.findOrNull<WindowFrameController>()?.resetTheme());
      }
      if (identical(active, this)) active = null;
      unawaited(saved.then((success) {
        if (!_exited.isCompleted) _exited.complete(success);
      }));
    }, builder: (logic) {
      return DefaultTextStyle.merge(
        style: TextStyle(
          color: useDarkBackground ? Colors.white : null,
          fontSize: 16,
        ),
        child: Scaffold(
          backgroundColor: useDarkBackground ? Colors.black : null,
          endDrawerEnableOpenDragGesture: false,
          key: _scaffoldKey,
          endDrawer: Drawer(
            child: buildEpsView(),
          ),
          floatingActionButton: buildEpChangeButton(logic),
          body: StateBuilder<ComicReadingPageLogic>(builder: (logic) {
            if (logic.isLoading) {
              history?.readEpisode.add(logic.order);
              // Loading is intentionally detached from build, but remains
              // observable as a Future for tests and lifecycle callers.
              unawaited(loadInfo(logic));
              return const Center(
                child: CircularProgressIndicator(),
              );
            } else if (logic.urls.isNotEmpty) {
              //监听音量键
              if (logic.setting(7) == "1") {
                if (logic.listenVolume == null) {
                  logic.listenVolume = ListenVolumeController(
                      () => logic.jumpToLastPage(),
                      () => logic.jumpToNextPage());
                  logic.listenVolume!.listenVolumeChange();
                }
              } else if (logic.listenVolume != null) {
                logic.listenVolume!.stop();
                logic.listenVolume = null;
              }

              if (logic.setting(9) == "4") {
                logic.scrollManager ??= ScrollManager(logic);
              }

              var body = Listener(
                onPointerMove: TapController.onPointerMove,
                onPointerUp: TapController.onTapUp,
                onPointerDown: TapController.onTapDown,
                behavior: HitTestBehavior.translucent,
                onPointerCancel: TapController.onTapCancel,
                child: Stack(
                  children: [
                    buildComicView(
                      logic,
                      context,
                      readingData.id,
                    ),
                    if (MediaQuery.of(context).platformBrightness ==
                            Brightness.dark &&
                        logic.setting(18) == '1')
                      Positioned(
                        top: 0,
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: ColoredBox(
                            color: Colors.black.withOpacity(0.2),
                          ),
                        ),
                      ),

                    if (logic.setting(57) == '1' ||
                        logic.setting(ReaderSettingsData.statusIndex) == '1')
                      buildPageInfoText(logic, context),

                    //底部工具栏
                    buildBottomToolBar(logic, context, readingData.hasEp),

                    ...buildButtons(logic, context),

                    //顶部工具栏
                    buildTopToolBar(logic, context),
                  ],
                ),
              );

              return KeyboardListener(
                focusNode: logic.focusNode,
                autofocus: true,
                onKeyEvent: logic.handleKeyboard,
                child: body,
              );
            } else {
              return buildErrorView(logic, context);
            }
          }),
        ),
      );
    });
  }

  Widget buildErrorView(ComicReadingPageLogic logic, BuildContext context) {
    return SafeArea(
        child: Stack(
      children: [
        Positioned(
          left: 8,
          top: 12,
          child: IconButton(
            icon: const Icon(
              Icons.arrow_back,
            ),
            onPressed: () => App.globalBack(),
          ),
        ),
        Positioned.fill(
            top: 56,
            child: Center(
                child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.error_outline, size: 60),
                      const SizedBox(height: 8),
                      InlineError(logic.errorMessage ?? '未知错误'.tl,
                          textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: 250,
                        height: 40,
                        child: Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                onPressed: () {
                                  logic.change();
                                },
                                child: Text("重试".tl),
                              ),
                            ),
                            const SizedBox(
                              width: 8,
                            ),
                            Expanded(
                                child: FilledButton(
                              onPressed: () {
                                if (!readingData.hasEp) {
                                  showToast(message: "没有其它章节".tl);
                                  return;
                                }
                                if (MediaQuery.of(context).size.width > 600) {
                                  showSideBar(
                                    context,
                                    buildEpsView(),
                                    title: null,
                                    useSurfaceTintColor: true,
                                    addTopPadding: true,
                                    width: 400,
                                  );
                                } else {
                                  showModalBottomSheet(
                                    context: context,
                                    useRootNavigator: true,
                                    useSafeArea: false,
                                    builder: (context) {
                                      return buildEpsView();
                                    },
                                  );
                                }
                              },
                              child: Text("切换章节".tl),
                            )),
                          ],
                        ),
                      ),
                    ])))),
      ],
    ));
  }

  Future<void> loadInfo(ComicReadingPageLogic logic) async {
    if (logic.loadInFlight) {
      return;
    }
    logic.resetPreloadState();
    logic.loadInFlight = true;
    final loadGeneration = logic.loadGeneration;
    final chapter = logic.order;
    final readScope = readingData.chapterReadScope;
    logic.urls = [];
    logic.errorMessage = null;
    try {
      var res = await readingData.loadEp(chapter);
      if (loadGeneration != logic.loadGeneration || logic.order != chapter) {
        return;
      }
      if (res.error) {
        logic.errorMessage = res.errorMessage;
      } else {
        logic.urls = res.data;
        logic.refreshTranslations();
        _scheduleNextChapterPrefetch(logic, readingData, chapter);
      }
      logic.isLoading = false;
      logic.update();
      if (!res.error && logic.urls.isNotEmpty && readScope != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          bool current() =>
              !logic.isDisposed &&
              loadGeneration == logic.loadGeneration &&
              logic.order == chapter &&
              logic.urls.isNotEmpty &&
              readScope.matches(readingData.chapterReadScope);
          final store = LocalFavoritesManager.cache;
          if (!current() ||
              store == null ||
              !store.chapterReadStatesAvailable ||
              chapter < 1 ||
              chapter > readScope.length) {
            return;
          }
          try {
            if (store.chapterReadOverrides(readScope)[chapter - 1] == true) {
              return;
            }
            unawaited(store
                .setChapterReadStates(readScope, [chapter - 1],
                    read: true, isCurrent: current)
                .catchError((Object error, StackTrace stack) {
              LogManager.addLog(LogLevel.warning, 'ChapterReadStates',
                  'Reading state save failed: ${safeNetworkError(error)}\n$stack');
            }));
          } catch (error, stack) {
            LogManager.addLog(LogLevel.warning, 'ChapterReadStates',
                'Reading state load failed: ${safeNetworkError(error)}\n$stack');
          }
        });
      }
      final intent = readingData.followUpdateIntent;
      final chapterId = readingData.eps?.keys.elementAtOrNull(chapter - 1);
      final source = readingData.favoriteType.markSource;
      if (!res.error &&
          logic.urls.isNotEmpty &&
          intent != null &&
          source != null &&
          workKey(source, readingData.favoriteId) == intent.key &&
          chapterId != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          bool current() =>
              !logic.isDisposed &&
              loadGeneration == logic.loadGeneration &&
              logic.order == chapter &&
              logic.urls.isNotEmpty;
          if (current()) {
            unawaited(intent
                .confirm(chapterId, isCurrent: current)
                .catchError((Object error, StackTrace stack) {
              LogManager.addLog(LogLevel.warning, 'FollowUpdates',
                  'Reading confirmation failed: ${safeNetworkError(error)}\n$stack');
              if (current()) showToast(message: '更新提醒确认失败，原提醒已保留');
              return false;
            }));
          }
        });
      }
      if (!res.error &&
          logic.urls.isNotEmpty &&
          ReaderTranslationTasks.available) {
        unawaited(restoreBookTranslation(logic, chapter, loadGeneration));
      }
      if (logic.jumpToLastPageOnChapterLoad) {
        logic.jumpToLastPageOnChapterLoad = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (logic.isDisposed ||
              loadGeneration != logic.loadGeneration ||
              logic.urls.isEmpty) {
            return;
          }
          // The page controller must be attached before jumping; the
          // callback runs after the chapter's first frame is built.
          logic.jumpToPage(logic.urls.length);
        });
      }
    } catch (e) {
      if (loadGeneration != logic.loadGeneration || logic.order != chapter) {
        return;
      }
      logic.errorMessage = e.toString();
      logic.urls = [];
      logic.isLoading = false;
      logic.update();
    } finally {
      if (loadGeneration == logic.loadGeneration) {
        logic.loadInFlight = false;
      }
    }
  }

  Widget buildEpsView() {
    return EpsView(readingData);
  }

  Future<void> restoreBookTranslation(
      ComicReadingPageLogic logic, int chapter, int generation) async {
    try {
      if (!ReaderTranslationTasks.queue
          .enabled(readingData.sourceKey, readingData.id)) return;
      final config = await TranslationConfig.load();
      if (config == null ||
          logic.isDisposed ||
          generation != logic.loadGeneration ||
          !ReaderTranslationTasks.queue
              .enabled(readingData.sourceKey, readingData.id)) return;
      logic.enableTranslationDisplay(config.target,
          scriptDigest: config.scriptDigest);
      ReaderTranslationTasks.enqueue(
          readingData, chapter, logic.urls.length, config);
    } catch (_) {
      if (!logic.isDisposed && generation == logic.loadGeneration) {
        showToast(message: '无法恢复本书翻译'.tl);
      }
    }
  }

  void openEpsDrawer() {
    var context = App.globalContext!;
    if (MediaQuery.of(context).size.width > 600) {
      showSideBar(
        context,
        buildEpsView(),
        title: null,
        useSurfaceTintColor: true,
        width: 400,
        addTopPadding: true,
      );
    } else {
      showModalBottomSheet(
        context: context,
        useRootNavigator: true,
        useSafeArea: false,
        builder: (context) {
          return buildEpsView();
        },
      );
    }
  }

  /// Used when [ComicReadingPageLogic.readingMethod] is [ReadingMethod.topToBottomContinuously].
  ///
  /// Select an image from the screen to share, save or favorite.
  Future<int?> selectImage() async {
    final logic = StateController.find<ComicReadingPageLogic>();
    final items = logic.itemScrollListener.itemPositions.value
        .where((item) =>
            item.index >= 0 &&
            item.index < logic.urls.length &&
            item.itemLeadingEdge < 1 &&
            item.itemTrailingEdge > 0)
        .map((item) => item.index)
        .toSet()
        .toList()
      ..sort();
    if (items.isEmpty) {
      return null;
    }
    if (items.length == 1) {
      return items[0];
    }
    final chapter = logic.order;
    final generation = logic.loadGeneration;
    final providers = <int, ImageProvider>{};
    for (final index in items) {
      providers[index] = logic.readerImages.imageFor(index);
    }
    final res = await showDialog<int>(
        context: App.globalContext!,
        builder: (context) {
          return _ImageSelectionDialog(indices: items, providers: providers);
        });
    if (res == null ||
        !_isCurrentReader(logic) ||
        chapter != logic.order ||
        generation != logic.loadGeneration) {
      return null;
    }
    return res;
  }

  String getImageKey(int index) {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (type == ComicType.ehentai) {
      return "${readingData.id}${index + 1}";
    }
    return type == ReadingType.hitomi
        ? (readingData as HitomiReadingData).images[index].hash
        : logic.urls[index];
  }

  Future<File> _getFileFromStream(Stream<DownloadProgress> stream) async {
    await for (var event in stream) {
      if (event.finished) {
        if (event.savePath.isEmpty) {
          throw const FileSystemException('无法保存图片临时文件，请检查可用空间后重试');
        }
        return event.getFile();
      }
    }
    throw "failed";
  }

  bool _isCurrentReader(ComicReadingPageLogic logic) {
    return !logic.isDisposed &&
        identical(logic.data, readingData) &&
        identical(StateController.findOrNull<ComicReadingPageLogic>(), logic);
  }

  Future<({File file, int chapter, int page, String url, int generation})?>
      _loadCurrentImage(ComicReadingPageLogic logic) async {
    if (!_isCurrentReader(logic)) {
      return null;
    }
    final chapter = logic.order;
    final generation = logic.loadGeneration;
    int? index = logic.index - 1;
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      index = await selectImage();
    }
    if (index == null ||
        !_isCurrentReader(logic) ||
        chapter != logic.order ||
        generation != logic.loadGeneration) {
      return null;
    }
    final urls = logic.urls;
    if (index < 0 || index >= urls.length) {
      return null;
    }

    final url = urls[index];
    final file =
        await _getFileFromStream(readingData.loadImage(chapter, index, url));
    if (!_isCurrentReader(logic) ||
        chapter != logic.order ||
        generation != logic.loadGeneration) {
      return null;
    }
    return (
      file: file,
      chapter: chapter,
      page: index + 1,
      url: url,
      generation: generation,
    );
  }

  Future<void> share() async {
    final logic = StateController.find<ComicReadingPageLogic>();
    final image = await _loadCurrentImage(logic);
    if (image == null) {
      return;
    }

    await shareImage(image.file);
  }

  Future<ImageFavorite?> _persistentCurrentImage() async {
    final logic = StateController.find<ComicReadingPageLogic>();
    final image = await _loadCurrentImage(logic);
    if (image == null) {
      return null;
    }

    // Keep the selected image's position through file I/O and reader movement.
    final otherInfo = <String, dynamic>{
      'sourceKey': readingData.sourceKey,
      'comicId': readingData.id,
    };
    if (readingData is EhReadingData) {
      otherInfo['gallery'] = (readingData as EhReadingData).gallery.toJson();
    } else if (readingData is HitomiReadingData) {
      otherInfo['hitomi'] = (readingData as HitomiReadingData)
          .images
          .map((e) => e.toMap())
          .toList();
      otherInfo['galleryId'] = readingData.id;
    } else if (readingData is JmReadingData) {
      otherInfo['jmEpNames'] = readingData.eps!.values.toList();
      otherInfo['epsId'] =
          readingData.eps!.keys.elementAtOrNull(image.chapter - 1) ??
              readingData.id;
      otherInfo['bookId'] = readingData.id;
    }
    otherInfo['eps'] = readingData.type == ComicType.other ||
            readingData.type == ComicType.htManga
        ? readingData.eps
        : readingData.eps?.keys.toList() ?? [];
    otherInfo['url'] = image.url;
    if (readingData case final PicacgReadingData data) {
      otherInfo['eps'] = data.eps.values.toList();
      if (data.chapterIds != null) otherInfo['chapterIds'] = data.chapterIds;
    }
    if (readingData is LocalFolderReadingData) {
      final book = (readingData as LocalFolderReadingData).book;
      final chapter = book.chapters[image.chapter - 1];
      otherInfo['localChapterId'] = chapter.id;
      otherInfo['localPageId'] = chapter.pages[image.page - 1].id;
    }

    final path = await persistentCurrentImage(image.file);
    if (!_isCurrentReader(logic) ||
        image.chapter != logic.order ||
        image.generation != logic.loadGeneration) {
      return null;
    }
    return ImageFavorite(
      '${readingData.sourceKey}-${readingData.id}',
      path.split('/').last,
      readingData.title,
      image.chapter,
      image.page,
      otherInfo,
    );
  }

  Future<void> saveCurrentImage() async {
    final logic = StateController.find<ComicReadingPageLogic>();
    final image = await _loadCurrentImage(logic);
    if (image == null) {
      return;
    }

    await saveImage(image.file);
  }

  Widget? buildEpChangeButton(ComicReadingPageLogic logic) {
    if (!readingData.hasEp) return null;
    switch (logic.showFloatingButtonValue) {
      case -1:
        return FloatingActionButton(
          onPressed: () => logic.jumpToLastChapter(),
          child: const Icon(Icons.arrow_back_ios_outlined),
        );
      case 0:
        return null;
      case 1:
        return Hero(
            tag: "FAB",
            child: StateBuilder<ComicReadingPageLogic>(
              id: "FAB",
              builder: (logic) {
                return Container(
                  width: 58,
                  height: 58,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                      color: Theme.of(App.globalContext!)
                          .colorScheme
                          .primaryContainer,
                      borderRadius: BorderRadius.circular(16)),
                  child: Stack(
                    children: [
                      Positioned.fill(
                          child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => logic.jumpToNextChapter(),
                          borderRadius: BorderRadius.circular(16),
                          child: Center(
                              child: Icon(
                            Icons.arrow_forward_ios,
                            size: 24,
                            color: Theme.of(App.globalContext!)
                                .colorScheme
                                .onPrimaryContainer,
                          )),
                        ),
                      )),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        height: logic.fABValue,
                        child: ColoredBox(
                          color: Theme.of(App.globalContext!)
                              .colorScheme
                              .surfaceTint
                              .withOpacity(0.2),
                          child: const SizedBox.expand(),
                        ),
                      )
                    ],
                  ),
                );
              },
            ));
    }
    return null;
  }
}

void _scheduleNextChapterPrefetch(
    dynamic logic, ReadingData readingData, int currentChapter) {
  if (!readingData.hasEp) return;
  final total =
      readingData.eps?.length ?? readingData.chapterReadScope?.length ?? 0;
  if (total <= 0 || currentChapter >= total) return;
  final preloadSetting = int.tryParse(logic.setting(28) as String) ?? 0;
  if (preloadSetting <= 0) return;
  final nextChapter = currentChapter + 1;
  if (readingData.downloaded && readingData.checkEpDownloaded(nextChapter)) {
    return;
  }
  final expectedGeneration = logic.loadGeneration as int;
  final expectedOrder = logic.order as int;
  Timer(const Duration(seconds: 3), () async {
    if (logic.loadGeneration != expectedGeneration ||
        logic.order != expectedOrder ||
        logic.isLoading == true) {
      return;
    }
    try {
      final res = await readingData.loadEp(nextChapter);
      if (res.error) return;
      if (logic.loadGeneration != expectedGeneration ||
          logic.order != expectedOrder) {
        return;
      }
      final urls = res.data;
      final limit = urls.length < 5 ? urls.length : 5;
      for (var i = 0; i < limit; i++) {
        if (logic.loadGeneration != expectedGeneration ||
            logic.order != expectedOrder) {
          return;
        }
        final stream = readingData.loadImageNetwork(nextChapter, i, urls[i]);
        await for (final progress in stream) {
          if (progress.currentBytes == progress.expectedBytes) break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    } catch (_) {}
  });
}

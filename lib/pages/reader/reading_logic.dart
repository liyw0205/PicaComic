part of pica_reader;

extension PageControllerExtension on PageController {
  void animatedJumpToPage(int page) {
    final current = this.page?.round() ?? 0;
    if ((current - page).abs() > 1) {
      jumpToPage(page > current ? page - 1 : page + 1);
    }
    animateToPage(page,
        duration: const Duration(milliseconds: 300), curve: Curves.ease);
  }

  void jumpByDeviceType(int page) {
    if (StateController.find<ComicReadingPageLogic>().mouseScroll) {
      jumpToPage(page);
    } else {
      animatedJumpToPage(page);
    }
  }
}

class ComicReadingPageLogic extends StateController {
  ///控制页面, 用于非从上至下(连续)阅读方式
  late PageController pageController;

  ///用于从上至下(连续)阅读方式, 跳转至指定项目
  var itemScrollController = ItemScrollController();

  ///用于从上至下(连续)阅读方式, 获取当前滚动到的元素的序号
  var itemScrollListener = ItemPositionsListener.create();

  ///用于从上至下(连续)阅读方式, 控制滚动
  var scrollController = ScrollController(keepScrollOffset: true);

  ///用于从上至下(连续)阅读方式, 获取放缩大小
  PhotoViewController get photoViewController =>
      photoViewControllers[index] ?? photoViewControllers[0]!;

  var photoViewControllers = <int, PhotoViewController>{};

  ListenVolumeController? listenVolume;

  ScrollManager? scrollManager;

  String? errorMessage;

  void clearPhotoViewControllers() {
    photoViewControllers.forEach((key, value) => value.dispose());
    photoViewControllers.clear();
  }

  bool noScroll = false;

  bool mouseScroll = false;

  double currentScale = 1.0;

  bool get isCtrlPressed => HardwareKeyboard.instance.isControlPressed;

  final readerImages = ReaderImageController();
  final readerDisplay = ReaderImageDisplay();
  MemoryImage? translatedImage;
  int? translatedIndex;
  String? translatedLanguage;
  String? translatedScriptDigest;
  int? translatingGeneration;
  String? autoLanguage;
  String? autoScriptDigest;
  int? originalIndex;
  final autoImages = <int, MemoryImage>{};
  Timer? _refreshTimer;
  int _displayGeneration = 0;
  bool _observingTasks = false;
  bool _observingStyle = false;
  TranslationScope translationScope = TranslationScope();
  TranslationScope _displayScope = TranslationScope();
  var _visibleTranslationPages = <PageIdentity>{};
  bool deviceSettingsActive = false;
  int layoutGeneration = 0;
  late Map<int, String> _appliedReaderSettings;
  final _retiredControllers = <VoidCallback>[];

  String setting(int index) => reader_settings.ReaderSettings.instance
      .get(index, source: data.sourceKey, book: data.id);

  Map<int, String> _settingsSnapshot() => {
        for (final index in ReaderSettingsData.indices) index: setting(index),
      };

  void _readerSettingsChanged() {
    if (isDisposed) return;
    final next = _settingsSnapshot();
    final previous = _appliedReaderSettings;
    _appliedReaderSettings = next;
    if (next.entries.every((entry) => previous[entry.key] == entry.value))
      return;
    if (previous[9] != next[9] ||
        previous[ReaderSettingsData.firstPageIndex] !=
            next[ReaderSettingsData.firstPageIndex]) {
      // Rebuild the layout around the same original image, without reloading
      // the chapter or discarding its image and translation subscriptions.
      final page =
          length == 0 ? (index < 1 ? 1 : index) : index.clamp(1, length);
      final retired = <VoidCallback>[
        pageController.dispose,
        scrollController.dispose,
        ...photoViewControllers.values.map((controller) => controller.dispose),
      ];
      _retiredControllers.addAll(retired);
      photoViewControllers.clear();
      pageController = PageController(initialPage: _getPage(page));
      scrollController = ScrollController(keepScrollOffset: false);
      itemScrollController = ItemScrollController();
      scrollManager = null;
      noScroll = false;
      currentScale = 1;
      layoutGeneration++;
      index = page;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final controller in retired) {
          if (_retiredControllers.remove(controller)) controller();
        }
      });
    } else if (previous[41] != next[41]) {
      for (final controller in photoViewControllers.values) {
        controller.resetWithNewBoxFit(switch (next[41]) {
          '1' => BoxFit.fitWidth,
          '2' => BoxFit.fitHeight,
          _ => BoxFit.contain,
        });
      }
    }
    if (deviceSettingsActive) {
      if (previous[14] != next[14]) {
        unawaited(next[14] == '1' ? setKeepScreenOn() : cancelKeepScreenOn());
      }
      if (previous[76] != next[76]) {
        unawaited(applyFixedOrientation(int.parse(next[76]!)));
      }
      if (previous[81] != next[81]) {
        final frame = StateController.findOrNull<WindowFrameController>();
        next[81] == '1' && !tools ? frame?.setDarkTheme() : frame?.resetTheme();
      }
    }
    update();
  }

  void _translationStyleChanged() {
    final page = translatedIndex;
    final language = translatedLanguage;
    final scriptDigest = translatedScriptDigest;
    translatedImage = null;
    autoImages.clear();
    _displayScope.cancel();
    _displayScope = TranslationScope();
    _displayGeneration++;
    refreshTranslations();
    final generation = _displayGeneration;
    final scope = _displayScope;
    update();
    if (page == null ||
        language == null ||
        page >= urls.length ||
        originalIndex == page) return;
    final chapter = order;
    final url = urls[page];
    unawaited(() async {
      try {
        final bytes = await PageTranslation.instance.cachedImage(
            data.translationPage(chapter, page),
            language,
            () => data.translationBytes(chapter, page, url),
            scope: scope,
            scriptDigest: scriptDigest);
        if (isDisposed || generation != _displayGeneration) return;
        translatedImage = bytes == null ? null : MemoryImage(bytes);
        update();
      } catch (_) {
        // Keep the original visible when a new style cannot be rendered.
      }
    }());
  }

  void enableTranslationDisplay(String language, {String? scriptDigest}) {
    if (autoLanguage != language || autoScriptDigest != scriptDigest) {
      autoImages.clear();
      translatedImage = null;
      translatedIndex = null;
      translatedLanguage = translatedScriptDigest = null;
    }
    autoLanguage = language;
    autoScriptDigest = scriptDigest;
    originalIndex = null;
    if (!_observingTasks) {
      ReaderTranslationTasks.queue.addListener(refreshTranslations);
      _observingTasks = true;
    }
    refreshTranslations();
  }

  void disableTranslationDisplay() {
    if (_observingTasks) {
      ReaderTranslationTasks.queue.removeListener(refreshTranslations);
      _observingTasks = false;
    }
    _refreshTimer?.cancel();
    _displayScope.cancel();
    _displayScope = TranslationScope();
    _displayGeneration++;
    autoLanguage = null;
    autoScriptDigest = null;
    autoImages.clear();
    originalIndex = null;
  }

  void refreshTranslations() {
    final (first, count) = visibleImageRange;
    final pages = {
      for (var i = first.clamp(0, urls.length);
          i < (first + count).clamp(0, urls.length);
          i++)
        data.translationPage(order, i)
    };
    if (pages.length != _visibleTranslationPages.length ||
        !pages.containsAll(_visibleTranslationPages)) {
      translationScope.cancel();
      translationScope = TranslationScope();
      _visibleTranslationPages = pages;
    }
    TranslationPreparation.instance.setVisible(this, pages);
    final language = autoLanguage;
    final scriptDigest = autoScriptDigest;
    if (language == null || urls.isEmpty) return;
    final generation = ++_displayGeneration;
    _displayScope.cancel();
    final scope = _displayScope = TranslationScope();
    autoImages
        .removeWhere((index, _) => index < first || index >= first + count);
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 80), () async {
      for (var i = first.clamp(0, urls.length);
          i < (first + count).clamp(0, urls.length);
          i++) {
        if (generation != _displayGeneration ||
            isDisposed ||
            scope.isCancelled) {
          return;
        }
        if (originalIndex == i || autoImages.containsKey(i)) continue;
        try {
          final chapter = order;
          final url = urls[i];
          final bytes = await PageTranslation.instance.cachedImage(
              data.translationPage(chapter, i),
              language,
              () => data.translationBytes(chapter, i, url),
              scope: scope,
              scriptDigest: scriptDigest);
          if (generation != _displayGeneration || isDisposed) return;
          if (bytes != null) {
            autoImages[i] = MemoryImage(bytes);
            update();
          }
        } catch (_) {
          // The original stays visible if a cached translation cannot be read.
        }
      }
    });
  }

  List<bool> get requestedLoadingItems => readerImages.requested;

  int get preloadGeneration => readerImages.generation;

  // A chapter request can outlive a fast chapter switch. The token prevents
  // an older response from replacing the newly selected chapter.
  int _loadGeneration = 0;
  int get loadGeneration => _loadGeneration;
  bool loadInFlight = false;
  int? _imageFavoriteGeneration;
  bool get savingImageFavorite => _imageFavoriteGeneration == loadGeneration;

  void resetPreloadState() {
    disableTranslationDisplay();
    translationScope.cancel();
    translationScope = TranslationScope();
    _visibleTranslationPages.clear();
    TranslationPreparation.instance.clearVisible(this);
    translatedImage = null;
    translatedIndex = null;
    translatedLanguage = translatedScriptDigest = null;
    readerImages.reset();
    readerDisplay.reset();
    _loadGeneration++;
    loadInFlight = false;
  }

  void releaseImageTasks() {
    reader_settings.ReaderSettings.instance
        .removeListener(_readerSettingsChanged);
    deviceSettingsActive = false;
    for (final controller in _retiredControllers) {
      controller();
    }
    _retiredControllers.clear();
    if (_observingStyle) {
      TranslationDisplaySettings.instance
          .removeListener(_translationStyleChanged);
      _observingStyle = false;
    }
    disableTranslationDisplay();
    translationScope.cancel();
    _visibleTranslationPages.clear();
    TranslationPreparation.instance.clearVisible(this);
    _loadGeneration++;
    loadInFlight = false;
    readerImages.dispose();
    readerDisplay.dispose();
  }

  (int first, int count) get visibleImageRange {
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      final visible = itemScrollListener.itemPositions.value
          .where(
              (item) => item.itemTrailingEdge > 0 && item.itemLeadingEdge < 1)
          .map((item) => item.index)
          .toList()
        ..sort();
      if (visible.isNotEmpty) {
        return (visible.first, visible.last - visible.first + 1);
      }
    }
    final first = readingMethod.isTwoPage ? _getIndex(index) : index;
    final count =
        readingMethod.isTwoPage && !(singlePageForFirstScreen && first == 1)
            ? 2
            : 1;
    return (first - 1, count);
  }

  /// Whether the previous-chapter transition should open at its last page.
  /// This is consumed after the new chapter has been laid out.
  bool jumpToLastPageOnChapterLoad = false;

  /// 双页模式下是否在第一页时显示单页
  bool get singlePageForFirstScreen =>
      setting(ReaderSettingsData.firstPageIndex) == '1';

  var focusNode = FocusNode();

  int _getIndex(int initPage) {
    if (readingMethod.isTwoPage) {
      if (singlePageForFirstScreen) {
        return initPage == 1 ? 1 : initPage ~/ 2 * 2;
      }
      return initPage % 2 == 1 ? initPage : initPage - 1;
    } else {
      return initPage;
    }
  }

  int _getPage(int initPage) {
    if (readingMethod.isTwoPage) {
      return singlePageForFirstScreen ? initPage ~/ 2 + 1 : (initPage + 1) ~/ 2;
    } else {
      return initPage;
    }
  }

  ComicReadingPageLogic(
      this.order, this.data, int initialPage, this.updateHistory) {
    TranslationDisplaySettings.instance.addListener(_translationStyleChanged);
    _observingStyle = true;
    if (initialPage <= 0) {
      initialPage = 1;
    }
    pageController = PageController(initialPage: _getPage(initialPage));
    _index = initialPage;
    _appliedReaderSettings = _settingsSnapshot();
    reader_settings.ReaderSettings.instance.addListener(_readerSettingsChanged);
    order <= 0 ? order = 1 : order;
    itemScrollListener.itemPositions.addListener(() {
      final visible = itemScrollListener.itemPositions.value
          .where(
              (item) => item.itemTrailingEdge > 0 && item.itemLeadingEdge < 1)
          .map((item) => item.index)
          .toList()
        ..sort();
      if (visible.isEmpty) return;
      var newIndex = visible.first + 1;
      if (newIndex != index) {
        index = newIndex;
        update();
      } else {
        if (readerImages.updateWindow(visible.first,
            visibleCount: visible.last - visible.first + 1)) {
          refreshTranslations();
          update();
        }
      }
    });
  }

  final void Function() updateHistory;

  ReadingData data;

  bool isLoading = true;

  ///旋转方向: null-跟随系统, false-竖向, true-横向
  bool? rotation;

  Future<void> applyFixedOrientation(int setting) {
    final orientations = switch (setting) {
      0 => DeviceOrientation.values,
      1 => [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
      2 => [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ],
      _ => throw ArgumentError.value(setting, 'setting'),
    };
    rotation = null;
    update();
    return SystemChrome.setPreferredOrientations(orientations);
  }

  ///是否应该显示悬浮按钮, 为-1表示显示上一章, 为0表示不显示, 为1表示显示下一章
  int showFloatingButtonValue = 0;

  double fABValue = 0;

  void showFloatingButton(int value) {
    if (value == 0) {
      if (showFloatingButtonValue != 0) {
        showFloatingButtonValue = 0;
        fABValue = 0;
        update();
      }
    }
    if (value == 1 && showFloatingButtonValue == 0) {
      showFloatingButtonValue = 1;
      update();
    } else if (value == -1 && showFloatingButtonValue == 0 && order != 1) {
      showFloatingButtonValue = -1;
      update();
    }
  }

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  late int _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  int get index => _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  set index(int value) {
    _index = value;
    if (urls.isNotEmpty) {
      final (first, count) = visibleImageRange;
      readerImages.updateWindow(first, visibleCount: count);
      refreshTranslations();
    }
    for (var element in _indexChangeCallbacks) {
      element(value);
    }
    updateHistory();
  }

  final _indexChangeCallbacks = <void Function(int)>[];

  void addIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.add(callback);
  }

  void removeIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.remove(callback);
  }

  ///当前的章节位置, 从1开始
  int order;

  ///工具栏是否打开
  bool tools = false;

  ///是否显示设置窗口
  bool showSettings = false;

  ///所有的图片链接
  var urls = <String>[];

  void reload() {
    resetPreloadState();
    jumpToLastPageOnChapterLoad = false;
    index = 1;
    pageController = PageController(initialPage: 1);
    isLoading = true;
    update();
  }

  void change() {
    resetPreloadState();
    jumpToLastPageOnChapterLoad = false;
    urls = [];
    errorMessage = null;
    isLoading = true;
    update();
  }

  ReadingMethod get readingMethod =>
      ReadingMethod.values[int.parse(setting(9)) - 1];

  bool get isContinuousMode =>
      readingMethod == ReadingMethod.topToBottomContinuously;

  bool get isAtScrollStart =>
      scrollController.hasClients &&
      scrollController.position.pixels <=
          scrollController.position.minScrollExtent + 2;

  bool get isAtScrollEnd =>
      scrollController.hasClients &&
      scrollController.position.pixels >=
          scrollController.position.maxScrollExtent - 2;

  bool get isAtChapterEnd =>
      isContinuousMode &&
      data.hasEp &&
      order < (data.eps?.length ?? 1) &&
      isAtScrollEnd;

  bool get isAtChapterStart =>
      isContinuousMode && data.hasEp && order > 1 && isAtScrollStart;

  void jumpToNextPage() {
    if (isAtChapterEnd) {
      jumpToNextChapter();
      return;
    }
    if (readingMethod.index < 3) {
      pageController.jumpToPage(index + 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      scrollController.jumpTo(scrollController.position.pixels + 600);
    } else {
      pageController.jumpToPage(pageController.page!.round() + 1);
    }
  }

  void jumpToLastPage() {
    if (isAtChapterStart) {
      jumpToLastChapter(jumpToLast: true);
      return;
    }
    if (readingMethod.index < 3) {
      pageController.jumpToPage(index - 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      scrollController.jumpTo(scrollController.position.pixels - 600);
    } else {
      pageController.jumpToPage(pageController.page!.round() - 1);
    }
  }

  void jumpToPage(int i, [bool updateWidget = false]) {
    i = i.clamp(1, length);
    readerImages.updateWindow(i - 1);
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      itemScrollController.jumpTo(index: i - 1);
    } else if (!readingMethod.isTwoPage) {
      pageController.jumpToPage(i);
    } else {
      var index = singlePageForFirstScreen ? i ~/ 2 + 1 : (i + 1) ~/ 2;
      pageController.jumpToPage(index);
    }
    if (index != i) {
      index = i;
    }
    if (updateWidget) {
      update(["ToolBar"]);
    }
  }

  void jumpByDeviceType(int page) {
    Future.microtask(() {
      if (mouseScroll) {
        pageController.jumpToPage(page);
      } else {
        pageController.animatedJumpToPage(page);
      }
    });
  }

  void jumpToNextChapter() {
    if (isLoading || loadInFlight) return;
    var eps = data.eps;
    jumpToLastPageOnChapterLoad = false;
    showFloatingButtonValue = 0;
    if (!data.hasEp || order == eps?.length) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        if (readingMethod.index < 3) {
          jumpByDeviceType(urls.length);
        } else if (readingMethod == ReadingMethod.twoPage) {
          jumpByDeviceType((urls.length % 2 + urls.length) ~/ 2);
        }
      } else {
        jumpToPage(urls.length);
        index = urls.length;
        update(["ToolBar"]);
      }
      return;
    }
    order += 1;
    resetPreloadState();
    urls = [];
    isLoading = true;
    tools = false;
    index = 1;
    pageController = PageController(initialPage: 1);
    clearPhotoViewControllers();
    update();
  }

  void jumpToChapter(int index) {
    jumpToLastPageOnChapterLoad = false;
    order = index;
    resetPreloadState();
    urls = [];
    isLoading = true;
    tools = false;
    this.index = 1;
    pageController = PageController(initialPage: 1);
    clearPhotoViewControllers();
    update();
  }

  void jumpToLastChapter({bool jumpToLast = false}) {
    if (isLoading || loadInFlight) return;
    jumpToLastPageOnChapterLoad = false;
    showFloatingButtonValue = 0;
    if (order == 1 || !data.hasEp) {
      if (readingMethod != ReadingMethod.topToBottomContinuously) {
        jumpByDeviceType(1);
      } else {
        jumpToPage(1);
        index = 1;
        update(["ToolBar"]);
      }
      return;
    }

    order -= 1;
    resetPreloadState();
    urls = [];
    isLoading = true;
    tools = false;
    pageController = PageController(initialPage: 1);
    index = 1;
    clearPhotoViewControllers();
    jumpToLastPageOnChapterLoad = jumpToLast;
    update();
  }

  ///当前章节的长度
  int get length => urls.length;

  ({int ep, int page}) get historyPosition {
    if (data.hasEp) {
      if (order == 1 && index == 1) {
        return (ep: 0, page: 0);
      }
      return (ep: order, page: index);
    }
    if (index == 1) {
      return (ep: 0, page: 0);
    }
    return (ep: 1, page: index);
  }

  /// 是否处于自动翻页状态
  bool runningAutoPageTurning = false;
  int _autoPageTurningGeneration = 0;

  void stopAutoPageTurning() {
    runningAutoPageTurning = false;
    _autoPageTurningGeneration++;
  }

  /// 自动翻页
  Future<void> autoPageTurning() async {
    final generation = ++_autoPageTurningGeneration;
    if (isDisposed || !runningAutoPageTurning) {
      return;
    }
    while (!isDisposed &&
        runningAutoPageTurning &&
        generation == _autoPageTurningGeneration) {
      if (index >= urls.length - 1) {
        runningAutoPageTurning = false;
        update();
        return;
      }
      final sec = int.parse(setting(33));
      for (int i = 0; i < sec * 10; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (isDisposed ||
            !runningAutoPageTurning ||
            generation != _autoPageTurningGeneration) {
          return;
        }
      }
      if (isDisposed ||
          !runningAutoPageTurning ||
          generation != _autoPageTurningGeneration) {
        return;
      }
      jumpToNextPage();
    }
  }

  void refresh_() {
    resetPreloadState();
    jumpToLastPageOnChapterLoad = false;
    pageController = PageController(initialPage: 1);
    itemScrollController = ItemScrollController();
    itemScrollListener = ItemPositionsListener.create();
    scrollController = ScrollController(keepScrollOffset: true);
    clearPhotoViewControllers();
    noScroll = false;
    currentScale = 1.0;
    showFloatingButtonValue = 0;
    index = 1;
    urls.clear();
    isLoading = true;
    tools = false;
    showSettings = false;
    update();
  }

  bool isFullScreen = false;

  void fullscreen() {
    const channel = MethodChannel("pica_comic/full_screen");
    channel.invokeMethod("set", !isFullScreen);
    isFullScreen = !isFullScreen;
    focusNode.requestFocus();

    if (isFullScreen) {
      StateController.find<WindowFrameController>().hideWindowFrame();
    } else {
      StateController.find<WindowFrameController>().showWindowFrame();
    }
  }

  void handleKeyboard(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      bool reverse = setting(9) == "2" || setting(9) == "6";
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
        case LogicalKeyboardKey.arrowRight:
          reverse ? jumpToLastPage() : jumpToNextPage();
        case LogicalKeyboardKey.arrowUp:
        case LogicalKeyboardKey.arrowLeft:
          reverse ? jumpToNextPage() : jumpToLastPage();
        case LogicalKeyboardKey.f12:
          fullscreen();
      }
    }
  }

  late final void Function() openEpsView;
}

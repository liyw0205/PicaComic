part of pica_reader;

extension ToolBar on ComicReadingPage {
  bool get isReversed => readerSetting(9) == "2" || readerSetting(9) == "6";

  ///构建底部工具栏
  Widget buildBottomToolBar(
      ComicReadingPageLogic logic, BuildContext context, bool showEps) {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: StateBuilder<ComicReadingPageLogic>(
        id: "ToolBar",
        builder: (logic) {
          var text = "E${logic.order} : P${logic.index}";
          if (logic.order == 0) {
            text = "P${logic.index}";
          }

          Widget child = SizedBox(
            height: 105 + MediaQuery.of(context).padding.bottom,
            child: Column(
              children: [
                const SizedBox(
                  height: 8,
                ),
                Row(
                  children: [
                    const SizedBox(
                      width: 8,
                    ),
                    IconButton.filledTonal(
                        onPressed: () => !isReversed
                            ? logic.jumpToLastChapter()
                            : logic.jumpToNextChapter(),
                        icon: const Icon(Icons.first_page)),
                    Expanded(
                      child: buildSlider(logic),
                    ),
                    IconButton.filledTonal(
                        onPressed: () => !isReversed
                            ? logic.jumpToNextChapter()
                            : logic.jumpToLastChapter(),
                        icon: const Icon(Icons.last_page)),
                    const SizedBox(
                      width: 8,
                    ),
                  ],
                ),
                Row(
                  children: [
                    const SizedBox(
                      width: 16,
                    ),
                    Container(
                      height: 24,
                      padding: const EdgeInsets.fromLTRB(6, 2, 6, 0),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.tertiaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(text),
                    ),
                    const Spacer(),
                    if (App.isWindows)
                      Tooltip(
                        message: "${"全屏".tl}(F12)",
                        child: IconButton(
                          icon: const Icon(Icons.fullscreen),
                          onPressed: () {
                            logic.fullscreen();
                          },
                        ),
                      ),
                    if (App.isAndroid && logic.setting(76) == "0")
                      Tooltip(
                        message: "屏幕方向".tl,
                        child: IconButton(
                          icon: () {
                            if (logic.rotation == null) {
                              return const Icon(Icons.screen_rotation_alt);
                            } else if (logic.rotation == false) {
                              return const Icon(Icons.screen_lock_portrait);
                            } else {
                              return const Icon(Icons.screen_lock_landscape);
                            }
                          }.call(),
                          onPressed: () {
                            if (logic.rotation == null) {
                              logic.rotation = false;
                              logic.update();
                              SystemChrome.setPreferredOrientations([
                                DeviceOrientation.portraitUp,
                                DeviceOrientation.portraitDown,
                              ]);
                            } else if (logic.rotation == false) {
                              logic.rotation = true;
                              logic.update();
                              SystemChrome.setPreferredOrientations([
                                DeviceOrientation.landscapeLeft,
                                DeviceOrientation.landscapeRight
                              ]);
                            } else {
                              logic.rotation = null;
                              logic.update();
                              SystemChrome.setPreferredOrientations(
                                  DeviceOrientation.values);
                            }
                          },
                        ),
                      ),
                    Tooltip(
                      message: "收藏图片".tl,
                      child: IconButton(
                        icon: const Icon(Icons.favorite_outline),
                        onPressed: logic.savingImageFavorite
                            ? null
                            : () async {
                                if (logic.savingImageFavorite ||
                                    !_isCurrentReader(logic)) {
                                  return;
                                }
                                final chapter = logic.order;
                                final generation = logic.loadGeneration;
                                bool isCurrent() =>
                                    _isCurrentReader(logic) &&
                                    chapter == logic.order &&
                                    generation == logic.loadGeneration;
                                logic._imageFavoriteGeneration = generation;
                                logic.update(["ToolBar"]);
                                try {
                                  final favorite =
                                      await _persistentCurrentImage();
                                  if (favorite != null) {
                                    if (!ImageFavoriteManager.exist(favorite.id,
                                        favorite.ep, favorite.page)) {
                                      await ImageFavoriteManager.add(favorite);
                                      if (isCurrent()) {
                                        showToast(message: "已添加至图片收藏".tl);
                                      }
                                    } else {
                                      await ImageFavoriteManager.delete(
                                          favorite);
                                      if (isCurrent()) {
                                        showToast(message: "已取消图片收藏".tl);
                                      }
                                    }
                                  }
                                } catch (e) {
                                  if (isCurrent()) {
                                    showToast(message: e.toString());
                                  }
                                } finally {
                                  if (logic._imageFavoriteGeneration ==
                                      generation) {
                                    logic._imageFavoriteGeneration = null;
                                  }
                                  if (_isCurrentReader(logic)) {
                                    logic.update(["ToolBar"]);
                                  }
                                }
                              },
                      ),
                    ),
                    Tooltip(
                      message: "自动翻页".tl,
                      child: IconButton(
                        icon: logic.runningAutoPageTurning
                            ? const Icon(Icons.timer)
                            : const Icon(Icons.timer_sharp),
                        onPressed: () {
                          logic.runningAutoPageTurning =
                              !logic.runningAutoPageTurning;
                          logic.update();
                          unawaited(logic.autoPageTurning());
                        },
                      ),
                    ),
                    if (showEps)
                      Tooltip(
                        message: "章节".tl,
                        child: IconButton(
                          icon: const Icon(Icons.format_list_numbered),
                          onPressed: openEpsDrawer,
                        ),
                      ),
                    Tooltip(
                      message: "保存图片".tl,
                      child: IconButton(
                        icon: const Icon(Icons.save_alt),
                        onPressed: () => unawaited(saveCurrentImage()),
                      ),
                    ),
                    Tooltip(
                      message: "分享".tl,
                      child: IconButton(
                        icon: const Icon(Icons.share),
                        onPressed: () => unawaited(share()),
                      ),
                    ),
                    const SizedBox(
                      width: 5,
                    )
                  ],
                )
              ],
            ),
          );

          child = Material(
            borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16), topRight: Radius.circular(16)),
            surfaceTintColor: Theme.of(context).colorScheme.surfaceTint,
            elevation: 3,
            child: child,
          );

          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            reverseDuration: const Duration(milliseconds: 150),
            switchInCurve: Curves.fastOutSlowIn,
            transitionBuilder: (Widget child, Animation<double> animation) {
              var tween = Tween<Offset>(
                  begin: const Offset(0, 1), end: const Offset(0, 0));
              return SlideTransition(
                position: tween.animate(animation),
                child: child,
              );
            },
            child: logic.tools
                ? child
                : const SizedBox(
                    width: 0,
                    height: 0,
                  ),
          );
        },
      ),
    );
  }

  Widget buildSlider(ComicReadingPageLogic logic) {
    if (logic.tools &&
        logic.index != 0 &&
        logic.index != logic.urls.length + 1) {
      return CustomSlider(
        value: logic.index.toDouble(),
        min: 1,
        reversed: isReversed,
        max: logic.urls.length.toDouble(),
        divisions: logic.urls.length - 1,
        onChanged: (i) {
          if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
            logic.jumpToPage(i.toInt());
            logic.index = i.toInt();
            logic.update();
          } else {
            logic.index = i.toInt();
            logic.jumpToPage(i.toInt());
            logic.update();
          }
        },
      );
    } else {
      return const SizedBox(
        height: 0,
      );
    }
  }

  Iterable<Widget> buildButtons(
      ComicReadingPageLogic logic, BuildContext context) sync* {
    if (context.width > context.height && logic.setting(4) == '1') {
      if (logic.setting(9) != "4" &&
          logic.readingMethod != ReadingMethod.topToBottom) {
        yield Positioned(
          left: 12,
          top: MediaQuery.of(context).size.height / 2 - 25,
          child: Button.icon(
            icon: const Icon(Icons.keyboard_arrow_left),
            onPressed: () {
              if (logic.setting(0) == '1') {
                return;
              }
              switch (logic.readingMethod) {
                case ReadingMethod.rightToLeft:
                case ReadingMethod.twoPageReversed:
                  logic.jumpToNextPage();
                default:
                  logic.jumpToLastPage();
              }
            },
            size: 24,
          ),
        );
      }
      if (logic.setting(9) != "4" &&
          logic.readingMethod != ReadingMethod.topToBottom) {
        yield Positioned(
          right: 12,
          top: MediaQuery.of(context).size.height / 2 - 25,
          child: Button.icon(
            icon: const Icon(Icons.keyboard_arrow_right),
            onPressed: () {
              if (logic.setting(0) == "1") {
                return;
              }
              switch (logic.readingMethod) {
                case ReadingMethod.rightToLeft:
                case ReadingMethod.twoPageReversed:
                  logic.jumpToLastPage();
                default:
                  logic.jumpToNextPage();
              }
            },
            size: 24,
          ),
        );
      }
      yield Positioned(
        left: 4,
        top: 4 + MediaQuery.of(context).padding.top,
        child: IconButton(
          iconSize: 24,
          icon: const Icon(Icons.close),
          onPressed: () => App.globalBack(),
        ),
      );
    }
  }

  ///构建顶部工具栏
  Widget buildTopToolBar(
      ComicReadingPageLogic comicReadingPageLogic, BuildContext context) {
    return Positioned(
      top: 0,
      child: StateBuilder<ComicReadingPageLogic>(
        id: "ToolBar",
        builder: (logic) => AnimatedSwitcher(
          duration: const Duration(milliseconds: 150),
          reverseDuration: const Duration(milliseconds: 150),
          switchInCurve: Curves.fastOutSlowIn,
          child: comicReadingPageLogic.tools
              ? Material(
                  surfaceTintColor: Theme.of(context).colorScheme.surfaceTint,
                  elevation: 3,
                  shadowColor:
                      Theme.of(context).colorScheme.shadow.withOpacity(0.3),
                  child: SizedBox(
                    width: MediaQuery.of(context).size.width,
                    child: Row(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                          child: Tooltip(
                            message: "返回".tl,
                            child: IconButton(
                              iconSize: 25,
                              icon: const Icon(Icons.arrow_back_outlined),
                              onPressed: () => App.globalBack(),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Container(
                            height: 50,
                            constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.of(context).size.width - 75),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(
                                readingData.title,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 20),
                              ),
                            ),
                          ),
                        ),
                        if (readingData is CustomReadingData ||
                            readingData is PicacgReadingData ||
                            readingData is EhReadingData ||
                            readingData is JmReadingData ||
                            readingData is NhentaiReadingData)
                          IconButton(
                            tooltip: '已保存评论'.tl,
                            icon: const Icon(Icons.comment_outlined),
                            onPressed: () {
                              if (!_isCurrentReader(logic)) return;
                              Navigator.of(context)
                                  .push(MaterialPageRoute<void>(
                                      builder: (_) => SavedCommentsPage(
                                            source: readingData.sourceKey,
                                            comicId: readingData.id,
                                            title: readingData.title,
                                            chapterId: readingData
                                                        is CustomReadingData ||
                                                    readingData is JmReadingData
                                                ? readingData.eps?.keys
                                                    .elementAtOrNull(
                                                        logic.order - 1)
                                                : null,
                                          )));
                            },
                          ),
                        if (ReaderTranslationTasks.available)
                          _translationMenu(context, logic),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                          child: Tooltip(
                            message: "阅读设置".tl,
                            child: IconButton(
                              iconSize: 25,
                              icon: const Icon(Icons.settings),
                              onPressed: () => showSettings(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ).paddingTop(MediaQuery.of(context).padding.top),
                )
              : const SizedBox(
                  width: 0,
                  height: 0,
                ),
          transitionBuilder: (Widget child, Animation<double> animation) {
            var tween = Tween<Offset>(
                begin: const Offset(0, -1), end: const Offset(0, 0));
            return SlideTransition(
              position: tween.animate(animation),
              child: child,
            );
          },
        ),
      ),
    );
  }

  Widget _translationMenu(BuildContext context, ComicReadingPageLogic logic) {
    final index = logic.index - 1;
    final showing =
        logic.translatedImage != null && logic.translatedIndex == index ||
            logic.autoImages.containsKey(index) && logic.originalIndex != index;
    final busy = logic.translatingGeneration == logic.loadGeneration;
    return PopupMenuButton<String>(
      tooltip: '图片翻译'.tl,
      icon: busy
          ? const SizedBox.square(
              dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.translate),
      onSelected: (action) =>
          unawaited(_handleTranslation(context, logic, index, action)),
      itemBuilder: (_) => [
        PopupMenuItem(
            value: showing ? 'original' : 'translate',
            enabled: !busy && index >= 0 && index < logic.urls.length,
            child: Text(showing ? '显示原图'.tl : '翻译当前页'.tl)),
        PopupMenuItem(
            value: 'replace',
            enabled: !busy && index >= 0 && index < logic.urls.length,
            child: Text('重新翻译当前页'.tl)),
        PopupMenuItem(
            value: 'recognize',
            enabled: !busy && index >= 0 && index < logic.urls.length,
            child: Text('重新识别并翻译'.tl)),
        PopupMenuItem(
            value: 'text',
            enabled: index >= 0 && index < logic.urls.length,
            child: Text('本页译文'.tl)),
        PopupMenuItem(
            value: 'chapter',
            enabled: !busy && logic.urls.isNotEmpty,
            child: Text('预翻译本章'.tl)),
        PopupMenuItem(value: 'tasks', child: Text('翻译任务'.tl)),
        PopupMenuItem(value: 'glossary', child: Text('本书术语表'.tl)),
        PopupMenuItem(value: 'display', child: Text('译文显示'.tl)),
        CheckedPopupMenuItem(
            value: 'book',
            checked: logic.autoLanguage != null,
            enabled: !busy && logic.urls.isNotEmpty,
            child: Text('按书自动翻译'.tl)),
        PopupMenuItem(
            value: 'settings', enabled: !busy, child: Text('图片翻译设置'.tl)),
      ],
    );
  }

  Future<void> _handleTranslation(BuildContext context,
      ComicReadingPageLogic logic, int index, String action) async {
    if (!_isCurrentReader(logic)) return;
    if (action == 'text') {
      final generation = logic.loadGeneration, order = logic.order;
      bool current() => context.mounted && _isCurrentReader(logic) &&
          logic.loadGeneration == generation && logic.order == order &&
          logic.index - 1 == index;
      try {
        final manual = logic.translatedIndex == index;
        final config = !manual && logic.autoLanguage == null
            ? await TranslationConfig.load() : null;
        if (!current()) return;
        final language = manual ? logic.translatedLanguage
            : logic.autoLanguage ?? config?.target;
        final script = manual ? logic.translatedScriptDigest
            : logic.autoLanguage != null ? logic.autoScriptDigest : config?.scriptDigest;
        final entry = language == null ? null : PageTranslation.instance.entryFor(
            readingData.translationPage(order, index), language, scriptDigest: script);
        if (entry == null || entry.blocks.isEmpty) {
          showToast(message: '本页暂无译文'.tl);
        } else {
          await showPageTranslationText(context, entry);
        }
      } catch (_) {
        if (current()) showToast(message: '无法读取本页译文'.tl);
      }
      return;
    }
    if (action == 'display') {
      await showTranslationDisplaySettings(context);
      return;
    }
    if (action == 'tasks') {
      App.to(context, () => const ChapterTranslationTasksPage());
      return;
    }
    if (action == 'glossary') {
      try {
        final config = await TranslationConfig.load();
        if (!context.mounted || !_isCurrentReader(logic)) return;
        App.to(
            context,
            () => TranslationGlossaryPage(
                source: readingData.sourceKey,
                book: readingData.id,
                title: readingData.title,
                language: config?.target ?? TranslationConfig.languages.first));
      } catch (_) {
        showToast(message: '无法读取翻译设置'.tl);
      }
      return;
    }
    if (action == 'original') {
      logic.originalIndex = index;
      logic.translatedImage = null;
      logic.translatedIndex = null;
      logic.update();
      return;
    }
    final generation = logic.loadGeneration;
    bool current() =>
        _isCurrentReader(logic) && logic.loadGeneration == generation;
    if (logic.translatingGeneration == generation) return;
    final order = logic.order;
    final urls = logic.urls;
    logic.translatingGeneration = generation;
    logic.update(['ToolBar']);
    try {
      var config = await TranslationConfig.load();
      if (config == null || action == 'settings') {
        if (!current() || !context.mounted) return;
        config = await showDialog<TranslationConfig>(
            context: context,
            builder: (_) => TranslationSettingsDialog(config));
        if (config == null) return;
        if (action == 'settings') {
          if (current() &&
              logic.autoLanguage != null &&
              (logic.autoLanguage != config.target ||
                  logic.autoScriptDigest != config.scriptDigest)) {
            logic.enableTranslationDisplay(config.target,
                scriptDigest: config.scriptDigest);
            ReaderTranslationTasks.enqueue(
                readingData, order, urls.length, config);
            logic.update();
          }
          return;
        }
      }
      if (!current()) return;
      if (action == 'book') {
        final enabled = logic.autoLanguage == null;
        ReaderTranslationTasks.queue
            .setEnabled(readingData.sourceKey, readingData.id, enabled);
        if (enabled) {
          logic.enableTranslationDisplay(config.target,
              scriptDigest: config.scriptDigest);
          ReaderTranslationTasks.enqueue(
              readingData, order, urls.length, config);
        } else {
          logic.disableTranslationDisplay();
          logic.translatedImage = null;
        }
        logic.update();
        return;
      }
      if (action == 'chapter') {
        ReaderTranslationTasks.enqueue(readingData, order, urls.length, config);
        if (context.mounted)
          App.to(context, () => const ChapterTranslationTasksPage());
        return;
      }
      if (index < 0 || index >= urls.length) return;
      final id = readingData.translationPage(order, index);
      final glossary =
          PageTranslation.instance.glossary(id.source, id.book, config.target);
      final result = await PageTranslation.instance.translate(
          id,
          config.target,
          () => readingData.translationBytes(order, index, urls[index]),
          (lines) => config!.translate(lines,
              glossary: glossary, beforeSend: PageTranslation.markSending),
          manualSendBoundary: true,
          scriptDigest: config.scriptDigest,
          scope: logic.translationScope,
          bookTitle: readingData.title,
          replace: action == 'replace',
          refreshOcr: action == 'recognize');
      if (!current()) return;
      logic.translatedIndex = index;
      logic.translatedLanguage = config.target;
      logic.translatedScriptDigest = config.scriptDigest;
      logic.originalIndex = null;
      logic.translatedImage = result == null ? null : MemoryImage(result);
      logic.update();
      if (result == null) showToast(message: '本页没有需要替换的文字'.tl);
    } on TranslationCancelledException {
      // Leaving a page before its request starts is not a translation failure.
    } catch (e) {
      if (current()) {
        showToast(
            message: e is TranslationError
                ? e.message.tl
                : '图片翻译失败，请检查模型下载和服务设置'.tl);
      }
    } finally {
      if (current()) {
        logic.translatingGeneration = null;
        logic.update(['ToolBar']);
      }
    }
  }

  ///显示当前的章节和页面位置
  Widget buildPageInfoText(
      ComicReadingPageLogic comicReadingPageLogic, BuildContext context) {
    return Positioned(
      bottom: MediaQuery.of(context).viewPadding.bottom + 12,
      left: MediaQuery.of(context).viewPadding.left + 16,
      right: MediaQuery.of(context).viewPadding.right + 16,
      child: StateBuilder<ComicReadingPageLogic>(
        id: "ToolBar",
        builder: (logic) {
          if (logic.tools) return const SizedBox.shrink();
          var epName = readingData.eps?.values
                  .elementAtOrNull(comicReadingPageLogic.order - 1) ??
              "E1";
          if (epName.length > 8) {
            epName = "${epName.substring(0, 8)}...";
          }
          var text = readingData.hasEp
              ? "$epName : ${comicReadingPageLogic.index}/${comicReadingPageLogic.urls.length}"
              : "${comicReadingPageLogic.index}/${comicReadingPageLogic.urls.length}";
          final pageInfo = Stack(
            children: [
              Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 1.4
                    ..color = (useDarkBackground ||
                            Theme.of(context).brightness == Brightness.dark)
                        ? Colors.black
                        : Colors.white,
                ),
              ),
              Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  color: useDarkBackground ? Colors.white : null,
                ),
              ),
            ],
          );
          return IgnorePointer(
            child: LayoutBuilder(builder: (context, constraints) {
              final showPage = logic.setting(57) == '1';
              final showStatus =
                  logic.setting(ReaderSettingsData.statusIndex) == '1';
              return Row(children: [
                Expanded(child: showPage ? pageInfo : const SizedBox.shrink()),
                if (showPage && showStatus) const SizedBox(width: 12),
                if (showStatus)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * (showPage ? 0.65 : 1)),
                    child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: ReaderStatusInfo()),
                  ),
              ]);
            }),
          );
        },
      ),
    );
  }
}

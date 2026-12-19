part of 'components.dart';

mixin _ReadProgressListObserver on StateController {
  bool _observingReadProgress = false;

  void observeReadProgress() {
    if (_observingReadProgress) return;
    _observingReadProgress = true;
    ReadProgressFilter.instance.changes.addListener(update);
  }

  @override
  void dispose() {
    if (_observingReadProgress) {
      ReadProgressFilter.instance.changes.removeListener(update);
    }
    super.dispose();
  }
}

class ComicsPageLogic<T> extends StateController
    with _ReadProgressListObserver {
  bool loading = true;

  ///用于正常模式下的漫画数据储存
  List<T>? comics;

  ///用于分页模式下的漫画数据储存
  Map<int, List<T>>? dividedComics;

  ///错误信息, null表示没有错误
  String? message;

  String? paginationError;

  /// 最大页数, 为null表示不知道或者无穷
  int? maxPage;

  ///当前的页面序号
  int current = 1;

  ///是否正在获取数据， 用于在顺序浏览模式下， 避免同时进行多个网络请求
  bool loadingData = false;

  bool showFloatingButton = true;

  bool pageSelectionInFlight = false;

  int _generation = 0;

  Future<void> get(Future<Res<List<T>>> Function(int) getComics) async {
    if (loadingData) return;
    final generation = _generation;
    final firstPage = comics == null;
    final requestedPage = firstPage ? 1 : current;
    loadingData = true;
    Future.microtask(() => update());
    try {
      final res = await getComics(requestedPage);
      if (generation != _generation) return;
      if (firstPage) {
        if (res.error) {
          message = res.errorMessage;
        } else {
          comics = List.of(res.data);
          dividedComics = {1: res.data};
          maxPage = res.subData is int ? res.subData as int : null;
          if (res.data.isEmpty && (maxPage == null || maxPage! < 1)) {
            maxPage = 1;
          }
        }
      } else {
        if (res.error) {
          paginationError = res.errorMessage ?? "Network Error";
        } else {
          if (res.subData is int) maxPage = res.subData as int;
          dividedComics![requestedPage] = res.data;
          if (maxPage != null && current > maxPage! && maxPage! > 0) {
            current = maxPage!;
          }
          paginationError = null;
        }
      }
    } catch (e) {
      if (generation == _generation) {
        if (firstPage) {
          message = e.toString();
        } else {
          paginationError = e.toString();
        }
      }
    } finally {
      if (generation == _generation) {
        loading = false;
        loadingData = false;
        update();
      }
    }
  }

  int _emptyPageCount = 0;

  Future<void> loadNextPage(
      Future<Res<List<T>>> Function(int) getComics) async {
    if (maxPage != null && current >= maxPage!) return;
    if (paginationError != null) return;
    if (loadingData) return;
    final generation = _generation;
    final requestedPage = current + 1;
    loadingData = true;
    Future.microtask(() => update());
    try {
      final res = await getComics(requestedPage);
      if (generation != _generation) return;
      if (res.error) {
        paginationError = res.errorMessage ?? "Network Error";
      } else if (res.data.isEmpty) {
        paginationError = null;
        if (res.subData is int) maxPage = res.subData as int;
        _emptyPageCount++;
        if (_emptyPageCount > 3 && maxPage == null) {
          // Filtering can make a valid page empty; stop only after repeated empty pages.
          maxPage = requestedPage;
        }
        current = requestedPage;
      } else {
        paginationError = null;
        _emptyPageCount = 0;
        if (res.subData is int) maxPage = res.subData as int;
        comics!.addAll(res.data);
        current = requestedPage;
      }
    } catch (e) {
      if (generation == _generation) paginationError = e.toString();
    } finally {
      if (generation == _generation) {
        loadingData = false;
        update();
      }
    }
  }

  Future<void> retryNextPage(
      Future<Res<List<T>>> Function(int) getComics) async {
    if (paginationError == null) return;
    paginationError = null;
    await loadNextPage(getComics);
  }

  Future<void> retryCurrentPage(
      Future<Res<List<T>>> Function(int) getComics) async {
    if (paginationError == null || loadingData) return;
    paginationError = null;
    loading = true;
    await get(getComics);
  }

  @override
  void dispose() {
    _generation++;
    loadingData = false;
    super.dispose();
  }

  @override
  void refresh() {
    _generation++;
    loading = true;
    comics = null;
    dividedComics = null;
    current = 1;
    maxPage = null;
    _emptyPageCount = 0;
    paginationError = null;
    loadingData = false;
    message = null;
    update();
  }
}

/// 漫画列表页面
///
/// T为漫画信息模型
abstract class ComicsPage<T extends BaseComic> extends StatelessWidget {
  const ComicsPage({super.key});

  ///标题
  String? get title;

  /// 是否居中标题
  bool get centerTitle => true;

  /// 获取图片, 参数为页面序号, **从1开始**
  ///
  /// 返回值Res的subData为页面总数
  Future<Res<List<T>>> getComics(int i);

  /// 漫画源标识符
  String get sourceKey;

  /// 显示一个刷新按钮, 需要Scaffold启用
  bool get withRefreshFloatingButton => false;

  String? get tag;

  Widget? get tailing => null;

  Widget? get header => null;

  bool get showPageIndicator => true;

  bool get filterReadProgress => true;

  List<ComicTileMenuOption>? get addonMenuOptions => null;

  /// 刷新页面
  void refresh() {
    StateController.find<ComicsPageLogic<T>>(tag: tag).refresh();
  }

  @override
  Widget build(context) {
    Widget? removeSliver(Widget? widget) {
      if (widget == null) return null;

      if (widget is SliverToBoxAdapter) {
        return widget.child;
      }

      if (widget is SliverPersistentHeader) {
        return SizedBox(
          height: widget.delegate.minExtent,
          child: widget.delegate.build(
            context,
            widget.delegate.minExtent,
            false,
          ),
        );
      }

      return widget;
    }

    Widget body = StateBuilder<ComicsPageLogic<T>>(
        init: ComicsPageLogic<T>(),
        tag: tag,
        initState: (logic) {
          if (filterReadProgress) logic.observeReadProgress();
        },
        builder: (logic) {
          if (logic.dividedComics?[logic.current] == null &&
              logic.message == null &&
              logic.paginationError == null &&
              appdata.settings[25] != "0") {
            logic.loading = true;
          }
          if (logic.loading) {
            unawaited(logic.get(getComics));
            return Column(
              children: [
                if (title != null) const Appbar(title: Text("")),
                removeSliver(header) ?? const SizedBox(),
                const Expanded(
                  child: Center(
                    child: CircularProgressIndicator(),
                  ),
                )
              ],
            );
          } else if (logic.message != null) {
            return Column(
              children: [
                removeSliver(header) ?? const SizedBox(),
                Expanded(
                    child: NetworkError(
                  message: logic.message ?? "Network Error",
                  retry: logic.refresh,
                  withAppbar: title != null,
                ))
              ],
            );
          } else if (appdata.settings[25] != "0" &&
              logic.dividedComics?[logic.current] == null &&
              logic.paginationError != null) {
            return NetworkError(
              message: logic.paginationError!,
              retry: () => unawaited(logic.retryCurrentPage(getComics)),
              withAppbar: title != null,
            );
          } else {
            if (appdata.settings[25] == "0") {
              List<T> comics = [];
              if (appdata.appSettings.fullyHideBlockedWorks) {
                for (var comic in logic.comics!) {
                  if (isBlocked(comic) == null) {
                    comics.add(comic);
                  }
                }
              } else {
                comics = logic.comics!;
              }
              if (filterReadProgress) {
                comics = ReadProgressFilter.instance.filter(comics, sourceKey);
              }
              if (comics.isEmpty) {
                unawaited(logic.loadNextPage(getComics));
                return SmoothCustomScrollView(
                  slivers: [
                    if (title != null)
                      SliverAppbar(
                        title: Text(title!),
                        actions: tailing != null ? [tailing!] : null,
                      ),
                    if (header != null) header!,
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: logic.paginationError != null
                          ? NetworkError(
                              message: logic.paginationError!,
                              retry: () =>
                                  unawaited(logic.retryNextPage(getComics)),
                              withAppbar: false,
                            )
                          : logic.loadingData
                              ? const Center(child: CircularProgressIndicator())
                              : buildEmptyView(context),
                    ),
                  ],
                );
              }
              return SmoothCustomScrollView(
                slivers: [
                  if (title != null)
                    SliverAppbar(
                      title: Text(title!),
                      actions: tailing != null ? [tailing!] : null,
                    ),
                  if (header != null) header!,
                  SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                        childCount: comics.length, (context, i) {
                      if (i == comics.length - 1) {
                        unawaited(logic.loadNextPage(getComics));
                      }
                      return buildItem(context, comics[i]);
                    }),
                    gridDelegate: SliverGridDelegateWithComics.forSource(
                        sourceKey,
                        textScale:
                            MediaQuery.textScalerOf(context).scale(14) / 14),
                  ),
                  if (logic.current < (logic.maxPage ?? 114514) &&
                      logic.loadingData)
                    const SliverToBoxAdapter(
                      child: ListLoadingIndicator(),
                    )
                  else if (logic.paginationError != null)
                    SliverToBoxAdapter(
                      child: Center(
                        child: TextButton.icon(
                          onPressed: () =>
                              unawaited(logic.retryNextPage(getComics)),
                          icon: const Icon(Icons.refresh),
                          label: Text(logic.paginationError!),
                        ),
                      ),
                    )
                  else
                    const SliverToBoxAdapter(
                      child: SizedBox(
                        height: 80,
                      ),
                    )
                ],
              );
            } else {
              List<T> comics = [];
              if (appdata.appSettings.fullyHideBlockedWorks) {
                for (var comic in logic.dividedComics![logic.current]!) {
                  if (isBlocked(comic) == null) {
                    comics.add(comic);
                  }
                }
              } else {
                comics = logic.dividedComics![logic.current]!;
              }
              if (filterReadProgress) {
                comics = ReadProgressFilter.instance.filter(comics, sourceKey);
              }
              Widget body = SmoothCustomScrollView(
                slivers: [
                  if (title != null)
                    SliverAppbar(
                      title: Text(title!),
                      actions: tailing != null ? [tailing!] : null,
                    ),
                  if (header != null) header!,
                  if (showPageIndicator &&
                      appdata.settings[64] == "0" &&
                      logic.maxPage != 1)
                    buildPageSelector(context, logic),
                  if (comics.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: buildEmptyView(context),
                    )
                  else
                    SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                          childCount: comics.length, (context, i) {
                        return buildItem(context, comics[i]);
                      }),
                      gridDelegate: SliverGridDelegateWithComics.forSource(
                          sourceKey,
                          textScale:
                              MediaQuery.textScalerOf(context).scale(14) / 14),
                    ),
                  if (showPageIndicator &&
                      appdata.settings[64] == "0" &&
                      logic.maxPage != 1)
                    buildPageSelector(context, logic),
                  SliverPadding(
                      padding: EdgeInsets.only(
                          bottom: MediaQuery.of(context).padding.bottom))
                ],
              );

              body = NotificationListener<ScrollUpdateNotification>(
                onNotification: (notifications) {
                  if (notifications.scrollDelta != null) {
                    if (notifications.scrollDelta! > 0 &&
                        logic.showFloatingButton) {
                      logic.showFloatingButton = false;
                      logic.update();
                    } else if ((notifications.scrollDelta! < 0 ||
                            notifications.metrics.pixels ==
                                notifications.metrics.minScrollExtent ||
                            notifications.metrics.pixels ==
                                notifications.metrics.maxScrollExtent) &&
                        !logic.showFloatingButton) {
                      logic.showFloatingButton = true;
                      logic.update();
                    }
                  }
                  return false;
                },
                child: body,
              );

              if (showPageIndicator && appdata.settings[64] == "1") {
                return Stack(
                  children: [
                    Positioned.fill(
                      child: body,
                    ),
                    Positioned(
                      left: 0,
                      right: 12,
                      top: 0,
                      bottom: 0,
                      child: buildPageSelectorRight(context, logic),
                    )
                  ],
                );
              } else {
                return body;
              }
            }
          }
        });

    if (header != null && UiMode.m1(context)) {
      body = SafeArea(
        bottom: false,
        child: body,
      );
    }

    if (withRefreshFloatingButton) {
      return Scaffold(
        floatingActionButton: FloatingActionButton(
          child: const Icon(Icons.refresh),
          onPressed: () {
            refresh();
          },
        ),
        body: body,
      );
    } else {
      return Material(
        child: body,
      );
    }
  }

  Widget buildPageSelector(BuildContext context, ComicsPageLogic logic) {
    return SliverToBoxAdapter(
      child: Material(
        color: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 8),
          child: SizedBox(
            width: 300,
            height: 42,
            child: Row(
              children: [
                const SizedBox(
                  width: 16,
                ),
                FilledButton.tonal(
                    onPressed: () => prevPage(logic), child: Text("上一页".tl)),
                const Spacer(),
                ActionChip(
                  label: Text(
                      "${"页面".tl}: ${logic.current}/${logic.maxPage?.toString() ?? "?"}"),
                  onPressed: () => unawaited(selectPage(logic)),
                  elevation: 1,
                  side: BorderSide.none,
                ),
                const Spacer(),
                FilledButton.tonal(
                    onPressed: () => nextPage(logic), child: Text("下一页".tl)),
                const SizedBox(
                  width: 16,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget buildPageSelectorRight(BuildContext context, ComicsPageLogic logic) {
    return Align(
        alignment: Alignment.centerRight,
        child: AnimatedSlide(
          offset: logic.showFloatingButton
              ? const Offset(0, 0)
              : const Offset(1.5, 0),
          duration: const Duration(milliseconds: 200),
          child: Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            borderRadius: BorderRadius.circular(16),
            elevation: 3,
            child: SizedBox(
              height: 156,
              width: 58,
              child: Column(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(16),
                          topRight: Radius.circular(16)),
                      onTap: () {
                        prevPage(logic);
                      },
                      child: const SizedBox.expand(
                        child: Center(
                          child: Icon(Icons.keyboard_arrow_left),
                        ),
                      ),
                    ),
                  ),
                  const Divider(
                    height: 1,
                  ),
                  Expanded(
                      child: InkWell(
                    onTap: () => unawaited(selectPage(logic)),
                    child: SizedBox.expand(
                      child: Center(
                        child: Text(
                            "${logic.current}/${logic.maxPage?.toString() ?? "?"}"),
                      ),
                    ),
                  )),
                  const Divider(
                    height: 1,
                  ),
                  Expanded(
                    child: InkWell(
                      borderRadius: const BorderRadius.only(
                          bottomLeft: Radius.circular(16),
                          bottomRight: Radius.circular(16)),
                      onTap: () {
                        nextPage(logic);
                      },
                      child: const SizedBox.expand(
                        child: Center(
                          child: Icon(Icons.keyboard_arrow_right),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ));
  }

  void nextPage(ComicsPageLogic logic) {
    if (logic.current == logic.maxPage || logic.current == 0) {
      showToast(message: "已经是最后一页了".tl);
    } else {
      logic.current++;
      logic.update();
    }
  }

  void prevPage(ComicsPageLogic logic) {
    if (logic.current == 1 || logic.current == 0) {
      showToast(message: "已经是第一页了".tl);
    } else {
      logic.current--;
      logic.update();
    }
  }

  Future<void> selectPage(ComicsPageLogic logic) async {
    if (logic.isDisposed || logic.pageSelectionInFlight) return;
    final context = App.globalContext;
    if (context == null || !context.mounted) return;
    final generation = logic._generation;
    logic.pageSelectionInFlight = true;
    try {
      final res = await showDialog<String>(
        context: context,
        builder: (dialogContext) {
          final controller = TextEditingController();

          void submit(String value) {
            if (dialogContext.mounted) {
              Navigator.of(dialogContext).pop(value);
            }
          }

          return SimpleDialog(
            title: const Text("切换页面"),
            children: [
              const SizedBox(
                width: 300,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                child: TextField(
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: "页码".tl,
                    suffixText:
                        "${"输入范围: ".tl}1-${logic.maxPage?.toString() ?? "?"}",
                  ),
                  controller: controller,
                  onSubmitted: submit,
                ),
              ),
              Center(
                child: FilledButton(
                  onPressed: () => submit(controller.text),
                  child: Text("提交".tl),
                ),
              )
            ],
          );
        },
      );
      if (logic.isDisposed ||
          generation != logic._generation ||
          !context.mounted) {
        return;
      }
      final page = int.tryParse(res?.trim() ?? "");
      if (page != null &&
          page > 0 &&
          (logic.maxPage == null || page <= logic.maxPage!)) {
        logic.current = page;
        logic.update();
      } else if (res != null && res.trim().isNotEmpty) {
        showToast(message: "输入的数字不正确".tl);
      }
    } catch (error) {
      if (!logic.isDisposed && context.mounted) {
        showToast(message: safeNetworkError(error));
      }
    } finally {
      logic.pageSelectionInFlight = false;
    }
  }

  Widget buildEmptyView(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.search_off, size: 56),
          const SizedBox(height: 12),
          Text("无匹配结果".tl, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget buildItem(BuildContext context, T item) {
    return buildComicTile(context, item, sourceKey,
        addonMenuOptions: addonMenuOptions);
  }
}

class SliverGridComicsController extends StateController
    with _ReadProgressListObserver {}

class SliverGridComics extends StatelessWidget {
  const SliverGridComics({
    super.key,
    required this.comics,
    required this.sourceKey,
    this.onLastItemBuild,
  });

  final List<BaseComic> comics;

  final String sourceKey;

  final void Function()? onLastItemBuild;

  @override
  Widget build(BuildContext context) {
    return StateBuilder<SliverGridComicsController>(
      init: SliverGridComicsController(),
      initState: (controller) => controller.observeReadProgress(),
      builder: (controller) {
        List<BaseComic> comics = [];
        if (appdata.appSettings.fullyHideBlockedWorks) {
          for (var comic in this.comics) {
            if (isBlocked(comic) == null) {
              comics.add(comic);
            }
          }
        } else {
          comics = this.comics;
        }
        comics = ReadProgressFilter.instance.filter(comics, sourceKey);
        if (comics.isEmpty &&
            this.comics.isNotEmpty &&
            onLastItemBuild != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) onLastItemBuild?.call();
          });
        }
        return _SliverGridComics(
          comics: comics,
          sourceKey: sourceKey,
          onLastItemBuild: onLastItemBuild,
        );
      },
    );
  }
}

class _SliverGridComics extends StatelessWidget {
  const _SliverGridComics({
    required this.comics,
    required this.sourceKey,
    this.onLastItemBuild,
  });

  final List<BaseComic> comics;

  final String sourceKey;

  final void Function()? onLastItemBuild;

  @override
  Widget build(BuildContext context) {
    return SliverGrid(
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          if (index == comics.length - 1) {
            onLastItemBuild?.call();
          }
          return buildComicTile(context, comics[index], sourceKey);
        },
        childCount: comics.length,
      ),
      gridDelegate: SliverGridDelegateWithComics.forSource(sourceKey,
          textScale: MediaQuery.textScalerOf(context).scale(14) / 14),
    );
  }
}

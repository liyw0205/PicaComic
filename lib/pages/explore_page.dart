import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/source_group_tabs.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/pages/category_comics_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/translations.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({this.initialPageKey, super.key});

  final String? initialPageKey;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage>
    with TickerProviderStateMixin {
  /// Drives only the floating refresh button so scrolling never rebuilds the
  /// whole explore page (source switcher + PageView + every source body).
  final ValueNotifier<bool> showFB = ValueNotifier<bool>(true);

  double location = 0;

  late List<String> pages;

  final SourceGroupSwitcherController _switcher =
      SourceGroupSwitcherController();

  String? get currentPageKey => _switcher.currentKey;

  void _reportScopeFor(String? key) {
    final sourceKey = _sourceKeyForExploreTitle(key);
    CloudflareChallengeCenter.instance.setScope(sourceKey == null
        ? CloudflareScope.none
        : CloudflareScope.sources({sourceKey}));
  }

  String? _sourceKeyForExploreTitle(String? title) {
    if (title == null) return null;
    for (final source in ComicSource.sources) {
      if (source.explorePages.any((page) => page.title == title)) {
        return source.key;
      }
    }
    return null;
  }

  void selectPageKey(String? key) {
    if (key == null || !mounted || pages.isEmpty) return;
    _switcher.selectPageKey(key);
  }

  List<String> _resolvePages() {
    var all = ComicSource.sources
        .map((e) => e.explorePages)
        .expand((e) => e.map((e) => e.title))
        .toList();
    final configuredPages = appdata.appSettings.explorePages;
    final resolved = configuredPages.where((e) => all.contains(e)).toList();
    if (resolved.isEmpty && configuredPages.isNotEmpty) {
      if (configuredPages.first.isNum) {
        // is odd data, update
        appdata.appSettings.explorePages = all;
        appdata.updateSettings();
        return all;
      }
    }
    return resolved;
  }

  @override
  void initState() {
    super.initState();
    pages = _resolvePages();
  }

  @override
  void didUpdateWidget(covariant ExplorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialPageKey != widget.initialPageKey) {
      selectPageKey(widget.initialPageKey);
    }
    pages = _resolvePages();
  }

  @override
  void dispose() {
    showFB.dispose();
    super.dispose();
  }

  void refresh() {
    final currentPageId = currentPageKey;
    if (currentPageId == null) return;
    StateController.findOrNull<SimpleController>(tag: currentPageId)?.refresh();
  }

  Widget buildFAB() => Material(
        color: Colors.transparent,
        child: FloatingActionButton(
          key: const Key("FAB"),
          onPressed: refresh,
          child: const Icon(Icons.refresh),
        ),
      );

  Widget buildBody(String i) => _SingleExplorePage(i, key: PageStorageKey(i));

  @override
  Widget build(BuildContext context) {
    final items = _buildSourceItems();
    return Stack(
      children: [
        Positioned.fill(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notifications) {
              if (notifications.metrics.axis == Axis.horizontal) {
                showFB.value = true;
                return true;
              }

              var current = notifications.metrics.pixels;

              if ((current > location && current != 0) && showFB.value) {
                showFB.value = false;
              } else if ((current < location || current == 0) &&
                  !showFB.value) {
                showFB.value = true;
              }

              location = current;
              return false;
            },
            child: SourceGroupSwitcher(
              items: items,
              initialPageKey: widget.initialPageKey,
              switcherController: _switcher,
              onSelectedKeyChanged: _reportScopeFor,
              bodyBuilder: (context, item) => buildBody(item.key),
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: ValueListenableBuilder<bool>(
            valueListenable: showFB,
            builder: (context, visible, _) {
              // Keep the switch scoped to this subtree only.
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 150),
                reverseDuration: const Duration(milliseconds: 150),
                child: visible && pages.isNotEmpty
                    ? buildFAB()
                    : const SizedBox(),
                transitionBuilder: (widget, animation) {
                  var tween = Tween<Offset>(
                      begin: const Offset(0, 1), end: const Offset(0, 0));
                  return SlideTransition(
                    position: tween.animate(animation),
                    child: widget,
                  );
                },
              );
            },
          ),
        )
      ],
    );
  }

  List<SourceGroupItem> _buildSourceItems() {
    final resolved = _resolvePages();
    final result = <SourceGroupItem>[];
    for (final title in resolved) {
      for (final source in ComicSource.sources) {
        if (source.explorePages.any((page) => page.title == title)) {
          result.add(SourceGroupItem(
            key: title,
            title: title,
            isVideo: isVideoSourceKey(source.key),
          ));
          break;
        }
      }
    }
    return result;
  }
}

class _SingleExplorePage extends StatefulWidget {
  const _SingleExplorePage(this.title, {super.key});

  final String title;

  @override
  State<_SingleExplorePage> createState() => _SingleExplorePageState();
}

class _SingleExplorePageState extends StateWithController<_SingleExplorePage> {
  late final ExplorePageData data;

  bool loading = true;

  String? message;

  List<ExplorePagePart>? parts;

  late final String comicSourceKey;

  int key = 0;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    for (var source in ComicSource.sources) {
      for (var d in source.explorePages) {
        if (d.title == widget.title) {
          data = d;
          comicSourceKey = source.key;
          return;
        }
      }
    }
    throw "Explore Page ${widget.title} Not Found!";
  }

  @override
  Widget build(BuildContext context) {
    if (data.loadMultiPart != null) {
      return buildMultiPart();
    } else if (data.loadPage != null) {
      return _pullToRefresh(buildComicList());
    } else if (data.loadMixed != null) {
      return _pullToRefresh(
        _MixedExplorePage(
          data,
          comicSourceKey,
          key: ValueKey(key),
        ),
      );
    } else if (data.overridePageBuilder != null) {
      return Builder(
        builder: (context) {
          return data.overridePageBuilder!(context);
        },
        key: ValueKey(key),
      );
    } else {
      return const Center(
        child: Text("Empty Page"),
      );
    }
  }

  Widget buildComicList() =>
      _ComicList(data.loadPage!, tag.toString(), comicSourceKey);

  Widget _pullToRefresh(Widget child) {
    return RefreshIndicator(
      onRefresh: () async {
        refresh();
      },
      child: child,
    );
  }

  Future<void> load() async {
    final generation = ++_loadGeneration;
    try {
      final res = await data.loadMultiPart!();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        loading = false;
        if (res.error) {
          message = res.errorMessageWithoutNull;
        } else {
          parts = res.data;
        }
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        loading = false;
        message = 'Network Error';
      });
    }
  }

  Widget buildMultiPart() {
    if (loading) {
      unawaited(load());
      return const Center(
        child: CircularProgressIndicator(),
      );
    } else if (message != null) {
      return NetworkError(
        message: message!,
        retry: refresh,
        withAppbar: false,
      );
    } else {
      return buildPage();
    }
  }

  Widget buildPage() {
    return _pullToRefresh(
      SmoothCustomScrollView(
        slivers: _buildPage().toList(),
      ),
    );
  }

  Iterable<Widget> _buildPage() sync* {
    for (var part in parts!) {
      yield* _buildExplorePagePart(part, comicSourceKey);
    }
  }

  @override
  Object? get tag => widget.title;

  @override
  void refresh() {
    SourceNetworkPolicy.instance.resetCircuits();
    message = null;
    if (data.loadMultiPart != null) {
      // Keep existing content on screen while reloading so manual refresh
      // never blanks the page into a spinner.
      if (parts == null) {
        setState(() {
          loading = true;
        });
      } else {
        unawaited(load());
      }
    } else if (data.loadPage != null) {
      StateController.findOrNull<ComicsPageLogic>(tag: tag.toString())
          ?.refresh();
    } else {
      setState(() {
        key++;
      });
    }
  }
}

class _ComicList extends ComicsPage<BaseComic> {
  const _ComicList(this.builder, this.tag, this.sourceKey);

  @override
  final String tag;

  final ComicListBuilder builder;

  @override
  final String sourceKey;

  @override
  Future<Res<List<BaseComic>>> getComics(int i) {
    return builder(i);
  }

  @override
  String? get title => null;
}

class _MixedExplorePage extends StatefulWidget {
  const _MixedExplorePage(this.data, this.sourceKey, {super.key});

  final ExplorePageData data;

  final String sourceKey;

  @override
  State<_MixedExplorePage> createState() => _MixedExplorePageState();
}

class _MixedExplorePageState
    extends MultiPageLoadingState<_MixedExplorePage, Object> {
  Iterable<Widget> buildSlivers(BuildContext context, List<Object> data) sync* {
    List<BaseComic> cache = [];
    for (var part in data) {
      if (part is ExplorePagePart) {
        if (cache.isNotEmpty) {
          yield SliverGridComics(
            comics: cache,
            sourceKey: widget.sourceKey,
          );
          yield const SliverToBoxAdapter(child: Divider());
          cache = [];
        }
        yield* _buildExplorePagePart(part, widget.sourceKey);
        yield const SliverToBoxAdapter(child: Divider());
      } else {
        cache.addAll(part as List<BaseComic>);
      }
    }
    if (cache.isNotEmpty) {
      yield SliverGridComics(
        comics: (cache),
        sourceKey: widget.sourceKey,
      );
    }
  }

  @override
  Widget buildContent(BuildContext context, List<Object> data) {
    return SmoothCustomScrollView(
      slivers: [
        ...buildSlivers(context, data),
        if (haveNextPage) const ListLoadingIndicator().toSliver()
      ],
    );
  }

  @override
  Future<Res<List<Object>>> loadData(int page) async {
    var res = await widget.data.loadMixed!(page);
    if (res.error) {
      return res;
    }
    for (var element in res.data) {
      if (element is! ExplorePagePart && element is! List<BaseComic>) {
        return const Res.error("function loadMixed return invalid data");
      }
    }
    return res;
  }
}

Iterable<Widget> _buildExplorePagePart(
    ExplorePagePart part, String sourceKey) sync* {
  Widget buildTitle(ExplorePagePart part) {
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 60,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 5, 10),
          child: Row(
            children: [
              Text(
                part.title,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w500),
              ),
              const Spacer(),
              if (part.viewMore != null)
                TextButton(
                  onPressed: () {
                    var context = App.mainNavigatorKey!.currentContext!;
                    if (part.viewMore!.startsWith("search:")) {
                      context.to(
                        () => SearchResultPage(
                          keyword: part.viewMore!.replaceFirst("search:", ""),
                          sourceKey: sourceKey,
                        ),
                      );
                    } else if (part.viewMore!.startsWith("category:")) {
                      var cp = part.viewMore!.replaceFirst("category:", "");
                      var c = cp.split('@').first;
                      String? p = cp.split('@').last;
                      if (p == c) {
                        p = null;
                      }
                      context.to(
                        () => CategoryComicsPage(
                          category: c,
                          categoryKey:
                              ComicSource.find(sourceKey)!.categoryData!.key,
                          param: p,
                        ),
                      );
                    }
                  },
                  child: Text("查看更多".tl),
                )
            ],
          ),
        ),
      ),
    );
  }

  Widget buildComics(ExplorePagePart part) {
    return SliverGridComics(comics: part.comics, sourceKey: sourceKey);
  }

  yield buildTitle(part);
  yield buildComics(part);
}

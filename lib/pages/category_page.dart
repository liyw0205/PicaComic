import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/pages/ranking_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:pica_comic/pages/category_comics_page.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/tools/translations.dart';

class AllCategoryPage extends StatefulWidget {
  const AllCategoryPage({this.initialPageKey, super.key});

  final String? initialPageKey;

  @override
  State<AllCategoryPage> createState() => AllCategoryPageState();
}

class AllCategoryPageState extends State<AllCategoryPage>
    with SingleTickerProviderStateMixin {
  TabController? _tabs;
  String? _initializedCategories;

  @override
  void dispose() {
    _tabs?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AllCategoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialPageKey != widget.initialPageKey) {
      selectPageKey(widget.initialPageKey);
    }
    _syncTabs();
  }

  void _syncTabs() {
    final next = _resolvedCategories();
    final nextKey = next.join('\u0000');
    if (nextKey == _initializedCategories) return;
    final previous = _tabs;
    final initialIndex = _initialTabIndex(next, widget.initialPageKey);
    _tabs = TabController(
        length: next.length, vsync: this, initialIndex: initialIndex);
    _initializedCategories = nextKey;
    WidgetsBinding.instance.addPostFrameCallback((_) => previous?.dispose());
  }

  int _initialTabIndex(List<String> categories, String? key) {
    final requested = key == null ? -1 : categories.indexOf(key);
    if (requested >= 0) return requested;
    final selected = _tabs?.index;
    return selected != null && selected < categories.length ? selected : 0;
  }

  void selectPageKey(String? key) {
    if (key == null) return;
    final categories = _resolvedCategories();
    final index = categories.indexOf(key);
    if (index < 0 || _tabs == null) return;
    if (index == _tabs!.index) return;
    _tabs!.animateTo(index);
  }

  List<String> _resolvedCategories() {
    final categories = appdata.appSettings.categoryPages;
    final available = ComicSource.sources
        .map((source) => source.categoryData?.key)
        .whereType<String>()
        .toList();
    return categories.where(available.contains).toList();
  }

  @override
  Widget build(BuildContext context) {
    return StateBuilder<SimpleController>(
      tag: "category",
      init: SimpleController(),
      builder: (controller) {
        final categories = _resolvedCategories();
        _syncTabs();

        return Material(
          child: Column(
            children: [
              FilledTabBar(
                controller: _tabs,
                tabs: categories.map((e) {
                  String title = e;
                  try {
                    title = getCategoryDataWithKey(e).title;
                  } catch (_) {}
                  return Tab(text: title.tl, key: Key(e));
                }).toList(),
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: categories.map((e) => CategoryPage(e)).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

typedef ClickTagCallback = void Function(String, String?);

class CategoryPage extends StatelessWidget {
  const CategoryPage(this.category, {super.key});

  final String category;

  CategoryData get data => getCategoryDataWithKey(category);

  String findComicSourceKey() {
    for (var source in ComicSource.sources) {
      if (source.categoryData?.key == category) {
        return source.key;
      }
    }
    return "";
  }

  void handleClick(
    String tag,
    String? param,
    String type,
    String namespace,
    String categoryKey,
  ) {
    if (type == 'search') {
      App.mainNavigatorKey?.currentContext?.to(
        () => SearchResultPage(
          keyword: tag,
          options: const [],
          sourceKey: findComicSourceKey(),
        ),
      );
    } else if (type == "search_with_namespace") {
      if (tag.contains(" ")) {
        tag = '"$tag"';
      }
      App.mainNavigatorKey?.currentContext?.to(
        () => SearchResultPage(
          keyword: "$namespace:$tag",
          options: const [],
          sourceKey: findComicSourceKey(),
        ),
      );
    } else if (type == "category") {
      App.mainNavigatorKey!.currentContext!.to(
        () => CategoryComicsPage(
          category: tag,
          categoryKey: categoryKey,
          param: param,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (data.overridePageBuilder != null) {
      return data.overridePageBuilder!(context);
    }
    var children = <Widget>[];
    if (data.enableRankingPage || data.buttons.isNotEmpty) {
      children.add(buildTitle(data.title));
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
        child: Wrap(
          children: [
            if (data.enableRankingPage)
              buildTag("排行榜".tl, (p0, p1) {
                context.to(() => RankingPage(sourceKey: findComicSourceKey()));
              }),
            for (var buttonData in data.buttons)
              buildTag(buttonData.label.tl, (p0, p1) => buttonData.onTap())
          ],
        ),
      ));
    }

    for (var part in data.categories) {
      if (part.enableRandom) {
        var randomTags = part.categories;
        var randomParams = part.categoryParams;
        children.add(StatefulBuilder(builder: (context, updater) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildTitleWithRefresh(part.title, () {
                randomTags = part.refreshCategories();
                randomParams = part.categoryParams;
                updater(() {});
              }),
              buildTagsWithParams(
                randomTags,
                randomParams,
                part.title,
                (key, param) => handleClick(
                  key,
                  param,
                  part.categoryType,
                  part.title,
                  category,
                ),
              )
            ],
          );
        }));
      } else {
        children.add(buildTitle(part.title));
        children.add(
          buildTagsWithParams(
            part.categories,
            part.categoryParams,
            part.title,
            (tag, param) => handleClick(
              tag,
              param,
              part.categoryType,
              part.title,
              data.key,
            ),
          ),
        );
      }
    }
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget buildTitle(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 5, 10),
      child: Text(title.tl,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w500)),
    );
  }

  Widget buildTitleWithRefresh(String title, void Function() onRefresh) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 5, 10),
      child: Row(
        children: [
          Text(
            title.tl,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          IconButton(
              onPressed: onRefresh,
              tooltip: "刷新".tl,
              icon: const Icon(Icons.refresh))
        ],
      ),
    );
  }

  Widget buildTagsWithParams(
    List<String> tags,
    List<String>? params,
    String? namespace,
    ClickTagCallback onClick,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
      child: Wrap(
        children: List<Widget>.generate(
          tags.length,
          (index) => buildTag(
            tags[index],
            onClick,
            namespace,
            params?.elementAtOrNull(index),
          ),
        ),
      ),
    );
  }

  Widget buildTag(String tag, ClickTagCallback onClick,
      [String? namespace, String? param]) {
    String translateTag(String tag) {
      if (enableTranslation) {
        if (namespace != null) {
          tag = TagsTranslation.translationTagWithNamespace(tag, namespace);
        } else {
          tag = tag.translateTagsToCN;
        }
      }
      return tag;
    }

    return VideoSourceTagChip(
      label: translateTag(tag),
      onTap: () => onClick(tag, param),
    );
  }

  bool get enableTranslation => App.locale.languageCode == 'zh';
}

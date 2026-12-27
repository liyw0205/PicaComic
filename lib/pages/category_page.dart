import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/source_group_tabs.dart';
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
  final SourceGroupSwitcherController _switcher =
      SourceGroupSwitcherController();

  String? get currentPageKey => _switcher.currentKey;

  void _reportScopeFor(String? key) {
    if (key == null) {
      CloudflareChallengeCenter.instance.setScope(CloudflareScope.none);
      return;
    }
    CloudflareChallengeCenter.instance
        .setScope(CloudflareScope.sources({_sourceKeyForCategory(key)}));
  }

  String _sourceKeyForCategory(String category) {
    for (final source in ComicSource.sources) {
      if (source.categoryData?.key == category) return source.key;
    }
    return category;
  }

  void selectPageKey(String? key) {
    _switcher.selectPageKey(key);
  }

  List<String> _resolvedCategories() {
    final categories = appdata.appSettings.categoryPages;
    final available = ComicSource.sources
        .map((source) => source.categoryData?.key)
        .whereType<String>()
        .toList();
    return categories.where(available.contains).toList();
  }

  String _categoryTitle(String key) {
    try {
      return getCategoryDataWithKey(key).title;
    } catch (_) {
      return key;
    }
  }

  bool _isVideoCategoryKey(String key) {
    for (final source in ComicSource.sources) {
      if (source.categoryData?.key == key) {
        return isVideoSourceKey(source.key);
      }
    }
    return isVideoSourceKey(key);
  }

  @override
  Widget build(BuildContext context) {
    return StateBuilder<SimpleController>(
      tag: "category",
      init: SimpleController(),
      builder: (controller) {
        final categories = _resolvedCategories();
        return SourceGroupSwitcher(
          items: [
            for (final key in categories)
              SourceGroupItem(
                key: key,
                title: _categoryTitle(key),
                isVideo: _isVideoCategoryKey(key),
              ),
          ],
          initialPageKey: widget.initialPageKey,
          switcherController: _switcher,
          emptyMessage: '暂未启用本子或视频分类',
          onSelectedKeyChanged: _reportScopeFor,
          bodyBuilder: (context, item) =>
              CategoryPage(item.key, key: PageStorageKey(item.key)),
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

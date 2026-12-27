import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/pair.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/search_language.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/app_links.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sliver_tools/sliver_tools.dart';

typedef FilterChip = FilterChipFixedWidth;

class _FloatingSearchBar extends StatefulWidget {
  const _FloatingSearchBar(
      {Key? key,
      required this.supportingText,
      required this.onFinish,
      required this.controller,
      this.onChanged,
      this.focusNode})
      : super(key: key);

  final void Function(String) onFinish;
  final String supportingText;
  final TextEditingController controller;
  final void Function(String)? onChanged;
  final FocusNode? focusNode;

  @override
  State<_FloatingSearchBar> createState() => _FloatingSearchBarState();
}

class _FloatingSearchBarState extends State<_FloatingSearchBar> {
  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    var padding = 12.0;
    return Container(
      padding: EdgeInsets.fromLTRB(padding, 0, padding, 0),
      margin: const EdgeInsets.symmetric(horizontal: 12) +
          const EdgeInsets.only(top: 8),
      width: double.infinity,
      height: 48,
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(32),
      ),
      child: Row(children: [
        Tooltip(
          message: "返回".tl,
          child: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.pop(),
          ),
        ),
        Expanded(
          child: Center(
            child: TextField(
              controller: widget.controller,
              onChanged: (s) {
                if (s.length <= 1) {
                  setState(() {});
                }
                widget.onChanged?.call(s);
              },
              focusNode: widget.focusNode,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: widget.supportingText,
                hintStyle: textTheme.bodyLarge?.apply(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: widget.onFinish,
            ),
          ),
        ),
        if (widget.controller.text.isNotEmpty)
          Tooltip(
            message: "clear",
            child: IconButton(
              icon: const Icon(Icons.clear_rounded),
              iconSize: 18,
              onPressed: () {
                setState(() {
                  widget.controller.text = "";
                });
              },
            ),
          ),
        Tooltip(
          message: "search",
          child: IconButton(
            icon: const Icon(Icons.search),
            onPressed: () {
              widget.onFinish(widget.controller.text);
            },
          ),
        ),
      ]),
    );
  }
}

class PreSearchController extends StateController {
  static Future<void> addSearchHistory(String keyword) async {
    final value = keyword.trim();
    if (value.isEmpty) return;
    appdata.searchHistory.removeWhere((entry) => entry.trim() == value);
    appdata.searchHistory.add(value);
    try {
      await appdata.writeHistory();
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, 'Search History',
          'Failed to save search history.\n${safeNetworkError(e)}\n$s');
    }
    for (final controller in StateController.findAll<PreSearchController>()) {
      controller.update(['history']);
    }
  }

  String target = '';

  SearchPageData? get searchPageData =>
      ComicSource.find(target)?.searchPageData;

  var options = <String>[];

  var suggestions = <Pair<String, TranslationType>>[];

  String? language;

  bool limitHistory = true;

  void updateOptions() {
    options = [
      for (final option in searchPageData?.searchOptions ?? <SearchOptions>[])
        option.defaultValue,
    ];
  }

  void updateTarget(String i) {
    target = i;
    updateOptions();
    update();
  }

  PreSearchController() {
    var searchSource = <String>[];
    for (var source in ComicSource.sources) {
      if (source.searchPageData != null) searchSource.add(source.key);
    }
    if (searchSource.isEmpty) return;
    if (!searchSource.contains(appdata.appSettings.initialSearchTarget)) {
      appdata.appSettings.initialSearchTarget = searchSource.first;
      appdata.updateSettings();
    }
    target = appdata.appSettings.initialSearchTarget;
    updateOptions();
  }
}

class PreSearchPage extends StatelessWidget {
  PreSearchPage({String initialValue = "", super.key})
      : controller = TextEditingController(text: initialValue);

  final TextEditingController controller;

  final searchController = StateController.put(PreSearchController());

  Iterable<ComicSource> get comicSources =>
      ComicSource.sources.where((element) => element.searchPageData != null);

  final FocusNode _focusNode = FocusNode();

  void search([String? s, String? type]) {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)
        .catchError((_) {}));
    final sourceKey = type ?? searchController.target;
    final searchData = ComicSource.find(sourceKey)?.searchPageData;
    if (searchData == null) {
      showToast(message: "没有可用的搜索源".tl);
      return;
    }
    var keyword = (s ?? controller.text).trim();

    if (searchController.language != null && searchData.enableLanguageFilter) {
      // 在添加语言筛选前，先移除掉可能存在的 language: 部分
      // 主要是为了解决强迫症
      final languagePattern = RegExp(r'\s*language:\w+');
      keyword = keyword.replaceAll(languagePattern, '').trim();
      keyword += " language:${searchController.language}";
    }

    final options = sourceKey == searchController.target
        ? List<String>.of(searchController.options)
        : [
            for (final option in searchData.searchOptions ?? <SearchOptions>[])
              option.defaultValue,
          ];
    var context = App.mainNavigatorKey!.currentContext!;
    context.to(
      () => SearchResultPage(
        keyword: keyword,
        sourceKey: sourceKey,
        options: options,
      ),
    );
  }

  void findSuggestions() {
    var text = controller.text.split(" ").last;
    var suggestions = searchController.suggestions;

    suggestions.clear();

    if (canHandle(controller.text)) {
      suggestions.add(Pair("**URL**", TranslationType.other));
    } else {
      var text = controller.text;

      for (var comicSource in ComicSource.sources) {
        if (comicSource.idMatcher?.hasMatch(text) ?? false) {
          suggestions
              .add(Pair("**${comicSource.key}**", TranslationType.other));
        }
      }
    }

    if (searchController.searchPageData?.enableTagsSuggestions != true) return;

    bool check(String text, String key, String value) {
      if (text.removeAllBlank == "") {
        return false;
      }
      if (key.length >= text.length && key.substring(0, text.length) == text ||
          (key.contains(" ") &&
              key.split(" ").last.length >= text.length &&
              key.split(" ").last.substring(0, text.length) == text)) {
        return true;
      } else if (value.length >= text.length && value.contains(text)) {
        return true;
      }
      return false;
    }

    void find(Map<String, String> map, TranslationType type) {
      for (var element in map.entries) {
        if (suggestions.length > 200) {
          break;
        }
        if (check(text, element.key, element.value)) {
          suggestions.add(Pair(element.key, type));
        }
      }
    }

    find(TagsTranslation.femaleTags, TranslationType.female);
    find(TagsTranslation.maleTags, TranslationType.male);
    find(TagsTranslation.parodyTags, TranslationType.parody);
    find(TagsTranslation.characterTranslations, TranslationType.character);
    find(TagsTranslation.otherTags, TranslationType.other);
    find(TagsTranslation.mixedTags, TranslationType.mixed);
    find(TagsTranslation.languageTranslations, TranslationType.language);
    find(TagsTranslation.artistTags, TranslationType.artist);
    find(TagsTranslation.groupTags, TranslationType.group);
    find(TagsTranslation.cosplayerTags, TranslationType.cosplayer);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        onPressed: search,
        child: const Icon(Icons.search),
      ),
      body: Column(
        children: [
          SizedBox(height: MediaQuery.of(context).padding.top + 10),
          Builder(
            builder: (context) => _FloatingSearchBar(
              supportingText: '${'搜索'.tl} / ${'链接'.tl} / ID',
              onFinish: (s) {
                // if (s == "") return;
                search();
              },
              controller: controller,
              onChanged: (s) {
                findSuggestions();
                searchController.update([1, 100]);
              },
              focusNode: _focusNode,
            ),
          ),
          const SizedBox(
            height: 8,
          ),
          buildBody(context)
        ],
      ),
    );
  }

  Widget buildBody(BuildContext context) {
    var widget = StateBuilder<PreSearchController>(
      id: 100,
      builder: (logic) {
        if (controller.text.removeAllBlank.isEmpty ||
            controller.text.endsWith(" ") ||
            searchController.suggestions.isEmpty) {
          return buildMainView(context, logic);
        } else {
          return buildSuggestions(context);
        }
      },
    );
    return Expanded(
      child: widget,
    );
  }

  Widget buildMainView(BuildContext context, PreSearchController logic) {
    final showSideBar = MediaQuery.of(context).size.width > 950;
    var addWidth = (MediaQuery.of(context).size.width - 950) * 0.25;
    addWidth = addWidth.clamp(0, 50);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showSideBar)
          SizedBox(
            width: 250 + addWidth,
            height: double.infinity,
            child: buildHistorySideBar(),
          ),
        if (showSideBar)
          const VerticalDivider(
            width: 1,
          ),
        Expanded(
            child: CustomScrollView(
          slivers: [
            buildTargetSelector(context).toSliver(),
            if (!showSideBar) ...buildHistoryForMobile(context, logic),
            buildOptionsHeader(context).toSliver(),
            SliverAnimatedPaintExtent(
              duration: const Duration(milliseconds: 180),
              child: buildSearchOptions(context).toSliver(),
            ),
            if (!showSideBar) ...buildFavoriteTagsForMobile(context, logic),
            SliverPadding(
              padding: EdgeInsets.only(bottom: context.padding.bottom),
            )
          ],
        )),
        if (showSideBar)
          const VerticalDivider(
            width: 1,
          ),
        if (showSideBar)
          SizedBox(
            width: 250 + addWidth,
            height: double.infinity,
            child: buildFavoriteSideBar(),
          ),
      ],
    );
  }

  Widget buildSuggestions(BuildContext context) {
    bool check(String text, String key, String value) {
      if (text.removeAllBlank == "") {
        return false;
      }
      if (key.length >= text.length && key.substring(0, text.length) == text ||
          (key.contains(" ") &&
              key.split(" ").last.length >= text.length &&
              key.split(" ").last.substring(0, text.length) == text)) {
        return true;
      } else if (value.length >= text.length && value.contains(text)) {
        return true;
      }
      return false;
    }

    return StateBuilder<PreSearchController>(
      builder: (logic) {
        void onSelected(String text, TranslationType? type) {
          var words = controller.text.split(" ");
          if (words.length >= 2 &&
              check("${words[words.length - 2]} ${words[words.length - 1]}",
                  text, text.translateTagsToCN)) {
            controller.text = controller.text.replaceLast(
                "${words[words.length - 2]} ${words[words.length - 1]}", "");
          } else {
            controller.text =
                controller.text.replaceLast(words[words.length - 1], "");
          }
          if (text.contains(" ")) {
            if (logic.target == '3' &&
                ["male", "female", "language"].contains(type?.name)) {
              text = text.replaceAll(" ", '_');
              text = "${type?.name}:$text";
            } else {
              text = "\"$text\"";
            }
          }
          if (logic.target == '1') {
            if (type != null) {
              controller.text += "${type.name}:$text ";
            } else {
              controller.text += "$text ";
            }
          } else {
            controller.text += "$text ";
          }
          logic.update([1, 100]);
          _focusNode.requestFocus();
        }

        Widget widget;

        if (controller.text.removeAllBlank.isEmpty) {
          widget = buildMainView(context, logic);
        } else {
          bool showMethod = MediaQuery.of(context).size.width < 600;
          bool showTranslation = App.locale.languageCode == "zh";
          Widget buildItem(Pair<String, TranslationType> value) {
            if (value.left == "**URL**") {
              return ListTile(
                leading: const Icon(Icons.link),
                title: Text("打开链接".tl),
                subtitle: Text(
                  controller.text,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  handleAppLinks(Uri.parse(controller.text));
                },
              );
            }

            if (RegExp(r"^\*\*.*\*\*$").hasMatch(value.left)) {
              var key = value.left.substring(2, value.left.length - 2);
              var comicSource = ComicSource.find(key);
              if (comicSource == null) {
                return const SizedBox();
              }
              return ListTile(
                leading: const Icon(Icons.link),
                title: Text("${"打开漫画".tl}: ${comicSource.name}"),
                subtitle: Text(
                  controller.text,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  context.to(
                    () => ComicPage(
                      sourceKey: key,
                      id: controller.text,
                    ),
                  );
                },
              );
            }

            var subTitle = TagsTranslation.translationTagWithNamespace(
                value.left, value.right.name);
            return ListTile(
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(value.left),
                  if (!showMethod)
                    const SizedBox(
                      width: 12,
                    ),
                  if (!showMethod && showTranslation)
                    Text(
                      subTitle,
                      style: TextStyle(
                          fontSize: 14,
                          color: Theme.of(context).colorScheme.outline),
                    )
                ],
              ),
              subtitle: (showMethod && showTranslation) ? Text(subTitle) : null,
              trailing: Text(
                value.right.name,
                style: const TextStyle(fontSize: 13),
              ),
              onTap: () => onSelected(value.left, value.right),
            );
          }

          widget = Column(
            children: [
              SizedBox(
                height: 32,
                child: Row(
                  children: [
                    const SizedBox(
                      width: 32,
                    ),
                    Text("建议".tl),
                    const Spacer(),
                    InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        searchController.suggestions.clear();
                        logic.update([100]);
                      },
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(
                          Icons.close,
                          size: 20,
                        ),
                      ),
                    ),
                    const SizedBox(
                      width: 36,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: searchController.suggestions.length,
                  itemBuilder: (context, index) =>
                      buildItem(searchController.suggestions[index]),
                ),
              )
            ],
          );
        }
        return widget;
      },
      id: 1,
    );
  }

  Widget buildTargetSelector(BuildContext context) {
    return StateBuilder<PreSearchController>(
      builder: (logic) {
        final availableList = comicSources.toList();
        final comicSourceRows = availableList
            .where((s) => !videoSourceKeys.contains(s.key))
            .toList();
        final videoSources = availableList
            .where((s) => videoSourceKeys.contains(s.key))
            .toList();
        final colors = Theme.of(context).colorScheme;

        Widget sourceRow(List<ComicSource> rowSources) {
          return SizedBox(
            height: 38,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: rowSources.length,
              itemBuilder: (context, index) {
                final source = rowSources[index];
                final selected = logic.target == source.key;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Material(
                    key: ValueKey('presearch-source-${source.key}'),
                    color: selected
                        ? colors.primaryContainer
                        : colors.surfaceContainerHighest.withOpacity(0.45),
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => logic.updateTarget(source.key),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Center(
                          child: Text(
                            source.name.tl,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight:
                                  selected ? FontWeight.w600 : FontWeight.w500,
                              color: selected
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 6),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 17, color: colors.primary),
                  const SizedBox(width: 6),
                  Text('选择搜索源'.tl,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface)),
                  const Spacer(),
                  if (availableList
                      .any((source) => source.searchPageData?.loadPage != null))
                    Tooltip(
                      message: '聚合搜索'.tl,
                      child: FilledButton.tonalIcon(
                        key: const Key('presearch-aggregate-button'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                        ),
                        onPressed: () => unawaited(
                            Navigator.of(context).push<void>(MaterialPageRoute(
                                builder: (_) => AggregatedSearchPage(
                                      keyword: controller.text.trim(),
                                      initialOptions: {
                                        logic.target: List.of(logic.options)
                                      },
                                      initialLanguageIndex: logic.language ==
                                              null
                                          ? null
                                          : searchLanguages
                                                  .indexOf(logic.language!) +
                                              1,
                                    )))),
                        icon: const Icon(Icons.manage_search, size: 17),
                        label: Text('多源一起搜'.tl,
                            style: const TextStyle(fontSize: 12.5)),
                      ),
                    )
                  else
                    Text('没有可用的搜索源'.tl,
                        style: TextStyle(
                            fontSize: 12, color: colors.onSurfaceVariant)),
                ],
              ),
            ),
            if (comicSourceRows.isNotEmpty) sourceRow(comicSourceRows),
            if (comicSourceRows.isNotEmpty && videoSources.isNotEmpty)
              const SizedBox(height: 6),
            if (videoSources.isNotEmpty) sourceRow(videoSources),
            const SizedBox(height: 4),
          ],
        );
      },
    );
  }

  Widget buildOptionsHeader(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Row(children: [
        Icon(Icons.tune_rounded, size: 15, color: colors.primary),
        const SizedBox(width: 5),
        Text('搜索选项与语言'.tl,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.onSurface)),
      ]),
    );
  }

  Widget buildSearchOptions(BuildContext context) {
    Widget buildLangSelector() {
      const labels = {'chinese': '中文', 'japanese': '日文', 'english': '英文'};
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text("语言".tl,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w500)),
            for (final entry in labels.entries)
              OptionChip(
                text: entry.value.tl,
                isSelected: searchController.language == entry.key,
                onTap: () {
                  searchController.language =
                      searchController.language == entry.key ? null : entry.key;
                  searchController.update(['mode']);
                },
              ),
          ],
        ),
      );
    }

    return StateBuilder<PreSearchController>(
      id: "mode",
      builder: (logic) {
        final searchData = logic.searchPageData;
        if (searchData == null) return const SizedBox.shrink();
        var children = <Widget>[];
        if (searchData.customOptionsBuilder != null) {
          children.add(
            searchData.customOptionsBuilder!(context, List.of(logic.options),
                (options) {
              logic.options = options;
            }),
          );
        } else {
          final searchOptions = searchData.searchOptions ?? <SearchOptions>[];
          final languageIndex = int.tryParse(appdata.settings[69]) ?? 0;
          for (int i = 0; i < searchOptions.length; i++) {
            final option = searchOptions[i];
            if (shouldHideSourceLanguageOption(
              label: option.label,
              enableLanguageFilter: searchData.enableLanguageFilter,
              languageIndex: languageIndex,
            )) {
              continue;
            }
            children.add(Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Text(option.label.tl,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w500)),
            ));
            children.add(Wrap(
              runSpacing: 8,
              spacing: 8,
              children: option.options.entries.map((e) {
                return OptionChip(
                  text: e.value.tl,
                  isSelected: logic.options[i] == e.key,
                  onTap: () {
                    logic.options[i] = e.key;
                    logic.update();
                  },
                );
              }).toList(),
            ).paddingHorizontal(16));
          }
        }
        if (searchData.enableLanguageFilter) {
          children.add(buildLangSelector());
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ).paddingBottom(12);
      },
    );
  }

  Widget buildHistoryItem(String history, PreSearchController logic) {
    return Flyout(
      enableLongPress: true,
      enableSecondaryTap: true,
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要删除此项目吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.searchHistory.remove(history);
                logic.update(["history"]);
                unawaited(appdata.writeHistory());
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      child: InkWell(
        onTap: () => search(history),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                history,
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget buildFavoriteItem(String tag, PreSearchController logic) {
    return Flyout(
      enableLongPress: true,
      enableSecondaryTap: true,
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要删除此项目吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.favoriteTags.remove(tag);
                searchController.update();
                unawaited(appdata.writeHistory());
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      child: ListTile(
        title: Text(tag.substring(tag.indexOf(':') + 1)),
        subtitle: Text(tag.split(':').first),
        onTap: () {
          String type = switch (tag.split(':').first) {
            "Picacg" => 'picacg',
            "EHentai" => 'ehentai',
            "JMComic" => 'jm',
            "hitomi" => 'hitomi',
            "HtComic" => 'htmanga',
            "Nhentai" => 'nhentai',
            _ => tag.split(':').first
          };
          final keyword = tag.substring(tag.indexOf(':') + 1);
          search(keyword, type);
        },
      ),
    );
  }

  Widget buildClearHistoryButton(PreSearchController logic) {
    return FlyoutIconButton(
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要清空历史记录吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.searchHistory.clear();
                unawaited(appdata.writeHistory());
                logic.update(["history"]);
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      icon: const Icon(Icons.delete_forever),
    );
  }

  Widget buildClearFavoriteButton(PreSearchController logic) {
    return FlyoutIconButton(
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: '确定清空全部常用标签吗？'.tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.favoriteTags.clear();
                unawaited(appdata.writeHistory());
                logic.update();
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      icon: const Icon(Icons.delete_forever),
    );
  }

  Widget buildHistorySideBar() {
    return StateBuilder<PreSearchController>(
      id: "history",
      builder: (logic) {
        return ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: appdata.searchHistory.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return ListTile(
                leading: const Icon(Icons.history),
                title: Text("历史搜索".tl),
                trailing: buildClearHistoryButton(logic),
              );
            } else {
              var history =
                  appdata.searchHistory[appdata.searchHistory.length - index];
              return buildHistoryItem(history, logic);
            }
          },
        );
      },
    );
  }

  Widget buildFavoriteSideBar() {
    return StateBuilder<PreSearchController>(
      builder: (logic) => ListView.builder(
        padding: EdgeInsets.zero,
        itemCount: appdata.favoriteTags.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return ListTile(
              leading: const Icon(Icons.favorite_border),
              title: Text("收藏".tl),
              trailing: buildClearFavoriteButton(logic),
            );
          } else {
            final s = appdata.favoriteTags.elementAt(index - 1);
            return buildFavoriteItem(s, logic);
          }
        },
      ),
    );
  }

  Iterable<Widget> buildHistoryForMobile(
      BuildContext context, PreSearchController logic) sync* {
    if (appdata.searchHistory.isEmpty) return;
    yield Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          Icon(Icons.history,
              size: 16, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 6),
          Text("历史搜索".tl,
              style:
                  const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          const Spacer(),
          buildClearHistoryButton(logic),
        ],
      ),
    ).toSliver();
    yield StateBuilder<PreSearchController>(
      id: "history",
      builder: (logic) {
        var length = appdata.searchHistory.length;
        if (length < 12) logic.limitHistory = false;
        if (logic.limitHistory) length = length.clamp(0, 12);
        final items = <String>[
          for (var i = 0; i < length; i++)
            appdata.searchHistory[appdata.searchHistory.length - i - 1]
        ];
        return SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Column(
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final history in items)
                      _HistoryTagChip(
                        label: history,
                        onTap: () => search(history),
                        onDelete: () {
                          appdata.searchHistory.remove(history);
                          logic.update(["history"]);
                          unawaited(appdata.writeHistory());
                        },
                      ),
                  ],
                ),
                if (logic.limitHistory)
                  TextButton(
                    child:
                        Text('${"查看更多".tl} (${appdata.searchHistory.length})'),
                    onPressed: () {
                      logic.limitHistory = false;
                      logic.update(["history"]);
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Iterable<Widget> buildFavoriteTagsForMobile(
      BuildContext context, PreSearchController logic) sync* {
    if (appdata.favoriteTags.isEmpty) return;
    yield Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Icon(Icons.bookmark_outline,
              size: 16, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text("常用标签".tl,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w600)),
          ),
          Text("点标签直接搜索 · 长按删除".tl,
              style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
          buildClearFavoriteButton(logic),
        ],
      ),
    ).toSliver();
    yield StateBuilder<PreSearchController>(
      builder: (logic) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in appdata.favoriteTags)
                ActionChip(
                  label: Text(
                    tag.contains(':')
                        ? tag.substring(tag.indexOf(':') + 1)
                        : tag,
                    style: const TextStyle(fontSize: 12),
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    final rawType = tag.split(':').first;
                    final type = switch (rawType) {
                      "Picacg" => 'picacg',
                      "EHentai" => 'ehentai',
                      "JMComic" => 'jm',
                      "hitomi" => 'hitomi',
                      "HtComic" => 'htmanga',
                      "Nhentai" => 'nhentai',
                      _ => rawType
                    };
                    final keyword = tag.substring(tag.indexOf(':') + 1);
                    search(keyword, type);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryTagChip extends StatelessWidget {
  const _HistoryTagChip({
    required this.label,
    required this.onTap,
    required this.onDelete,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest.withOpacity(0.5),
      borderRadius: BorderRadius.circular(9),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.history, size: 13, color: colors.onSurfaceVariant),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13)),
                ),
                InkWell(
                  onTap: onDelete,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.close, size: 13, color: colors.outline),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/source_group_tabs.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/pages/hanime/browser_host.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/aggregated_search.dart';
import 'package:pica_comic/foundation/pair.dart';
import 'package:pica_comic/foundation/read_progress_filter.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/eh_network/tag_settings.dart';
import 'package:pica_comic/network/eh_network/tag_stack.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/nhentai_network/tag_settings.dart';
import 'package:pica_comic/network/nhentai_network/tag_stack.dart';
import 'package:pica_comic/pages/nhentai/tag_stack_bar.dart';
import 'package:pica_comic/pages/ehentai/tag_stack_bar.dart';
import 'package:pica_comic/network/search_language.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/pre_search_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:pica_comic/tools/translations.dart';

part 'aggregated_search_page.dart';

class _SearchPageComicList extends ComicsPage<BaseComic> {
  const _SearchPageComicList({
    super.key,
    required this.keyword,
    required this.languageIndex,
    required this.options,
    required this.header,
    required this.sourceKey,
  });

  final String keyword;

  final int languageIndex;

  final List<String> options;

  @override
  final String sourceKey;

  @override
  final Widget header;

  @override
  Future<Res<List<BaseComic>>> getComics(int i) async {
    final searchData = ComicSource.find(sourceKey)!.searchPageData!;
    final query = sourceKey == 'nhentai'
        ? withNhentaiSearchLanguage(keyword, languageIndex)
        : withDefaultSearchLanguage(keyword, languageIndex,
            enabled: searchData.enableLanguageFilter);
    return await searchData.loadPage!(query, i, options);
  }

  @override
  String? get tag => '$sourceKey search page with $keyword and $languageIndex';

  @override
  String? get title => null;
}

/// Remembers which search opened a gallery so its tags can refine that search.
class SearchPageContext {
  SearchPageContext._();

  static final _pages = <_SearchResultPageState>{};
  static final _comics = <String, List<(_SearchResultPageState?, String)>>{};
  static const _maxEntriesPerComic = 8;

  static void onComicOpened(String sourceKey, String comicId) {
    _SearchResultPageState? current;
    for (final page in _pages.toList().reversed) {
      if (page.mounted &&
          page.sourceKey == sourceKey &&
          ModalRoute.of(page.context)?.isCurrent == true) {
        current = page;
        break;
      }
    }
    final entries = _comics.putIfAbsent('$sourceKey:$comicId', () => []);
    entries.add((current, current?.keyword ?? ''));
    if (entries.length > _maxEntriesPerComic) entries.removeAt(0);
  }

  static String? keywordForComic(String sourceKey, String comicId) {
    final entry = _comics['$sourceKey:$comicId']?.lastOrNull;
    return entry == null || entry.$1 == null ? null : entry.$2;
  }

  static void _unregister(_SearchResultPageState page) {
    _pages.remove(page);
    for (final entries in _comics.values) {
      entries.removeWhere((entry) => identical(entry.$1, page));
    }
    _comics.removeWhere((_, entries) => entries.isEmpty);
  }
}

class SearchResultPage extends StatefulWidget {
  const SearchResultPage({
    super.key,
    required this.keyword,
    this.options = const [],
    this.initialLanguageIndex,
    required this.sourceKey,
  });

  final String keyword;

  final List<String> options;

  final int? initialLanguageIndex;

  final String sourceKey;

  static final Set<_SearchResultPageState> _activePages = {};

  static void updateDefaultLanguage(int languageIndex) {
    for (final page in _activePages.toList()) {
      page.updateDefaultLanguage(languageIndex);
    }
    for (final page in AggregatedSearchPage._activePages.toList()) {
      page.updateDefaultLanguage(languageIndex);
    }
  }

  @override
  State<SearchResultPage> createState() => _SearchResultPageState();
}

class _SearchResultPageState extends State<SearchResultPage> {
  var controller = TextEditingController();
  bool _showFab = true;
  late String keyword = widget.keyword.trim();
  late int languageIndex =
      widget.initialLanguageIndex ?? int.tryParse(appdata.settings[69]) ?? 0;

  OverlayEntry? get suggestionOverlay => suggestionsController.entry;
  late _SuggestionsController suggestionsController;
  late var sourceKey = widget.sourceKey;
  late var options = widget.options;

  @override
  void initState() {
    controller.text = keyword.trim();
    suggestionsController = _SuggestionsController(controller);
    SearchResultPage._activePages.add(this);
    SearchPageContext._pages.add(this);
    NhentaiTagSettings.changes.addListener(_refreshNhentaiTags);
    super.initState();
    unawaited(PreSearchController.addSearchHistory(keyword));
  }

  @override
  void dispose() {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
        .catchError((_) {}));
    if (suggestionOverlay != null) {
      suggestionsController.remove();
    }
    SearchResultPage._activePages.remove(this);
    SearchPageContext._unregister(this);
    NhentaiTagSettings.changes.removeListener(_refreshNhentaiTags);
    controller.dispose();
    super.dispose();
  }

  List<EhTagTerm>? get stackedTerms {
    if (sourceKey != 'ehentai' || !EhTagSettings.stackEnabled) return null;
    final terms = ehTermsFromKeyword(keyword);
    return terms == null || terms.length < 2 ? null : terms;
  }

  void removeStackedTerm(EhTagTerm term) {
    final rest = [
      for (final current in ehTermsFromKeyword(keyword) ?? const <EhTagTerm>[])
        if (!current.sameTarget(term)) current,
    ];
    final next = ehKeywordFromTerms(rest);
    controller.text = next;
    _search(next);
  }

  void updateDefaultLanguage(int index) {
    if (!mounted || languageIndex == index) return;
    setState(() => languageIndex = index);
  }

  void _refreshNhentaiTags() {
    if (sourceKey == 'nhentai') setState(() {});
  }

  void onChanged(String s) {
    suggestionsController.findSuggestions();
    if (suggestionOverlay != null) {
      if (suggestionsController.suggestions.isEmpty) {
        suggestionsController.remove();
      } else {
        suggestionsController.updateWidget();
      }
    } else if (suggestionsController.suggestions.isNotEmpty) {
      suggestionsController.entry = OverlayEntry(
        builder: (context) {
          return Positioned(
            top: context.padding.top + 56 + 16,
            left: 0,
            right: 0,
            bottom: 0,
            child: Material(
              child: _Suggestions(
                controller: suggestionsController,
              ),
            ),
          );
        },
      );
      Overlay.of(context).insert(suggestionOverlay!);
    }
  }

  void update() {
    _search(controller.text);
  }

  void _search(String value) {
    final next = value.trim();
    if (next == keyword) return;
    setState(() => keyword = next);
    unawaited(PreSearchController.addSearchHistory(next));
  }

  @override
  Widget build(BuildContext context) {
    final comicSource =
        ComicSource.find(sourceKey) ?? (throw "source $sourceKey not found");
    final searchData = comicSource.searchPageData!;
    final effectiveOptions = searchData.searchOptions != null &&
            searchData.searchOptions!.length != options.length
        ? searchData.searchOptions!.map((e) => e.defaultValue).toList()
        : options;
    final query = sourceKey == 'nhentai'
        ? withNhentaiSearchLanguage(keyword, languageIndex)
        : withDefaultSearchLanguage(
            keyword,
            languageIndex,
            enabled: searchData.enableLanguageFilter,
          );
    if (searchData.overrideSearchResultBuilder != null) {
      return CloudflareScopeMarker.sources(
        {sourceKey},
        child: KeyedSubtree(
          key: ValueKey('$sourceKey:$query:${effectiveOptions.join(',')}'),
          child:
              searchData.overrideSearchResultBuilder!(query, effectiveOptions),
        ),
      );
    }

    Widget trailing;
    if (context.width < 400) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '搜索'.tl,
            icon: const Icon(Icons.search),
            onPressed: update,
          ),
          Button.icon(
            icon: const Icon(Icons.more_horiz),
            onPressed: more,
          ),
        ],
      );
    } else {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Button.icon(
            icon: const Icon(Icons.dataset_outlined),
            onPressed: changeSource,
          ),
          const SizedBox(
            width: 4,
          ),
          Button.icon(
            icon: const Icon(Icons.tune),
            onPressed: showSearchOptions,
          ),
        ],
      );
    }

    final stackedTerms = this.stackedTerms;
    final contextStripHeight = 40.0;
    final topSafe = MediaQuery.paddingOf(context).top;
    final headerHeight = topSafe +
        (stackedTerms == null ? 70.0 : 70.0 + EhTagStackBar.height) +
        contextStripHeight;
    final searchBar = FloatingSearchBar(
      onSearch: (s) {
        suggestionsController.suggestions.clear();
        suggestionsController.remove();
        _search(s);
      },
      controller: controller,
      onChanged: onChanged,
      trailing: trailing,
    );
    final header = SliverPersistentHeader(
      pinned: _showFab && SmoothScrollProvider.isMouseScroll,
      floating: !SmoothScrollProvider.isMouseScroll,
      delegate: _SliverAppBarDelegate(
        minHeight: headerHeight,
        maxHeight: headerHeight,
        child: Material(
          color: context.colorScheme.surface,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(height: topSafe),
              SizedBox(height: 70, child: searchBar),
              if (stackedTerms != null)
                SizedBox(
                  height: EhTagStackBar.height,
                  child: EhTagStackBar(
                    terms: stackedTerms,
                    onRemove: removeStackedTerm,
                  ),
                ),
              SizedBox(
                height: contextStripHeight,
                child:
                    _buildContextStrip(context, comicSource, effectiveOptions),
              ),
            ],
          ),
        ),
      ),
    );
    final resultsKey = ValueKey(
      '$query${effectiveOptions.toString()}$sourceKey${sourceKey == 'nhentai' ? NhentaiTagSettings.changes.value : ''}',
    );
    final results = searchData.customResultsBuilder == null
        ? _SearchPageComicList(
            keyword: keyword,
            languageIndex: languageIndex,
            sourceKey: sourceKey,
            key: resultsKey,
            header: header,
            options: effectiveOptions,
          )
        : KeyedSubtree(
            key: resultsKey,
            child: searchData.customResultsBuilder!(
                query, effectiveOptions, header),
          );

    return CloudflareScopeMarker.sources(
      {sourceKey},
      child: Scaffold(
        floatingActionButton: _showFab
            ? FloatingActionButton(
                onPressed: update,
                child: const Icon(Icons.search),
              )
            : null,
        body: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) {
            if (suggestionsController.entry != null) {
              suggestionsController.remove();
            }
            final ScrollDirection direction = notification.scrollDelta! < 0
                ? ScrollDirection.forward
                : ScrollDirection.reverse;
            var showFab = _showFab;
            if (direction == ScrollDirection.reverse) {
              _showFab = false;
            } else if (direction == ScrollDirection.forward) {
              _showFab = true;
            }
            if (_showFab == showFab) return true;
            setState(() {});
            return false;
          },
          child: NhentaiTagScope(
            terms: sourceKey == 'nhentai' && NhentaiTagSettings.stackEnabled
                ? nhentaiTermsFromKeyword(keyword) ?? const []
                : const [],
            child: results,
          ),
        ),
      ),
    );
  }

  void more() {
    showMenu(
      context: context,
      elevation: 2,
      color: context.colorScheme.surface,
      position: RelativeRect.fromLTRB(
        MediaQuery.of(context).size.width - 48,
        56,
        0,
        0,
      ),
      items: [
        PopupMenuItem(
          value: 0,
          child: Text("切换源".tl),
        ),
        PopupMenuItem(
          value: 1,
          child: Text("搜索选项".tl),
        ),
      ],
    ).then((value) {
      if (!mounted) return;
      if (value == 0) {
        changeSource();
      } else if (value == 1) {
        showSearchOptions();
      }
    });
  }

  Widget _buildContextStrip(BuildContext context, ComicSource currentSource,
      List<String> effectiveOptions) {
    final colors = Theme.of(context).colorScheme;
    final searchData = currentSource.searchPageData;
    final optionLabels = <String>[];
    final optionDefs = searchData?.searchOptions ?? const <SearchOptions>[];
    for (var i = 0; i < optionDefs.length && i < effectiveOptions.length; i++) {
      final label = optionDefs[i].options[effectiveOptions[i]];
      if (label != null && label.isNotEmpty) optionLabels.add(label.tl);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  InkWell(
                    key: const Key('search-context-source'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: changeSource,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.swap_horiz, size: 15, color: colors.primary),
                        const SizedBox(width: 5),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 110),
                          child: Text(currentSource.name.tl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: colors.primary)),
                        ),
                        const SizedBox(width: 2),
                        Icon(Icons.arrow_drop_down,
                            size: 16, color: colors.primary),
                      ]),
                    ),
                  ),
                  if (optionLabels.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Text(optionLabels.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: colors.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          ),
          InkWell(
            key: const Key('search-context-options'),
            borderRadius: BorderRadius.circular(8),
            onTap: showSearchOptions,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.filter_alt_outlined,
                    size: 14, color: colors.onSurfaceVariant),
                const SizedBox(width: 3),
                Text('选项'.tl,
                    style: TextStyle(
                        fontSize: 12, color: colors.onSurfaceVariant)),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  void changeSource() {
    final sources =
        ComicSource.sources.where((e) => e.searchPageData != null).toList();
    var selectedKey = sourceKey;
    final colors = Theme.of(context).colorScheme;
    showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: colors.surface,
            surfaceTintColor: Colors.transparent,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('切换源'.tl,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            content: SizedBox(
              width: 340,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.55),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final source in sources)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Material(
                            color: source.key == selectedKey
                                ? colors.primaryContainer.withOpacity(0.55)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            clipBehavior: Clip.antiAlias,
                            child: RadioListTile<String>(
                              value: source.key,
                              groupValue: selectedKey,
                              onChanged: (value) {
                                if (value != null) {
                                  setDialogState(() => selectedKey = value);
                                }
                              },
                              title: Text(source.name.tl,
                                  style: const TextStyle(fontSize: 14)),
                              controlAffinity: ListTileControlAffinity.trailing,
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              dense: true,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text('取消'.tl)),
              FilledButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  _pickSource(selectedKey);
                },
                child: Text('确认'.tl),
              ),
            ],
          );
        });
      },
    );
  }

  void _pickSource(String key) {
    if (key == sourceKey || !mounted) return;
    final searchData = ComicSource.find(key)?.searchPageData;
    if (searchData == null) return;
    setState(() {
      sourceKey = key;
      options =
          (searchData.searchOptions ?? []).map((e) => e.defaultValue).toList();
    });
  }

  void showSearchOptions() {
    showDialog(
      context: context,
      useSafeArea: false,
      builder: (context) => _SearchOptions(
        current: options,
        sourceKey: sourceKey,
        onChanged: (options) {
          if (!mounted) return;
          setState(() {
            this.options = options;
          });
        },
      ),
    );
  }
}

class _SliverAppBarDelegate extends SliverPersistentHeaderDelegate {
  _SliverAppBarDelegate(
      {required this.child, required this.maxHeight, required this.minHeight});

  final double minHeight;
  final double maxHeight;
  final Widget child;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox.expand(
      child: child,
    );
  }

  @override
  double get maxExtent => minHeight;

  @override
  double get minExtent => max(maxHeight, minHeight);

  @override
  bool shouldRebuild(SliverPersistentHeaderDelegate oldDelegate) {
    return oldDelegate is! _SliverAppBarDelegate ||
        child != oldDelegate.child ||
        maxHeight != oldDelegate.maxExtent ||
        minHeight != oldDelegate.minExtent;
  }
}

class _SuggestionsController {
  _SuggestionsState? _state;

  final TextEditingController controller;

  OverlayEntry? entry;

  void updateWidget() {
    _state?.update();
  }

  void remove() {
    entry?.remove();
    entry = null;
  }

  var suggestions = <Pair<String, TranslationType>>[];

  void findSuggestions() {
    var text = controller.text.split(" ").last;
    var suggestions = this.suggestions;

    suggestions.clear();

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

  _SuggestionsController(this.controller);
}

class _Suggestions extends StatefulWidget {
  const _Suggestions({required this.controller});

  final _SuggestionsController controller;

  @override
  State<_Suggestions> createState() => _SuggestionsState();
}

class _SuggestionsState extends State<_Suggestions> {
  void update() {
    setState(() {});
  }

  @override
  void initState() {
    widget.controller._state = this;
    super.initState();
  }

  @override
  void didUpdateWidget(covariant _Suggestions oldWidget) {
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._state = null;
      widget.controller._state = this;
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  Widget build(BuildContext context) {
    return buildSuggestions(context);
  }

  Widget buildSuggestions(BuildContext context) {
    bool showMethod = MediaQuery.of(context).size.width < 600;
    bool showTranslation = App.locale.languageCode == "zh";

    Widget buildItem(Pair<String, TranslationType> value) {
      var subTitle = TagsTranslation.translationTagWithNamespace(
          value.left, value.right.name);
      return ListTile(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Expanded(
              child: Text(
                value.left,
                maxLines: 2,
              ),
            ),
            if (!showMethod)
              const SizedBox(
                width: 12,
              ),
            if (!showMethod && showTranslation)
              Text(
                subTitle,
                style: TextStyle(
                    fontSize: 14, color: Theme.of(context).colorScheme.outline),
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

    return Column(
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
                  widget.controller.suggestions.clear();
                  widget.controller.remove();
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
            itemCount: widget.controller.suggestions.length,
            itemBuilder: (context, index) =>
                buildItem(widget.controller.suggestions[index]),
          ),
        )
      ],
    );
  }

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

  void onSelected(String text, TranslationType? type) {
    var controller = widget.controller.controller;
    var words = controller.text.split(" ");
    if (words.length >= 2 &&
        check("${words[words.length - 2]} ${words[words.length - 1]}", text,
            text.translateTagsToCN)) {
      controller.text = controller.text.replaceLast(
          "${words[words.length - 2]} ${words[words.length - 1]}", "");
    } else {
      controller.text =
          controller.text.replaceLast(words[words.length - 1], "");
    }
    if (type != null) {
      controller.text += "${type.name}:$text ";
    } else {
      controller.text += "$text ";
    }
    widget.controller.suggestions.clear();
    widget.controller.remove();
  }
}

class _SearchOptions extends StatefulWidget {
  const _SearchOptions({
    required this.current,
    required this.sourceKey,
    required this.onChanged,
    this.languageIndex,
  });

  final List<String> current;

  final String sourceKey;

  final int? languageIndex;

  final void Function(List<String>) onChanged;

  @override
  State<_SearchOptions> createState() => _SearchOptionsState();
}

class _SearchOptionsState extends State<_SearchOptions> {
  late SearchPageData data;

  var options = <String>[];

  @override
  void initState() {
    data = ComicSource.find(widget.sourceKey)!.searchPageData!;
    options = List<String>.of(widget.current);
    if (data.searchOptions != null &&
        options.length != data.searchOptions!.length) {
      options = data.searchOptions!.map((e) => e.defaultValue).toList();
    }
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "搜索选项".tl,
      content: buildSearchOptions(context),
      actions: [
        Button.filled(
          child: Text("确认".tl),
          onPressed: () {
            context.pop();
            widget.onChanged(options);
          },
        )
      ],
    );
  }

  Widget buildSearchOptions(BuildContext context) {
    var children = <Widget>[];
    if (data.customOptionsBuilder != null) {
      children.add(
        data.customOptionsBuilder!(context, options, (options) {
          this.options = options;
        }),
      );
    } else {
      final searchOptions = data.searchOptions ?? <SearchOptions>[];
      final languageIndex =
          widget.languageIndex ?? int.tryParse(appdata.settings[69]) ?? 0;
      for (int i = 0; i < searchOptions.length; i++) {
        final option = searchOptions[i];
        if (shouldHideSourceLanguageOption(
          label: option.label,
          enableLanguageFilter: data.enableLanguageFilter,
          languageIndex: languageIndex,
        )) {
          continue;
        }
        children.add(ListTile(
          title: Text(option.label),
        ));
        children.add(Wrap(
          runSpacing: 8,
          spacing: 8,
          children: option.options.entries.map((e) {
            return InkWell(
              onTap: () {
                setState(() {
                  options[i] = e.key;
                });
              },
              borderRadius: BorderRadius.circular(8),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                decoration: BoxDecoration(
                  color: options[i] == e.key
                      ? context.colorScheme.primaryContainer
                      : context.colorScheme.primaryContainer.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text(e.value.tl),
                ),
              ),
            );
          }).toList(),
        ).paddingHorizontal(16));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ).paddingBottom(12);
  }
}

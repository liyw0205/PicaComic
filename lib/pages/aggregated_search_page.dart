part of 'search_result_page.dart';

class AggregatedSearchPage extends StatefulWidget {
  const AggregatedSearchPage({
    super.key,
    required this.keyword,
    this.initialOptions = const {},
    this.initialLanguageIndex,
  });

  final String keyword;
  final Map<String, List<String>> initialOptions;
  final int? initialLanguageIndex;
  static final _activePages = <_AggregatedSearchPageState>{};

  @override
  State<AggregatedSearchPage> createState() => _AggregatedSearchPageState();
}

class _AggregatedSearchPageState extends State<AggregatedSearchPage> {
  final _search = AggregatedSearchController();
  final _text = TextEditingController();
  final _separateScroll = ScrollController();
  final _mergedScroll = ScrollController();
  late final _available = ComicSource.sources
      .where((source) => source.searchPageData?.loadPage != null)
      .toList(growable: false);
  final _selected = <String>{};
  final _options = <String, List<String>>{};
  late int _languageIndex;
  late String _keyword;
  bool _merged = false;

  @override
  void initState() {
    super.initState();
    _text.text = widget.keyword;
    _languageIndex =
        widget.initialLanguageIndex ?? int.tryParse(appdata.settings[69]) ?? 0;
    _selected.addAll(_available.map((source) => source.key));
    for (final entry in widget.initialOptions.entries) {
      _options[entry.key] = List.of(entry.value);
    }
    _search.addListener(_changed);
    ReadProgressFilter.instance.changes.addListener(_changed);
    NhentaiTagSettings.changes.addListener(_refreshTags);
    AggregatedSearchPage._activePages.add(this);
    _run();
  }

  @override
  void dispose() {
    AggregatedSearchPage._activePages.remove(this);
    NhentaiTagSettings.changes.removeListener(_refreshTags);
    ReadProgressFilter.instance.changes.removeListener(_changed);
    _search.removeListener(_changed);
    _search.dispose();
    _text.dispose();
    _separateScroll.dispose();
    _mergedScroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _refreshTags() {
    if (_selected.contains('nhentai')) _run(false);
  }

  void updateDefaultLanguage(int value) {
    if (!mounted || value == _languageIndex) return;
    _languageIndex = value;
    _run(false);
  }

  void _run([bool submit = true]) {
    if (submit) _keyword = _text.text.trim();
    _search.search([
      for (final source in _available)
        if (_selected.contains(source.key) &&
            ComicSource.find(source.key) != null)
          AggregatedSearchQuery.forSource(source,
              keyword: _keyword,
              languageIndex: _languageIndex,
              options: _options[source.key]),
    ]);
    for (final scroll in [_separateScroll, _mergedScroll]) {
      if (scroll.hasClients) scroll.jumpTo(0);
    }
    if (submit) unawaited(PreSearchController.addSearchHistory(_keyword));
  }

  List<BaseComic> _visible(AggregatedSearchSource source) {
    final comics = appdata.appSettings.fullyHideBlockedWorks
        ? source.comics.where((comic) => isBlocked(comic) == null).toList()
        : source.comics;
    return ReadProgressFilter.instance.filter(comics, source.query.sourceKey);
  }

  Future<void> _selectSources() async {
    final selected = _selected.toSet();
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        return AlertDialog(
          title: Text('搜索来源'.tl),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final source in _available)
                  CheckboxListTile(
                    title: Text(source.name.tl),
                    value: selected.contains(source.key),
                    onChanged: (checked) => update(() {
                      if (checked == true) {
                        selected.add(source.key);
                      } else {
                        selected.remove(source.key);
                      }
                    }),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context), child: Text('取消'.tl)),
            TextButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(context, selected),
                child: Text('确认'.tl)),
          ],
        );
      }),
    );
    if (!mounted || result == null || setEquals(result, _selected)) return;
    _selected
      ..clear()
      ..addAll(result);
    _run(false);
  }

  Future<void> _editOptions(AggregatedSearchSource source) => showDialog<void>(
        context: context,
        builder: (_) => _SearchOptions(
          current: source.query.options,
          sourceKey: source.query.sourceKey,
          languageIndex: _languageIndex,
          onChanged: (options) {
            if (!mounted) return;
            _options[source.query.sourceKey] = List.of(options);
            _run(false);
          },
        ),
      );

  Future<void> _loadMore() async {
    await Future.wait([
      for (final source in _search.sources)
        if (source.hasMore &&
            source.error == null &&
            !source.loading &&
            !source.queued)
          _search.loadMore(source.query.sourceKey),
    ]);
  }

  Widget _sourceHeader(AggregatedSearchSource source, int visibleCount) {
    final query = source.query;
    final data = ComicSource.find(query.sourceKey)?.searchPageData;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text('${query.sourceName.tl} ($visibleCount)',
                  maxLines: 2, overflow: TextOverflow.ellipsis)),
          if (source.loading || source.queued)
            const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
          if (_merged && source.hasMore && source.error == null)
            IconButton(
                tooltip: '${query.sourceName.tl}: ${'加载更多'.tl}',
                icon: const Icon(Icons.expand_more),
                onPressed: _search.stopped || source.loading || source.queued
                    ? null
                    : () => unawaited(_search.loadMore(query.sourceKey))),
          if (data != null &&
              (data.searchOptions != null || data.customOptionsBuilder != null))
            IconButton(
                tooltip: '搜索选项'.tl,
                icon: const Icon(Icons.tune),
                onPressed: () => unawaited(_editOptions(source))),
          IconButton(
              tooltip: '单源搜索'.tl,
              icon: const Icon(Icons.open_in_new),
              onPressed: data == null
                  ? null
                  : () => unawaited(
                      Navigator.of(context).push<void>(MaterialPageRoute(
                          builder: (_) => SearchResultPage(
                                keyword: query.keyword,
                                sourceKey: query.sourceKey,
                                options: query.options,
                                initialLanguageIndex: _languageIndex,
                              ))))),
        ]),
        if (source.error != null)
          Row(children: [
            Expanded(
                child: Text(source.error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
            IconButton(
                tooltip: '重试'.tl,
                icon: const Icon(Icons.refresh),
                onPressed: _search.stopped
                    ? null
                    : () => unawaited(_search.retry(query.sourceKey))),
          ]),
      ]),
    );
  }

  Widget _tile(AggregatedSearchSource source, BaseComic comic,
      {bool badge = false}) {
    final query = source.query;
    if (ComicSource.find(query.sourceKey) == null) {
      return Center(child: Text('图源不可用'.tl));
    }
    final tile = NhentaiTagScope(
      terms: query.sourceKey == 'nhentai' && NhentaiTagSettings.stackEnabled
          ? nhentaiTermsFromKeyword(query.keyword) ?? const []
          : const [],
      child: buildComicTile(context, comic, query.sourceKey),
    );
    if (!badge) return tile;
    return Stack(fit: StackFit.expand, children: [
      tile,
      Positioned(
          top: 8,
          right: 8,
          child: IgnorePointer(
              child: Material(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(query.sourceName.tl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall)),
            ),
          ))),
    ]);
  }

  List<Widget> _sourceSlivers(AggregatedSearchSource source) {
    final comics = _visible(source);
    return [
      SliverToBoxAdapter(child: _sourceHeader(source, comics.length)),
      SliverGrid(
        gridDelegate: SliverGridDelegateWithComics(),
        delegate: SliverChildBuilderDelegate(
          (context, index) => _tile(source, comics[index]),
          childCount: comics.length,
        ),
      ),
      SliverToBoxAdapter(
          child: Center(
        child: source.hasMore && source.error == null
            ? TextButton.icon(
                onPressed: _search.stopped || source.loading || source.queued
                    ? null
                    : () => unawaited(_search.loadMore(source.query.sourceKey)),
                icon: const Icon(Icons.expand_more),
                label: Text('加载更多'.tl))
            : source.comics.isEmpty && source.error == null && !source.loading
                ? Padding(
                    padding: const EdgeInsets.all(12), child: Text('没有匹配结果'.tl))
                : const SizedBox(height: 8),
      )),
    ];
  }

  Widget _separateView() => CustomScrollView(
        controller: _separateScroll,
        slivers: [
          for (final source in _search.sources) ..._sourceSlivers(source),
        ],
      );

  Widget _mergedView() {
    final byKey = {
      for (final source in _search.sources) source.query.sourceKey: source
    };
    final visible = {
      for (final source in _search.sources)
        source.query.sourceKey:
            _visible(source).map((comic) => comic.id).toSet(),
    };
    final comics = _search.merged
        .where((item) => visible[item.sourceKey]!.contains(item.comic.id))
        .toList();
    return CustomScrollView(
      controller: _mergedScroll,
      slivers: [
        for (final source in _search.sources)
          SliverToBoxAdapter(
              child: _sourceHeader(
                  source, visible[source.query.sourceKey]!.length)),
        SliverGrid(
          gridDelegate: SliverGridDelegateWithComics(),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = comics[index];
              return KeyedSubtree(
                  key: ValueKey((item.sourceKey, item.comic.id)),
                  child:
                      _tile(byKey[item.sourceKey]!, item.comic, badge: true));
            },
            childCount: comics.length,
          ),
        ),
        SliverToBoxAdapter(
            child: Center(
          child: _search.sources
                  .any((source) => source.hasMore && source.error == null)
              ? TextButton.icon(
                  onPressed: _search.stopped ||
                          !_search.sources.any((source) =>
                              source.hasMore &&
                              source.error == null &&
                              !source.loading &&
                              !source.queued)
                      ? null
                      : () => unawaited(_loadMore()),
                  icon: const Icon(Icons.expand_more),
                  label: Text('加载更多'.tl))
              : comics.isEmpty && !_search.busy
                  ? Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text('没有匹配结果'.tl))
                  : const SizedBox(height: 12),
        )),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: TextField(
            controller: _text,
            decoration:
                InputDecoration(hintText: '聚合搜索'.tl, border: InputBorder.none),
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _run(),
          ),
          actions: [
            IconButton(
                tooltip: '搜索'.tl,
                icon: const Icon(Icons.search),
                onPressed: _run),
            IconButton(
                tooltip: (_search.stopped ? '继续' : '停止').tl,
                icon: Icon(_search.stopped ? Icons.play_arrow : Icons.stop),
                onPressed: _search.stopped
                    ? _search.resume
                    : _search.busy
                        ? _search.stop
                        : null),
          ],
        ),
        body: Column(children: [
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SegmentedButton<bool>(
                        segments: [
                          ButtonSegment(
                              value: false,
                              icon: const Icon(Icons.view_agenda_outlined),
                              label: Text('分源'.tl)),
                          ButtonSegment(
                              value: true,
                              icon: const Icon(Icons.grid_view),
                              label: Text('合并'.tl)),
                        ],
                        selected: {
                          _merged
                        },
                        onSelectionChanged: (value) =>
                            setState(() => _merged = value.single)),
                    IconButton(
                        tooltip: '搜索来源'.tl,
                        icon: const Icon(Icons.filter_list),
                        onPressed: () => unawaited(_selectSources())),
                    PopupMenuButton<int>(
                      tooltip: '语言'.tl,
                      icon: const Icon(Icons.translate),
                      initialValue: _languageIndex,
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 0, child: Text('全部'.tl)),
                        for (var i = 0; i < searchLanguages.length; i++)
                          PopupMenuItem(
                              value: i + 1, child: Text(searchLanguages[i].tl)),
                      ],
                      onSelected: updateDefaultLanguage,
                    ),
                  ])),
          Expanded(
              child: _available.isEmpty
                  ? Center(child: Text('没有可用的搜索源'.tl))
                  : IndexedStack(
                      index: _merged ? 1 : 0,
                      children: [_separateView(), _mergedView()])),
        ]),
      );
}

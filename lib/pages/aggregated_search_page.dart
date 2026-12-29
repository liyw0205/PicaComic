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
  final _switcher = SourceGroupSwitcherController();
  final _hanimeBrowserNetwork = HanimeNetwork();
  final _missavState =
      ValueNotifier<_MissAvExternalState>(const _MissAvExternalState());
  late final _available = ComicSource.sources
      .where((source) => source.searchPageData?.loadPage != null)
      .toList(growable: false);
  final _selected = <String>{};
  final _options = <String, List<String>>{};
  late int _languageIndex;
  late String _keyword = '';
  String? _selectedSourceKey;
  // -1: all, 0: comic sources, 1: video sources
  int _typeFilter = -1;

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
    if (_text.text.trim().isNotEmpty) {
      _run();
    } else {
      _keyword = '';
    }
  }

  @override
  void dispose() {
    AggregatedSearchPage._activePages.remove(this);
    NhentaiTagSettings.changes.removeListener(_refreshTags);
    ReadProgressFilter.instance.changes.removeListener(_changed);
    _search.removeListener(_changed);
    _search.dispose();
    _missavState.dispose();
    _text.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _refreshTags() {
    if (_keyword.isNotEmpty && _selected.contains('nhentai')) _run(false);
  }

  void updateDefaultLanguage(int value) {
    if (!mounted || value == _languageIndex) return;
    _languageIndex = value;
    _run(false);
  }

  void _run([bool submit = true]) {
    if (submit) {
      _keyword = _text.text.trim();
      if (_keyword.isEmpty) {
        _search.stop();
        setState(() {});
        return;
      }
    }
    _search.search([
      for (final source in _available)
        if (_selected.contains(source.key) &&
            source.key != 'missav' &&
            _matchesType(source.key) &&
            ComicSource.find(source.key) != null)
          AggregatedSearchQuery.forSource(source,
              keyword: _keyword,
              languageIndex: _languageIndex,
              options: _options[source.key]),
    ]);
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
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return StatefulBuilder(builder: (context, update) {
          void setAll(Iterable<String> keys, bool value) {
            update(() {
              for (final k in keys) {
                if (value) {
                  selected.add(k);
                } else {
                  selected.remove(k);
                }
              }
            });
          }

          List<String> groupKeys(bool video) => [
                for (final source in _available)
                  if (videoSourceKeys.contains(source.key) == video) source.key
              ];

          final allKeys = _available.map((s) => s.key).toList();
          return AlertDialog(
            backgroundColor: colors.surface,
            surfaceTintColor: Colors.transparent,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            title: Row(children: [
              Expanded(
                child: Text('搜索来源'.tl,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w600)),
              ),
              Text('已选 ${selected.length}/${_available.length}',
                  style:
                      TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
            ]),
            contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.done_all, size: 16),
                        label:
                            Text('全选'.tl, style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setAll(allKeys, true),
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.clear_all, size: 16),
                        label:
                            Text('清空'.tl, style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setAll(allKeys, false),
                      ),
                      ActionChip(
                        label: Text('漫画源'.tl,
                            style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          update(() {
                            selected.clear();
                            selected.addAll(groupKeys(false));
                          });
                        },
                      ),
                      ActionChip(
                        label: Text('视频源'.tl,
                            style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          update(() {
                            selected.clear();
                            selected.addAll(groupKeys(true));
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Divider(height: 1, color: colors.outlineVariant),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final source in _available)
                            CheckboxListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              controlAffinity: ListTileControlAffinity.leading,
                              title: Text(source.name.tl,
                                  style: const TextStyle(fontSize: 14)),
                              value: selected.contains(source.key),
                              onChanged: (checked) => update(() {
                                if (checked == true) {
                                  selected.add(source.key);
                                } else {
                                  selected.remove(source.key);
                                }
                              }),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text('取消'.tl)),
              FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(context, selected),
                  child: Text('确认'.tl)),
            ],
          );
        });
      },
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

  List<SourceGroupItem> _groupItems() {
    final items = <SourceGroupItem>[
      for (final available in _available)
        if (_search.sources.any((s) => s.query.sourceKey == available.key) ||
            (available.key == 'missav' &&
                _keyword.isNotEmpty &&
                _selected.contains('missav') &&
                _matchesType('missav')))
          SourceGroupItem(
            key: available.key,
            title: available.name,
            isVideo: videoSourceKeys.contains(available.key),
          ),
    ];
    if (items.isEmpty) return items;
    if (!items.any((e) => e.key == _selectedSourceKey)) {
      // Respect the active type filter when picking a fallback selection.
      _selectedSourceKey = items.first.key;
    }
    return items;
  }

  Widget _sourceTabLabel(
      BuildContext context, SourceGroupItem item, bool selected) {
    return ValueListenableBuilder<_MissAvExternalState>(
      valueListenable: _missavState,
      builder: (context, st, _) =>
          _sourceTabLabelContent(context, item, selected, st),
    );
  }

  Widget _sourceTabLabelContent(BuildContext context, SourceGroupItem item,
      bool selected, _MissAvExternalState missavSt) {
    final isMissav = item.key == 'missav';
    AggregatedSearchSource? source;
    for (final entry in _search.sources) {
      if (entry.query.sourceKey == item.key) {
        source = entry;
        break;
      }
    }
    final colors = Theme.of(context).colorScheme;
    final color =
        selected ? colors.onPrimaryContainer : colors.onSurfaceVariant;
    Widget? badge;
    if (isMissav) {
      if (missavSt.loading) {
        badge = const Padding(
          padding: EdgeInsets.only(left: 4),
          child: SizedBox.square(
              dimension: 12,
              child: CircularProgressIndicator(strokeWidth: 1.8)),
        );
      } else if (missavSt.error != null) {
        final isCf = CloudflareException.fromString(missavSt.error!) != null;
        badge = Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Icon(isCf ? Icons.shield_outlined : Icons.error_outline,
              size: 14, color: colors.error),
        );
      }
    } else if (source != null && (source.loading || source.queued)) {
      badge = const Padding(
        padding: EdgeInsets.only(left: 4),
        child: SizedBox.square(
            dimension: 12, child: CircularProgressIndicator(strokeWidth: 1.8)),
      );
    } else if (source?.error != null) {
      final isCf = CloudflareException.fromString(source!.error!) != null;
      badge = Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Icon(isCf ? Icons.shield_outlined : Icons.error_outline,
            size: 14, color: colors.error),
      );
    }
    final String label;
    if (isMissav) {
      label =
          '${item.title.tl}${missavSt.visited ? ' (${missavSt.count})' : ''}';
    } else {
      label =
          '${item.title.tl}${source != null ? ' (${_visible(source).length})' : ''}';
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 190),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: color)),
        ),
        if (badge != null) badge,
      ]),
    );
  }

  Widget _sourceStatusBar(AggregatedSearchSource source, int visibleCount) {
    final query = source.query;
    final data = ComicSource.find(query.sourceKey)?.searchPageData;
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: 12, right: 4),
      child: Row(children: [
        Expanded(
          child: Text(
            '${query.sourceName.tl} · $visibleCount ${'条结果'.tl}'
            '${source.hasMore && !source.loading && source.error == null ? ' · ${'第 @num 页'.tlParams({
                    'num': '${source.page}'
                  })}' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        if (source.loading || source.queued)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: SizedBox.square(
                dimension: 15,
                child: CircularProgressIndicator(strokeWidth: 2)),
          ),
        if (source.error != null)
          Tooltip(
            message: '重试'.tl,
            child: TextButton(
              key: ValueKey('source-retry-${query.sourceKey}'),
              style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8)),
              onPressed: () =>
                  unawaited(_search.retryAfterVerification(query.sourceKey)),
              child: Text('重试'.tl, style: const TextStyle(fontSize: 12)),
            ),
          ),
        if (data != null &&
            (data.searchOptions != null || data.customOptionsBuilder != null))
          IconButton(
            tooltip: '搜索选项'.tl,
            icon: const Icon(Icons.tune, size: 19),
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(_editOptions(source)),
          ),
        IconButton(
          tooltip: '单源搜索'.tl,
          icon: const Icon(Icons.open_in_new, size: 19),
          visualDensity: VisualDensity.compact,
          onPressed: data == null
              ? null
              : () =>
                  unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => SearchResultPage(
                            keyword: query.keyword,
                            sourceKey: query.sourceKey,
                            options: query.options,
                            initialLanguageIndex: _languageIndex,
                          )))),
        ),
      ]),
    );
  }

  Widget _sourceError(AggregatedSearchSource source) {
    final colors = Theme.of(context).colorScheme;
    final raw = source.error!;
    final challenge = CloudflareException.fromString(raw);
    if (challenge != null) {
      final uri = Uri.tryParse(challenge.url);
      final origin = uri?.origin ?? challenge.urlOrigin;
      return Padding(
        key: ValueKey('source-error-${source.query.sourceKey}'),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Card(
          color: colors.errorContainer.withOpacity(0.45),
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${source.query.sourceName.tl} 触发 Cloudflare 人机验证',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.onErrorContainer)),
                const SizedBox(height: 4),
                Text('完成验证后会自动重新搜索当前来源（$origin）',
                    style: TextStyle(
                        fontSize: 12, color: colors.onSurfaceVariant)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.tonalIcon(
                    onPressed: () => unawaited(
                        CloudflareChallengeCenter.instance.open(origin)),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('验证并重新搜索'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => unawaited(
                        _search.retryAfterVerification(source.query.sourceKey)),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('直接重试'),
                  ),
                ]),
              ],
            ),
          ),
        ),
      );
    }
    final isLogin = raw.contains('Login') || raw.contains('登录');
    return Padding(
      key: ValueKey('source-error-${source.query.sourceKey}'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Card(
        color: colors.surfaceContainerHighest.withOpacity(0.6),
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  isLogin
                      ? '${source.query.sourceName.tl} 登录状态已失效，请重新登录后重试'
                      : '${source.query.sourceName.tl} 加载失败',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.error)),
              const SizedBox(height: 4),
              SelectableText(raw,
                  style: TextStyle(fontSize: 12, color: colors.onSurface)),
            ],
          ),
        ),
      ),
    );
  }

  void _openSourceComic(
      BuildContext context, String sourceKey, BaseComic item) {
    final source = ComicSource.find(sourceKey);
    if (source?.comicPageBuilder != null) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) =>
              source!.comicPageBuilder!(context, item.id, item.cover)));
    } else {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ComicPage(sourceKey: sourceKey, id: item.id)));
    }
  }

  Widget _videoTile(AggregatedSearchSource source, BaseComic comic) {
    final subtitle = [
      if (comic.subTitle.trim().isNotEmpty) comic.subTitle.trim(),
      if (comic.description.trim().isNotEmpty &&
          comic.description.trim() != comic.subTitle.trim())
        comic.description.trim(),
    ].take(2).join(' · ');
    return VideoLandscapeListRow(
      key: ValueKey(('video', source.query.sourceKey, comic.id)),
      title: comic.title,
      coverUrl: comic.cover,
      sourceKey: source.query.sourceKey,
      subtitle: subtitle.isEmpty ? '视频' : subtitle,
      badge: source.query.sourceName.tl,
      onTap: () => _openSourceComic(context, source.query.sourceKey, comic),
    );
  }

  bool _matchesType(String sourceKey) =>
      _typeFilter == -1 ||
      (_typeFilter == 1) == videoSourceKeys.contains(sourceKey);

  Widget _tile(AggregatedSearchSource source, BaseComic comic) {
    final query = source.query;
    if (ComicSource.find(query.sourceKey) == null) {
      return Center(child: Text('图源不可用'.tl));
    }
    return NhentaiTagScope(
      terms: query.sourceKey == 'nhentai' && NhentaiTagSettings.stackEnabled
          ? nhentaiTermsFromKeyword(query.keyword) ?? const []
          : const [],
      child: buildComicTile(context, comic, query.sourceKey),
    );
  }

  Widget _sourceBody(SourceGroupItem item) {
    if (item.key == 'missav') {
      return MissAvBrowseBody(
        key: ValueKey('agg-missav-body-$_keyword'),
        path: MissAvNetwork()
            .sitePath('/cn/search/${Uri.encodeComponent(_keyword.trim())}'),
        rendered: true,
        onStateChanged: (count, error, loading) {
          final prev = _missavState.value;
          if (prev.count == count &&
              prev.error == error &&
              prev.loading == loading) {
            return;
          }
          _missavState.value = _MissAvExternalState(
              count: count, error: error, loading: loading, visited: true);
        },
      );
    }
    AggregatedSearchSource? match;
    for (final s in _search.sources) {
      if (s.query.sourceKey == item.key) match = s;
    }
    final source = match;
    if (source == null) {
      return const SizedBox.shrink();
    }
    final comics = _visible(source);
    final isVideo = videoSourceKeys.contains(source.query.sourceKey);
    return Column(
      key: PageStorageKey('agg-source-body-${source.query.sourceKey}'),
      children: [
        _sourceStatusBar(source, comics.length),
        if (source.error != null) _sourceError(source),
        Expanded(
          child: CustomScrollView(
            key: PageStorageKey('agg-source-scroll-${source.query.sourceKey}'),
            slivers: [
              if (isVideo)
                if (videoListColumns() == 1)
                  SliverList.builder(
                    itemCount: comics.length,
                    itemBuilder: (context, index) =>
                        _videoTile(source, comics[index]),
                  )
                else
                  SliverGrid(
                    gridDelegate: SliverGridDelegateWithComics.forVideos(true),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _tile(source, comics[index]),
                      childCount: comics.length,
                    ),
                  )
              else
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
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: TextButton.icon(
                            onPressed: _search.stopped ||
                                    source.loading ||
                                    source.queued
                                ? null
                                : () => unawaited(
                                    _search.loadMore(source.query.sourceKey)),
                            icon: const Icon(Icons.expand_more, size: 18),
                            label: Text('加载更多'.tl),
                          ),
                        )
                      : comics.isEmpty &&
                              source.error == null &&
                              !source.loading
                          ? Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                '没有匹配结果'.tl,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                              ),
                            )
                          : const SizedBox(height: 16),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _switcherView() {
    final items = _groupItems();
    if (items.isEmpty) {
      return Center(child: Text('没有匹配当前类型的来源'.tl));
    }
    final initialKey = items.any((e) => e.key == _selectedSourceKey)
        ? _selectedSourceKey
        : items.first.key;
    return SourceGroupSwitcher(
      key: const ValueKey('aggregate-source-switcher'),
      items: items,
      initialPageKey: initialKey,
      switcherController: _switcher,
      onSelectedKeyChanged: (key) {
        if (key != null) _selectedSourceKey = key;
      },
      labelBuilder: _sourceTabLabel,
      emptyMessage: '暂未启用搜索源',
      bodyBuilder: (context, item) => _sourceBody(item),
    );
  }

  bool get _canLoadAllNext => _search.sources.any((source) =>
      source.hasMore &&
      source.error == null &&
      !source.loading &&
      !source.queued);

  List<Widget> _buildBrowserBridgeHosts() {
    final hanimeOn = _selected.contains('hanime') &&
        appdata.appSettings.isComicSourceEnabled('hanime');
    return [
      if (hanimeOn)
        Positioned(
          left: 0,
          bottom: 0,
          width: 1,
          height: 1,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Opacity(
                opacity: 0,
                child: HanimeBrowserHost(
                  network: _hanimeBrowserNetwork,
                  child: const SizedBox(width: 1, height: 1),
                ),
              ),
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasKeyword = _keyword.isNotEmpty;
    final sourceCountLabel =
        '${'来源'.tl} ${_selected.length}/${_available.length}';
    final scopeKeys = {for (final s in _search.sources) s.query.sourceKey};
    return CloudflareScopeMarker(
      scope: CloudflareScope.sources(scopeKeys),
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Container(
            height: 40,
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withOpacity(0.55),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  decoration: InputDecoration(
                    hintText: '输入关键词，多源同时搜索'.tl,
                    hintStyle: TextStyle(fontSize: 13, color: colors.outline),
                    border: InputBorder.none,
                    isCollapsed: true,
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _run(),
                ),
              ),
              InkWell(
                onTap: _run,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.search, size: 20, color: colors.primary),
                ),
              ),
            ]),
          ),
          actions: [
            IconButton(
              tooltip: (_search.stopped ? '继续' : '停止').tl,
              icon: Icon(_search.stopped ? Icons.play_arrow : Icons.stop),
              onPressed: _search.stopped
                  ? _search.resume
                  : _search.busy
                      ? _search.stop
                      : null,
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    SegmentedButton<int>(
                      key: const Key('aggregate-type-selector'),
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        textStyle:
                            WidgetStatePropertyAll(TextStyle(fontSize: 12)),
                      ),
                      segments: [
                        ButtonSegment(
                            value: -1,
                            icon: const Icon(Icons.apps, size: 14),
                            label: Text('全部'.tl)),
                        ButtonSegment(
                            value: 0,
                            icon:
                                const Icon(Icons.menu_book_outlined, size: 14),
                            label: Text('漫画'.tl)),
                        ButtonSegment(
                            value: 1,
                            icon: const Icon(Icons.movie_outlined, size: 14),
                            label: Text('视频'.tl)),
                      ],
                      selected: {_typeFilter},
                      onSelectionChanged: (value) {
                        final next = value.single;
                        if (next == _typeFilter) return;
                        setState(() => _typeFilter = next);
                        if (_keyword.isNotEmpty) _run(false);
                      },
                    ),
                    const SizedBox(width: 6),
                    ActionChip(
                      key: const Key('aggregate-source-chip'),
                      avatar: const Icon(Icons.source_outlined, size: 14),
                      label: Text(sourceCountLabel,
                          style: const TextStyle(fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                      tooltip: '搜索来源'.tl,
                      onPressed: () => unawaited(_selectSources()),
                    ),
                    const SizedBox(width: 6),
                    PopupMenuButton<int>(
                      tooltip: '语言'.tl,
                      initialValue: _languageIndex,
                      onSelected: updateDefaultLanguage,
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 0, child: Text('全部'.tl)),
                        for (var i = 0; i < searchLanguages.length; i++)
                          PopupMenuItem(
                              value: i + 1, child: Text(searchLanguages[i].tl)),
                      ],
                      child: Chip(
                        avatar: const Icon(Icons.translate, size: 14),
                        label: Text(
                          _languageIndex == 0
                              ? '全部'.tl
                              : searchLanguages[(_languageIndex - 1)
                                      .clamp(0, searchLanguages.length - 1)]
                                  .tl,
                          style: const TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    if (hasKeyword && _search.sources.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        key: const Key('aggregate-load-all-next'),
                        tooltip: '加载全部下一页'.tl,
                        onPressed: _canLoadAllNext
                            ? () => unawaited(_loadMore())
                            : null,
                        icon: const Icon(Icons.expand_more, size: 20),
                      ),
                    ],
                  ]),
                ),
              ),
              Divider(height: 1, thickness: 0.6, color: colors.outlineVariant),
              Expanded(
                child: Stack(fit: StackFit.expand, children: [
                  _available.isEmpty
                      ? Center(child: Text('没有可用的搜索源'.tl))
                      : !hasKeyword
                          ? _buildEmptyPrompt(colors)
                          : _switcherView(),
                  ..._buildBrowserBridgeHosts(),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyPrompt(ColorScheme colors) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.travel_explore, size: 52, color: colors.outline),
          const SizedBox(height: 12),
          Text('输入关键词后点击搜索，同时搜索多个来源'.tl,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
          const SizedBox(height: 6),
          Text('提示：点击上方来源标签或左右滑动切换来源'.tl,
              style: TextStyle(fontSize: 12, color: colors.outline)),
        ],
      ),
    );
  }
}

class _MissAvExternalState {
  const _MissAvExternalState(
      {this.count = 0, this.error, this.loading = false, this.visited = false});
  final int count;
  final String? error;
  final bool loading;
  final bool visited;
}

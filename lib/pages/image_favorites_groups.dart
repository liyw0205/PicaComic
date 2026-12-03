part of 'image_favorites.dart';

Widget _favoriteSelectionTile(Widget child,
    {required bool selecting,
    required bool selected,
    required String label,
    required VoidCallback onToggle}) {
  if (!selecting) return child;
  return Stack(fit: StackFit.expand, children: [
    IgnorePointer(child: child),
    Material(
        color: selected ? Colors.black12 : Colors.transparent,
        child: InkWell(onTap: onToggle, child: const SizedBox.expand())),
    Positioned(
        top: 4,
        right: 4,
        child: Checkbox(
          semanticLabel: label,
          value: selected,
          onChanged: (_) => onToggle(),
        )),
  ]);
}

Future<bool> _confirmFavoriteRemoval(BuildContext context,
        {required Future<ImageFavoriteRemoval> Function() prepare,
        int? groupCount}) async =>
    await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _FavoriteBulkRemovalDialog(
            prepare: prepare, groupCount: groupCount)) ==
    true;

class _FavoriteBulkRemovalDialog extends StatefulWidget {
  const _FavoriteBulkRemovalDialog({required this.prepare, this.groupCount});
  final Future<ImageFavoriteRemoval> Function() prepare;
  final int? groupCount;
  @override
  State<_FavoriteBulkRemovalDialog> createState() =>
      _FavoriteBulkRemovalState();
}

class _FavoriteBulkRemovalState extends State<_FavoriteBulkRemovalDialog> {
  ImageFavoriteRemoval? _selection;
  bool _preparing = true;
  bool _removing = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void dispose() {
    final selection = _selection;
    if (selection != null) {
      unawaited(
          selection.release().catchError((Object error, StackTrace stack) {
        Log.error('ImageFavorites', '${safeNetworkError(error)}\n$stack');
      }));
    }
    super.dispose();
  }

  Future<void> _prepare() async {
    setState(() {
      _preparing = true;
      _failed = false;
    });
    try {
      final selection = await widget.prepare();
      if (!mounted) {
        await selection.release();
        return;
      }
      setState(() {
        _selection = selection;
        _preparing = false;
      });
    } catch (error, stack) {
      Log.error('ImageFavorites', '${safeNetworkError(error)}\n$stack');
      if (mounted) {
        setState(() {
          _failed = true;
          _preparing = false;
        });
      }
    }
  }

  Future<void> _remove() async {
    if (_removing || _selection == null) return;
    setState(() {
      _removing = true;
      _failed = false;
    });
    try {
      await _selection!.delete();
    } catch (error, stack) {
      Log.error('ImageFavorites', '${safeNetworkError(error)}\n$stack');
      if (mounted) {
        setState(() {
          _removing = false;
          _failed = true;
        });
      }
      return;
    }
    if (!mounted) return;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(true);
    } else if (route.isActive) {
      navigator.removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_removing,
        child: AlertDialog(
          title: Text('确认删除'.tl),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_preparing)
                  const LinearProgressIndicator()
                else if (_selection != null)
                  Text(widget.groupCount == null
                      ? '${'删除所选图片收藏'.tl} (${_selection!.imageCount})？'
                      : '${'删除所选漫画的图片收藏'.tl} '
                          '(${widget.groupCount} ${'部漫画'.tl}，'
                          '${_selection!.imageCount} ${'张'.tl})？'),
                if (_failed)
                  Text('操作失败'.tl,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ]),
          actions: [
            TextButton(
                onPressed: _removing ? null : () => Navigator.of(context).pop(),
                child: Text('取消'.tl)),
            TextButton(
                onPressed: _preparing || _removing
                    ? null
                    : _selection == null
                        ? () => unawaited(_prepare())
                        : _selection!.imageCount == 0
                            ? null
                            : () => unawaited(_remove()),
                child: _removing
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Text((_selection == null ? '重试' : '确认').tl)),
          ],
        ),
      );
}

const _groupSortLabels = {
  ImageFavoriteGroupSort.newest: '最新收藏',
  ImageFavoriteGroupSort.oldest: '最早收藏',
  ImageFavoriteGroupSort.title: '标题',
  ImageFavoriteGroupSort.mostImages: '收藏数量从多到少',
  ImageFavoriteGroupSort.leastImages: '收藏数量从少到多',
};

class _ImageFavoriteGroupsView extends StatefulWidget {
  const _ImageFavoriteGroupsView(
      {super.key, required this.keyword, this.tileBuilder});
  final String keyword;
  final Widget Function(BuildContext, ImageFavorite)? tileBuilder;
  @override
  State<_ImageFavoriteGroupsView> createState() =>
      _ImageFavoriteGroupsViewState();
}

class _ImageFavoriteGroupsViewState extends State<_ImageFavoriteGroupsView> {
  final _scroll = ScrollController();
  final _groups = <ImageFavoriteGroup>[];
  final _selected = <String>{};
  var _sort = ImageFavoriteGroupSort.newest;
  ImageFavoriteGroupQuery _filter = const ImageFavoriteGroupQuery();
  ImageFavoriteGroupCursor? _cursor;
  int _generation = 0;
  int _total = 0;
  bool _loading = false;
  bool _hasMore = true;
  bool _failed = false;
  bool _selecting = false;
  bool _confirming = false;

  ImageFavoriteGroupQuery get _query => ImageFavoriteGroupQuery(
        keyword: widget.keyword,
        sort: _sort,
        minImages: _filter.minImages,
        maxImages: _filter.maxImages,
        since: _filter.since,
        until: _filter.until,
      );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    refresh();
  }

  @override
  void didUpdateWidget(_ImageFavoriteGroupsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword) _changeQuery();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 800) {
      unawaited(_load());
    }
  }

  void _changeQuery() {
    _selected.clear();
    _groups.clear();
    refresh();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void refresh() {
    _generation++;
    _cursor = null;
    _hasMore = true;
    _loading = false;
    unawaited(_load(replace: true, target: _groups.length));
  }

  Future<void> _load({bool replace = false, int target = 0}) async {
    if (_loading || !_hasMore) return;
    final generation = _generation;
    final query = _query;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final items = <ImageFavoriteGroup>[];
      var cursor = _cursor;
      late ImageFavoriteGroupPage page;
      do {
        page =
            await ImageFavoriteManager.getGroups(query: query, after: cursor);
        if (!mounted || generation != _generation) return;
        items.addAll(page.items);
        cursor = page.nextCursor;
      } while (replace && items.length < target && page.hasMore);
      setState(() {
        if (replace) _groups.clear();
        final keys = _groups.map((group) => group.key).toSet();
        _groups.addAll(items.where((group) => keys.add(group.key)));
        _cursor = cursor;
        _total = page.totalCount;
        _hasMore = page.hasMore;
        _loading = false;
        _selected.retainAll(_groups.map((group) => group.key));
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation) _onScroll();
      });
    } catch (error, stack) {
      Log.error('ImageFavorites', '${safeNetworkError(error)}\n$stack');
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _editFilter() async {
    final filter = await showDialog<ImageFavoriteGroupQuery>(
        context: context,
        builder: (_) => _ImageFavoriteFilterDialog(initial: _filter));
    if (filter != null && mounted) {
      _filter = filter;
      _changeQuery();
    }
  }

  Future<void> _removeSelected() async {
    if (_confirming) return;
    _confirming = true;
    final keys = _selected.toSet();
    try {
      final removed = await _confirmFavoriteRemoval(context,
          groupCount: keys.length,
          prepare: () => ImageFavoriteManager.prepareGroupRemoval(keys));
      if (removed && mounted) {
        _selected.clear();
        _selecting = false;
        refresh();
      }
    } finally {
      _confirming = false;
    }
  }

  Future<void> _open(ImageFavoriteGroup group) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => _FavoriteGroupImagesPage(
            group: group, tileBuilder: widget.tileBuilder)));
    if (mounted) refresh();
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text('${'漫画'.tl} ($_total)'),
                PopupMenuButton<ImageFavoriteGroupSort>(
                  tooltip: '排序'.tl,
                  icon: const Icon(Icons.sort),
                  initialValue: _sort,
                  itemBuilder: (_) => [
                    for (final entry in _groupSortLabels.entries)
                      PopupMenuItem(
                          value: entry.key, child: Text(entry.value.tl))
                  ],
                  onSelected: (sort) {
                    _sort = sort;
                    _changeQuery();
                  },
                ),
                IconButton(
                    tooltip: '筛选'.tl,
                    icon: Icon(_filter.minImages != null ||
                            _filter.maxImages != null ||
                            _filter.since != null ||
                            _filter.until != null
                        ? Icons.filter_alt
                        : Icons.filter_alt_outlined),
                    onPressed: () => unawaited(_editFilter())),
                IconButton(
                    tooltip: _selecting ? '取消选择'.tl : '选择漫画'.tl,
                    icon: Icon(_selecting ? Icons.close : Icons.checklist),
                    onPressed: () => setState(() {
                          _selecting = !_selecting;
                          _selected.clear();
                        })),
                if (_selecting) ...[
                  Text('${'已选择'.tl} ${_selected.length}'),
                  IconButton(
                      tooltip: '选择已加载的漫画'.tl,
                      icon: const Icon(Icons.select_all),
                      onPressed: () => setState(() =>
                          _selected.addAll(_groups.map((group) => group.key)))),
                  IconButton(
                      tooltip: '删除所选漫画的图片收藏'.tl,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: _selected.isEmpty
                          ? null
                          : () => unawaited(_removeSelected())),
                ],
              ],
            )),
        if (_loading) const LinearProgressIndicator(),
        if (_failed)
          TextButton.icon(
              onPressed: () => unawaited(
                  _load(replace: _cursor == null, target: _groups.length)),
              icon: const Icon(Icons.refresh),
              label: Text('重试'.tl)),
        Expanded(
            child: _groups.isEmpty && !_loading
                ? Center(child: Text('没有匹配结果'.tl))
                : GridView.builder(
                    controller: _scroll,
                    gridDelegate: SliverGridDelegateWithComics(
                        true, appdata.settings[74]),
                    itemCount: _groups.length,
                    itemBuilder: (context, index) {
                      final group = _groups[index];
                      return _favoriteSelectionTile(
                        _FavoriteGroupTile(
                            group: group,
                            tileBuilder: widget.tileBuilder,
                            onOpen: () => unawaited(_open(group))),
                        selecting: _selecting,
                        selected: _selected.contains(group.key),
                        label: group.title,
                        onToggle: () => setState(() {
                          if (!_selected.remove(group.key)) {
                            _selected.add(group.key);
                          }
                        }),
                      );
                    },
                  )),
      ]);
}

class _FavoriteGroupTile extends StatelessWidget {
  const _FavoriteGroupTile(
      {required this.group, required this.onOpen, this.tileBuilder});
  final ImageFavoriteGroup group;
  final VoidCallback onOpen;
  final Widget Function(BuildContext, ImageFavorite)? tileBuilder;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Material(
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(8),
          color: Theme.of(context).colorScheme.surfaceContainer,
          child: InkWell(
              onTap: onOpen,
              child: Column(children: [
                Expanded(
                    child: SizedBox.expand(
                        child: tileBuilder != null
                            ? tileBuilder!(context, group.representative)
                            : ThumbnailImage(
                                image: _ImageProvider(group.representative)))),
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: SizedBox(
                      width: double.infinity,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(group.title.replaceAll('\n', ''),
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            Text('${group.count} ${'张'.tl}',
                                maxLines: 1,
                                style: Theme.of(context).textTheme.bodySmall),
                            Text(
                                group.latestCollection
                                        ?.toLocal()
                                        .toIso8601String()
                                        .split('T')
                                        .first ??
                                    '收藏时间未知'.tl,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall),
                          ]),
                    )),
              ])),
        ),
      );
}

class _ImageFavoriteFilterDialog extends StatefulWidget {
  const _ImageFavoriteFilterDialog({required this.initial});
  final ImageFavoriteGroupQuery initial;
  @override
  State<_ImageFavoriteFilterDialog> createState() =>
      _ImageFavoriteFilterState();
}

class _ImageFavoriteFilterState extends State<_ImageFavoriteFilterDialog> {
  final _form = GlobalKey<FormState>();
  late final _min =
      TextEditingController(text: widget.initial.minImages?.toString());
  late final _max =
      TextEditingController(text: widget.initial.maxImages?.toString());
  DateTimeRange? _dates;
  @override
  void initState() {
    super.initState();
    if (widget.initial.since != null && widget.initial.until != null) {
      _dates = DateTimeRange(
          start: widget.initial.since!.toLocal(),
          end: widget.initial.until!.toLocal());
    }
  }

  @override
  void dispose() {
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  String? _validate(String? text, {bool maximum = false}) {
    if (text == null || text.trim().isEmpty) return null;
    final value = int.tryParse(text.trim());
    if (value == null || value < 1) return '请输入正整数'.tl;
    final minimum = int.tryParse(_min.text.trim());
    if (maximum && minimum != null && value < minimum) return '范围无效'.tl;
    return null;
  }

  Future<void> _pickDates() async {
    final selected = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1900),
        lastDate: DateTime(2100),
        initialDateRange: _dates);
    if (mounted && selected != null) setState(() => _dates = selected);
  }

  void _apply() {
    if (!_form.currentState!.validate()) return;
    final dates = _dates;
    Navigator.of(context).pop(ImageFavoriteGroupQuery(
      minImages: int.tryParse(_min.text.trim()),
      maxImages: int.tryParse(_max.text.trim()),
      since: dates == null
          ? null
          : DateTime(dates.start.year, dates.start.month, dates.start.day)
              .toUtc(),
      until: dates == null
          ? null
          : DateTime(dates.end.year, dates.end.month, dates.end.day + 1)
              .toUtc()
              .subtract(const Duration(microseconds: 1)),
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('筛选'.tl),
        content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
                child: Form(
              key: _form,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextFormField(
                    controller: _min,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: '最少收藏数量'.tl),
                    validator: _validate),
                TextFormField(
                    controller: _max,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: '最多收藏数量'.tl),
                    validator: (text) => _validate(text, maximum: true)),
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('收藏时间'.tl),
                    subtitle: _dates == null
                        ? null
                        : Text(
                            '${_dates!.start.toIso8601String().split('T').first}'
                            ' - ${_dates!.end.toIso8601String().split('T').first}'),
                    trailing: IconButton(
                        tooltip: '选择日期'.tl,
                        icon: const Icon(Icons.date_range),
                        onPressed: () => unawaited(_pickDates()))),
                if (_dates != null)
                  Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                          tooltip: '清除日期'.tl,
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(() => _dates = null))),
              ]),
            ))),
        actions: [
          TextButton(
              onPressed: () {
                _min.clear();
                _max.clear();
                setState(() => _dates = null);
              },
              child: Text('重置'.tl)),
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text('取消'.tl)),
          TextButton(onPressed: _apply, child: Text('应用'.tl)),
        ],
      );
}

class _FavoriteGroupImagesPage extends StatefulWidget {
  const _FavoriteGroupImagesPage({required this.group, this.tileBuilder});
  final ImageFavoriteGroup group;
  final Widget Function(BuildContext, ImageFavorite)? tileBuilder;
  @override
  State<_FavoriteGroupImagesPage> createState() => _FavoriteGroupImagesState();
}

class _FavoriteGroupImagesState extends State<_FavoriteGroupImagesPage> {
  final _scroll = ScrollController();
  final _images = <ImageFavorite>[];
  int? _cursor;
  bool _loading = false;
  bool _hasMore = true;
  bool _failed = false;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    ImageFavoriteManager.changes.addListener(_refresh);
    _scroll.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    ImageFavoriteManager.changes.removeListener(_refresh);
    _scroll.dispose();
    super.dispose();
  }

  void _refresh() {
    _generation++;
    _loading = false;
    _hasMore = true;
    _cursor = null;
    unawaited(_load(replace: true, target: _images.length));
  }

  void _onScroll() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 800) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool replace = false, int target = 0}) async {
    if (_loading || !_hasMore) return;
    final generation = _generation;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final items = <ImageFavorite>[];
      var cursor = _cursor;
      late ImageFavoritePage page;
      do {
        page = await ImageFavoriteManager.getGroupImages(widget.group.key,
            afterRowId: cursor);
        if (!mounted || generation != _generation) return;
        items.addAll(page.items);
        cursor = page.nextCursor;
      } while (replace && items.length < target && page.hasMore);
      setState(() {
        if (replace) _images.clear();
        final keys = _images.map((image) => image.key).toSet();
        _images.addAll(items.where((image) => keys.add(image.key)));
        _cursor = cursor;
        _hasMore = page.hasMore;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _generation) _onScroll();
      });
    } catch (error, stack) {
      Log.error('ImageFavorites', '${safeNetworkError(error)}\n$stack');
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(widget.group.title,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                  tooltip: '原作品'.tl,
                  icon: const Icon(Icons.open_in_new),
                  onPressed: widget.group.identity == null
                      ? null
                      : () => _openFavoriteComic(
                          context, widget.group.representative))
            ]),
        body: Column(children: [
          if (_loading) const LinearProgressIndicator(),
          if (_failed)
            TextButton.icon(
                onPressed: () => unawaited(
                    _load(replace: _cursor == null, target: _images.length)),
                icon: const Icon(Icons.refresh),
                label: Text('重试'.tl)),
          Expanded(
              child: _images.isEmpty && !_loading
                  ? Center(child: Text('暂无图片收藏'.tl))
                  : GridView.builder(
                      controller: _scroll,
                      gridDelegate: SliverGridDelegateWithComics(
                          true, appdata.settings[74]),
                      itemCount: _images.length,
                      itemBuilder: (context, index) {
                        final image = _images[index];
                        return widget.tileBuilder?.call(context, image) ??
                            FavoriteImageTile(image,
                                onOpen: () => unawaited(Navigator.of(context)
                                    .push<void>(MaterialPageRoute(
                                        builder: (_) => _FavoriteImageViewPage(
                                            image: image)))),
                                onDeleted: _refresh);
                      })),
        ]),
      );
}

void _openFavoriteComic(BuildContext context, ImageFavorite image) {
  final identity = image.identity;
  if (identity == null) return;
  if (identity.sourceKey == 'local-folder') {
    unawaited(Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => LocalBookPage(identity.comicId))));
    return;
  }
  if (ComicSource.find(identity.sourceKey) == null) {
    showToast(message: '图源不可用'.tl);
    return;
  }
  unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) =>
          ComicPage(sourceKey: identity.sourceKey, id: identity.comicId))));
}

class _FavoriteImageViewPage extends StatelessWidget {
  const _FavoriteImageViewPage({required this.image});
  final ImageFavorite image;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('图片'.tl), actions: [
          if (image.identity != null)
            IconButton(
                tooltip: '原作品'.tl,
                icon: const Icon(Icons.open_in_new),
                onPressed: () => _openFavoriteComic(context, image)),
        ]),
        body: PhotoView(
            imageProvider: _ImageProvider(image),
            minScale: PhotoViewComputedScale.contained,
            errorBuilder: (_, __, ___, retry) => Center(
                child: TextButton.icon(
                    onPressed: retry,
                    icon: const Icon(Icons.refresh),
                    label: Text('重试'.tl)))),
      );
}

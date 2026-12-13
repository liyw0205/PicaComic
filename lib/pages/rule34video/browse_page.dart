import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/tools/translations.dart';

import 'video_page.dart';

typedef R34VideoSelection = void Function(BuildContext, R34VideoBrief);

class R34VideoListPage extends StatefulWidget {
  const R34VideoListPage({
    required this.onOpenVideo,
    this.network,
    this.path = Rule34VideoNetwork.latestPath,
    this.keyword,
    this.title = 'Rule34Video',
    this.initialSort = R34Sort.latest,
    super.key,
  });

  final R34VideoSelection onOpenVideo;
  final Rule34VideoNetwork? network;
  final String path;
  final String? keyword;
  final String title;
  final R34Sort initialSort;

  @override
  State<R34VideoListPage> createState() => _R34VideoListPageState();
}

class _R34VideoListPageState extends State<R34VideoListPage> {
  late R34Sort _sort = widget.initialSort;
  late final _defaultNetwork = Rule34VideoNetwork();

  Future<void> _search() async {
    final keyword = await showDialog<String>(
        context: context, builder: (_) => const _SearchDialog());
    if (!mounted ||
        ModalRoute.of(context)?.isActive == false ||
        keyword == null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => R34VideoListPage(
              network: widget.network ?? _defaultNetwork,
              keyword: keyword,
              onOpenVideo: widget.onOpenVideo,
            )));
  }

  void _openList(String path) {
    final (title, sort) = switch (path) {
      Rule34VideoNetwork.popularPath => ('热门', R34Sort.mostViewed),
      Rule34VideoNetwork.topRatedPath => ('最高评分', R34Sort.topRated),
      _ => ('最新', R34Sort.latest),
    };
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => R34VideoListPage(
              network: widget.network ?? _defaultNetwork,
              path: path,
              title: title.tl,
              initialSort: sort,
              onOpenVideo: widget.onOpenVideo,
            )));
  }

  @override
  void didUpdateWidget(covariant R34VideoListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSort != widget.initialSort) {
      _sort = widget.initialSort;
    }
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    final sort = _sort;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.keyword ?? widget.title),
        actions: [
          IconButton(
            tooltip: '搜索'.tl,
            icon: const Icon(Icons.search),
            onPressed: () => unawaited(_search()),
          ),
          IconButton(
            tooltip: '分类'.tl,
            icon: const Icon(Icons.category_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => R34CategoryPage(
                    network: network, onOpenVideo: widget.onOpenVideo))),
          ),
          PopupMenuButton<String>(
            tooltip: '浏览'.tl,
            icon: const Icon(Icons.more_horiz),
            onSelected: _openList,
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: Rule34VideoNetwork.latestPath, child: Text('最新'.tl)),
              PopupMenuItem(
                  value: Rule34VideoNetwork.popularPath, child: Text('热门'.tl)),
              PopupMenuItem(
                  value: Rule34VideoNetwork.topRatedPath,
                  child: Text('最高评分'.tl)),
            ],
          ),
        ],
      ),
      body: R34NetworkScope(
          network: network,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                const Icon(Icons.sort),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<R34Sort>(
                      key: const Key('r34-sort'),
                      value: sort,
                      isExpanded: true,
                      items: [
                        for (final option in R34Sort.values)
                          DropdownMenuItem(
                              value: option, child: Text(option.label.tl)),
                      ],
                      onChanged: (value) {
                        if (value != null && value != _sort) {
                          setState(() => _sort = value);
                        }
                      },
                    ),
                  ),
                ),
              ]),
            ),
            Expanded(
              child: VideoPagedGrid<R34VideoBrief>(
                key: ValueKey((network, widget.path, widget.keyword, sort)),
                load: (page, token) => widget.keyword == null
                    ? network.getList(widget.path, page,
                        sort: sort, cancelToken: token)
                    : network.search(widget.keyword!, page,
                        sort: sort, cancelToken: token),
                identity: (video) => video.id.split('/').first,
                visible: _visibleVideo,
                tile: (context, video) => R34VideoTile(
                    video: video,
                    network: network,
                    onOpen: () => widget.onOpenVideo(context, video)),
              ),
            ),
          ])),
    );
  }
}

class _SearchDialog extends StatefulWidget {
  const _SearchDialog();

  @override
  State<_SearchDialog> createState() => _SearchDialogState();
}

class _SearchDialogState extends State<_SearchDialog> {
  final _controller = TextEditingController();
  bool _submitted = false;

  void _submit() {
    final keyword = _controller.text.trim();
    if (_submitted || keyword.isEmpty) return;
    _submitted = true;
    Navigator.of(context).pop(keyword);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('搜索'.tl),
        content: TextField(
          key: const Key('r34-search-input'),
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text('取消'.tl)),
          FilledButton.icon(
            key: const Key('r34-search-submit'),
            icon: const Icon(Icons.search),
            onPressed: _submit,
            label: Text('搜索'.tl),
          ),
        ],
      );
}

class R34CategoryPage extends StatefulWidget {
  const R34CategoryPage({required this.onOpenVideo, this.network, super.key});

  final R34VideoSelection onOpenVideo;
  final Rule34VideoNetwork? network;

  @override
  State<R34CategoryPage> createState() => _R34CategoryPageState();
}

class _R34CategoryPageState extends State<R34CategoryPage> {
  late final _defaultNetwork = Rule34VideoNetwork();

  @override
  Widget build(BuildContext context) {
    final client = widget.network ?? _defaultNetwork;
    return Scaffold(
      appBar: AppBar(title: Text('分类'.tl)),
      body: R34NetworkScope(
          network: client,
          child: VideoPagedGrid<R34Category>(
            key: ValueKey(client),
            load: (page, token) =>
                client.getCategories(page, cancelToken: token),
            identity: (category) => category.path,
            tile: (context, category) => _MediaTile(
              title: category.name,
              image: category.image,
              subtitle: category.count,
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => R34VideoListPage(
                        network: client,
                        path: category.path,
                        title: category.name,
                        onOpenVideo: widget.onOpenVideo,
                      ))),
            ),
          )),
    );
  }
}

class R34NetworkScope extends StatelessWidget {
  const R34NetworkScope(
      {required this.network, required this.child, super.key});

  final Rule34VideoNetwork network;
  final Widget child;

  Widget _body() => network.isAvailable
      ? child
      : Center(child: Text(Rule34VideoNetwork.unavailableMessage.tl));

  @override
  Widget build(BuildContext context) {
    final changes = network.availabilityChanges;
    return changes == null
        ? _body()
        : ListenableBuilder(listenable: changes, builder: (_, __) => _body());
  }
}

bool _visibleVideo(R34VideoBrief video) =>
    !appdata.appSettings.fullyHideBlockedWorks || isBlocked(video) == null;

class R34SearchResults extends StatefulWidget {
  const R34SearchResults(
      {required this.keyword,
      required this.sort,
      required this.header,
      this.network,
      super.key});

  final String keyword;
  final R34Sort sort;
  final Widget header;
  final Rule34VideoNetwork? network;

  @override
  State<R34SearchResults> createState() => _R34SearchResultsState();
}

class _R34SearchResultsState extends State<R34SearchResults> {
  late final _defaultNetwork = Rule34VideoNetwork();

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    return R34NetworkScope(
      network: network,
      child: VideoPagedGrid<R34VideoBrief>(
        key: ValueKey((widget.keyword, widget.sort, network)),
        header: widget.header,
        load: (page, token) => network.search(widget.keyword, page,
            sort: widget.sort, cancelToken: token),
        identity: (video) => video.id.split('/').first,
        visible: _visibleVideo,
        tile: (context, video) => R34VideoTile(video: video, network: network),
      ),
    );
  }
}

class R34VideoTile extends StatelessWidget {
  const R34VideoTile(
      {required this.video,
      required this.network,
      this.onOpen,
      this.addonMenuOptions,
      super.key});

  final BaseComic video;
  final Rule34VideoNetwork network;
  final VoidCallback? onOpen;
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget build(BuildContext context) {
    final brief = video is R34VideoBrief ? video as R34VideoBrief : null;
    final blocked = isBlocked(video);
    if (blocked != null) {
      return Center(child: Text('${'屏蔽'.tl}: $blocked'));
    }
    return _MediaTile(
      title: video.title,
      image: video.cover,
      subtitle: [
        if (brief != null) brief.duration,
        if (brief?.hd == true) 'HD',
        video.description,
      ].where((text) => text.isNotEmpty).join(' | '),
      onTap: () {
        if (!network.isAvailable) return;
        if (onOpen != null) {
          onOpen!();
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => R34VideoPage(
                  id: video.id, cover: video.cover, network: network)));
        }
      },
      onLongPress: addonMenuOptions?.isNotEmpty == true
          ? () => showDialog<void>(
                context: context,
                builder: (dialogContext) => SimpleDialog(
                  title: Text(video.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  children: [
                    for (final option in addonMenuOptions!)
                      ListTile(
                        leading: Icon(option.icon),
                        title: Text(option.title),
                        onTap: () {
                          Navigator.of(dialogContext).pop();
                          if (network.isAvailable) option.onTap(video.id);
                        },
                      )
                  ],
                ),
              )
          : null,
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile(
      {required this.title,
      required this.image,
      required this.subtitle,
      required this.onTap,
      this.onLongPress});

  final String title;
  final String image;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: image.isEmpty
                  ? ColoredBox(
                      color: Theme.of(context).colorScheme.surfaceContainerHigh,
                      child: const Icon(Icons.video_library_outlined),
                    )
                  : AnimatedImage(
                      width: double.infinity,
                      height: double.infinity,
                      image: CachedImageProvider(image, headers: const {
                        'User-Agent': webUA,
                        'Referer': '${Rule34VideoNetwork.baseUrl}/',
                      }),
                      fit: BoxFit.cover,
                    ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w500)),
          ),
          const SizedBox(height: 4),
          Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      );
}

class VideoPagedGrid<T> extends StatefulWidget {
  const VideoPagedGrid(
      {required this.load,
      required this.identity,
      required this.tile,
      this.visible,
      this.header,
      super.key});

  final Future<Res<List<T>>> Function(int, CancelToken) load;
  final String Function(T) identity;
  final Widget Function(BuildContext, T) tile;
  final bool Function(T)? visible;
  final Widget? header;

  @override
  State<VideoPagedGrid<T>> createState() => _R34PagedGridState<T>();
}

class _R34PagedGridState<T> extends State<VideoPagedGrid<T>> {
  final _scroll = ScrollController();
  List<T>? _items;
  String? _error;
  int _page = 0;
  int _failedPage = 1;
  bool _loading = false;
  bool _end = false;
  int _generation = 0;
  CancelToken? _token;
  ModalRoute<dynamic>? _route;
  bool _popped = false;

  bool _accepts(int generation) =>
      mounted && !_popped && generation == _generation;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadNearEnd);
    unawaited(_load(1));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    _route = route;
    if (route != null) {
      unawaited(route.popped.then<void>((_) {
        if (mounted && identical(route, _route)) {
          _popped = true;
          _cancel();
        }
      }));
    }
  }

  void _cancel() {
    _generation++;
    _token?.cancel('Video browser closed or refreshed');
    _token = null;
    _loading = false;
  }

  @override
  void dispose() {
    _cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _loadNearEnd() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 300 &&
        _items != null &&
        _error == null &&
        !_end) {
      unawaited(_load(_page + 1));
    }
  }

  Future<void> _refresh() {
    _cancel();
    return _load(1);
  }

  Future<void> _load(int page) async {
    if (_loading || _popped) return;
    final generation = _generation;
    final token = CancelToken();
    _token = token;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.load(page, token);
      if (!_accepts(generation)) return;
      if (result.error) {
        _error = result.errorMessage ?? 'Network Error';
        _failedPage = page;
      } else {
        final items = page == 1 ? <T>[] : List<T>.of(_items ?? []);
        final seen = items.map(widget.identity).toSet();
        for (final item in result.data) {
          if (seen.add(widget.identity(item))) items.add(item);
        }
        _items = items;
        _page = page;
        _end = result.data.isEmpty ||
            (result.subData is int && page >= (result.subData as int));
      }
    } catch (error) {
      if (!_accepts(generation)) return;
      _error = 'Network request failed: ${error.runtimeType}';
      _failedPage = page;
    } finally {
      if (_accepts(generation)) {
        if (identical(_token, token)) _token = null;
        setState(() => _loading = false);
      }
    }
  }

  Widget _footer() => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          if (_error != null) ...[
            if (_error!.contains('CloudflareException:'))
              NetworkError(
                  message: _error!,
                  withAppbar: false,
                  retry: () => unawaited(_load(_failedPage)))
            else
              Text(_error!, textAlign: TextAlign.center),
            if (!_error!.contains('CloudflareException:'))
              TextButton.icon(
                key: const Key('r34-retry'),
                icon: const Icon(Icons.refresh),
                label: Text('重试'.tl),
                onPressed:
                    _loading ? null : () => unawaited(_load(_failedPage)),
              ),
          ] else if (_loading)
            const CircularProgressIndicator()
          else if (!_end)
            TextButton.icon(
              key: const Key('r34-load-more'),
              icon: const Icon(Icons.expand_more),
              label: Text('加载更多'.tl),
              onPressed: () => unawaited(_load(_page + 1)),
            )
          else if (_items?.isEmpty == true)
            Text('空'.tl),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    if (_items == null && widget.header == null) {
      return Center(
          child: _loading ? const CircularProgressIndicator() : _footer());
    }
    return LayoutBuilder(builder: (context, constraints) {
      final items = (_items ?? [])
          .where((item) => widget.visible?.call(item) ?? true)
          .toList();
      final columns = (constraints.maxWidth / 260).floor().clamp(1, 5);
      final tileWidth =
          (constraints.maxWidth - 32 - (columns - 1) * 16) / columns;
      final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final tileHeight = tileWidth * 9 / 16 + 16 + 68 * textScale;
      return RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (widget.header != null) widget.header!,
            SliverToBoxAdapter(
              child: Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  key: const Key('r34-refresh'),
                  tooltip: '刷新'.tl,
                  icon: const Icon(Icons.refresh),
                  onPressed: () => unawaited(_refresh()),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisExtent: tileHeight,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 12,
                ),
                itemCount: items.length,
                itemBuilder: (context, index) =>
                    widget.tile(context, items[index]),
              ),
            ),
            SliverToBoxAdapter(child: _footer()),
          ],
        ),
      );
    });
  }
}

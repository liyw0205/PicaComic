import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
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
  late String _path = widget.path;
  late R34Sort _sort = widget.initialSort;
  late final _defaultNetwork = Rule34VideoNetwork();

  void _openList(String path) {
    final sort = switch (path) {
      Rule34VideoNetwork.popularPath => R34Sort.mostViewed,
      Rule34VideoNetwork.topRatedPath => R34Sort.topRated,
      _ => R34Sort.latest,
    };
    if (path == _path && sort == _sort) return;
    setState(() {
      _path = path;
      _sort = sort;
    });
  }

  @override
  void didUpdateWidget(covariant R34VideoListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _path = widget.path;
    if (oldWidget.initialSort != widget.initialSort) {
      _sort = widget.initialSort;
    }
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    return VideoBrowseShell<R34VideoBrief>(
      header: const SliverToBoxAdapter(child: SizedBox.shrink()),
      onOpenVideo: widget.onOpenVideo,
      adapter: _R34BrowseAdapter(
        network: network,
        path: _path,
        sort: _sort,
        keyword: widget.keyword,
        canPop: ModalRoute.of(context)?.canPop == true,
        onSelectPath: _openList,
        onSelectSort: (value) {
          if (value != _sort) setState(() => _sort = value);
        },
      ),
    );
  }
}

class _R34BrowseAdapter extends VideoBrowseAdapter<R34VideoBrief> {
  _R34BrowseAdapter({
    required this.network,
    required this.path,
    required this.sort,
    required this.keyword,
    required this.canPop,
    required this.onSelectPath,
    required this.onSelectSort,
  });

  final Rule34VideoNetwork network;
  final String path;
  final R34Sort sort;
  final String? keyword;
  final bool canPop;
  final ValueChanged<String> onSelectPath;
  final ValueChanged<R34Sort> onSelectSort;

  @override
  String get sourceLabel => 'Rule34Video';
  @override
  String get refreshTag => 'Rule34Video';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => Rule34VideoNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders =>
      {'Referer': '${Rule34VideoNetwork.baseUrl}/'};
  @override
  Key? gridKey(void Function() setState) =>
      ValueKey((network, path, keyword, sort));
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Widget? toolbarLeading(void Function() setState) => keyword == null
      ? SourceQuickSelectBar<String>(
          key: const Key('r34-navigation-menu'),
          options: {
            Rule34VideoNetwork.latestPath: '最新'.tl,
            Rule34VideoNetwork.popularPath: '热门'.tl,
            Rule34VideoNetwork.topRatedPath: '最高评分'.tl,
          },
          selected: path,
          maxInline: 3,
          onSelected: onSelectPath,
          padding: EdgeInsets.zero,
          trailing: VideoSourceFilterButton<R34Sort>(
              key: const Key('r34-sort'),
              label: '排序'.tl,
              icon: Icons.sort,
              value: sort,
              options: {
                for (final option in R34Sort.values) option: option.label.tl
              },
              onSelected: onSelectSort),
        )
      : (canPop
          ? const Align(alignment: Alignment.centerLeft, child: BackButton())
          : null);
  @override
  Widget? toolbarActions(void Function() setState) => null;
  @override
  Future<Res<List<R34VideoBrief>>> load(int page, CancelToken token) =>
      keyword == null
          ? network.getList(path, page, sort: sort, cancelToken: token)
          : network.search(keyword!, page, sort: sort, cancelToken: token);
  @override
  bool visible(R34VideoBrief item) => _visibleVideo(item);
  @override
  String identity(R34VideoBrief item) => item.id.split('/').first;
  @override
  String? durationLabel(R34VideoBrief item) => item.duration;
  @override
  String subtitle(R34VideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(
          R34VideoBrief item,
          BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      R34VideoTile(video: item, network: network, onOpen: onOpen);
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
    final header = SliverToBoxAdapter(child: VideoSourceHeader(title: '分类'.tl));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: R34NetworkScope(
            network: client,
            header: header,
            child: VideoPagedGrid<R34Category>(
              key: ValueKey(client),
              header: header,
              compactTiles: true,
              load: (page, token) =>
                  client.getCategories(page, cancelToken: token),
              identity: (category) => category.path,
              tile: (context, category) => VideoSourceTagChip(
                label: category.name,
                tooltip: category.count,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => R34VideoListPage(
                          network: client,
                          path: category.path,
                          title: category.name,
                          onOpenVideo: widget.onOpenVideo,
                        ))),
              ),
            )),
      ),
    );
  }
}

class R34NetworkScope extends StatelessWidget {
  const R34NetworkScope(
      {required this.network, required this.child, this.header, super.key});

  final Rule34VideoNetwork network;
  final Widget child;
  final Widget? header;

  Widget _body() {
    if (network.isAvailable) return child;
    final message =
        Center(child: Text(Rule34VideoNetwork.unavailableMessage.tl));
    return header == null
        ? message
        : CustomScrollView(slivers: [
            header!,
            SliverFillRemaining(hasScrollBody: false, child: message),
          ]);
  }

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
    return VideoBrowseShell<R34VideoBrief>(
      asScaffold: false,
      header: widget.header,
      onOpenVideo: (context, video) =>
          openR34VideoDetail(context, video, network: network),
      adapter: _R34SearchAdapter(
          network: network, keyword: widget.keyword, sort: widget.sort),
    );
  }
}

class _R34SearchAdapter extends VideoBrowseAdapter<R34VideoBrief> {
  _R34SearchAdapter(
      {required this.network, required this.keyword, required this.sort});

  final Rule34VideoNetwork network;
  final String keyword;
  final R34Sort sort;

  @override
  String get sourceLabel => 'Rule34Video';
  @override
  String get refreshTag => 'Rule34Video';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => Rule34VideoNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders =>
      {'Referer': '${Rule34VideoNetwork.baseUrl}/'};
  @override
  Key? gridKey(void Function() setState) => ValueKey((keyword, sort, network));
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Future<Res<List<R34VideoBrief>>> load(int page, CancelToken token) =>
      network.search(keyword, page, sort: sort, cancelToken: token);
  @override
  bool visible(R34VideoBrief item) => _visibleVideo(item);
  @override
  String identity(R34VideoBrief item) => item.id.split('/').first;
  @override
  String? durationLabel(R34VideoBrief item) => item.duration;
  @override
  String subtitle(R34VideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(
          R34VideoBrief item,
          BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      R34VideoTile(video: item, network: network, onOpen: onOpen);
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
    return VideoLandscapeCard(
      title: video.title,
      coverUrl: video.cover,
      headers: {
        'Referer': '${Rule34VideoNetwork.baseUrl}/',
        'User-Agent': webUA
      },
      durationLabel: brief?.duration,
      badgeOnCover: brief?.hd == true ? 'HD' : null,
      subtitle:
          video.description.isNotEmpty ? video.description : 'Rule34Video',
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
                    ]),
              )
          : null,
    );
  }
}

class VideoPagedGrid<T> extends StatefulWidget {
  const VideoPagedGrid(
      {required this.load,
      required this.identity,
      required this.tile,
      this.visible,
      this.header,
      this.toolbarLeading,
      this.toolbarActions,
      this.compactTiles = false,
      this.refreshTag,
      this.beforeRefresh,
      this.sectionBar,
      this.loadMoreKey,
      this.retryKey,
      this.emptyText,
      this.errorBuilder,
      super.key});

  final Future<Res<List<T>>> Function(int, CancelToken) load;
  final String Function(T) identity;
  final Widget Function(BuildContext, T) tile;
  final bool Function(T)? visible;
  final Widget? header;
  final Widget? toolbarLeading;
  final Widget? toolbarActions;

  /// Tag/category pages use a compact grid of small chips instead of the
  /// 16:9 video card layout.
  final bool compactTiles;

  /// Optional SimpleController tag so a host page's refresh button can
  /// trigger a pull-to-refresh of this grid.
  final String? refreshTag;

  /// Called just before an explicit refresh (pull-to-refresh or the host
  /// page's refresh button) so sources with a read cache can bypass it.
  final VoidCallback? beforeRefresh;

  /// Optional full-width in-source section tab strip rendered above the
  /// filter toolbar (e.g. underline tabs for 最近更新 / 热门 / 新片).
  final Widget? sectionBar;

  /// Key for the "load more" button so each source keeps its own test/automation
  /// key (defaults to the Rule34Video key for backward compatibility).
  final Key? loadMoreKey;

  /// Key for the footer retry button (defaults to the Rule34Video key).
  final Key? retryKey;

  /// Text shown when the source returns no items at all.
  final String? emptyText;

  /// Optional footer replacement for load failures, so a source can render its
  /// own error surface (e.g. MissAV's login hint next to the retry action).
  final Widget Function(
      BuildContext context, String message, VoidCallback retry)? errorBuilder;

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
  SimpleController? _simpleRefresh;

  @override
  void dispose() {
    _simpleRefresh?.dispose();
    _simpleRefresh = null;
    _cancel();
    _scroll.dispose();
    super.dispose();
  }

  bool _accepts(int generation) =>
      mounted && !_popped && generation == _generation;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadNearEnd);
    if (widget.refreshTag != null) {
      _simpleRefresh = StateController.putSimpleController(
          () {}, widget.refreshTag, refresh: () {
        unawaited(_refresh());
      });
    }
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
    widget.beforeRefresh?.call();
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
      _error = sourceFailureMessage(error, 'Network request failed');
      _failedPage = page;
    } finally {
      if (_accepts(generation)) {
        if (identical(_token, token)) _token = null;
        setState(() => _loading = false);
      }
    }
  }

  Widget _footer(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          if (_error != null) ...[
            if (widget.errorBuilder != null)
              widget.errorBuilder!(
                  context, _error!, () => unawaited(_load(_failedPage)))
            else if (_error!.contains('CloudflareException:'))
              NetworkError(
                  message: _error!,
                  withAppbar: false,
                  retry: () => unawaited(_load(_failedPage)))
            else
              InlineError(_error!, textAlign: TextAlign.center),
            if (widget.errorBuilder == null &&
                !_error!.contains('CloudflareException:'))
              TextButton.icon(
                key: widget.retryKey ?? const Key('r34-retry'),
                icon: const Icon(Icons.refresh),
                label: Text('重试'.tl),
                onPressed:
                    _loading ? null : () => unawaited(_load(_failedPage)),
              ),
          ] else if (_loading)
            const CircularProgressIndicator()
          else if (!_end)
            TextButton.icon(
              key: widget.loadMoreKey ?? const Key('r34-load-more'),
              icon: const Icon(Icons.expand_more),
              label: Text('加载更多'.tl),
              onPressed: () => unawaited(_load(_page + 1)),
            )
          else if (_items?.isEmpty == true)
            Text(widget.emptyText ?? '空'.tl),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    if (_items == null && widget.header == null) {
      return Center(
          child:
              _loading ? const CircularProgressIndicator() : _footer(context));
    }
    return LayoutBuilder(builder: (context, constraints) {
      final items = (_items ?? [])
          .where((item) => widget.visible?.call(item) ?? true)
          .toList();
      final columns = videoListColumns();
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
            if (widget.sectionBar != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                  child: widget.sectionBar!,
                ),
              ),
            if (widget.toolbarLeading != null || widget.toolbarActions != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(children: [
                    if (widget.toolbarLeading != null)
                      Expanded(child: widget.toolbarLeading!),
                    if (widget.toolbarActions != null)
                      Expanded(child: widget.toolbarActions!),
                  ]),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid(
                gridDelegate: widget.compactTiles
                    ? SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 220,
                        mainAxisExtent: 48 * textScale,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                      )
                    : SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisExtent: tileHeight,
                        crossAxisSpacing: 16,
                        mainAxisSpacing: 12,
                      ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => widget.tile(context, items[index]),
                  childCount: items.length,
                  addAutomaticKeepAlives: false,
                ),
              ),
            ),
            SliverToBoxAdapter(child: _footer(context)),
          ],
        ),
      );
    });
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/jm_network/jm_image.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/picacg_network/models.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/pages/hanime/video_page.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/pages/jable/video_page.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/pages/iwara/video_page.dart';
import 'package:pica_comic/tools/time.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/log.dart';
import '../base.dart';
import '../foundation/app.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/components/components.dart';
import 'local_library_page.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({Key? key, this.browsing = false}) : super(key: key);

  final bool browsing;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

// The sidebar identifies duplicate routes by widget type.
class BrowsingHistoryPage extends HistoryPage {
  const BrowsingHistoryPage({super.key}) : super(browsing: true);
}

enum _HistoryKind { all, comic, video }

class _HistoryPageState extends State<HistoryPage> {
  static const _pageSize = 60;
  final comics = <History>[];
  final _scrollController = ScrollController();
  final _searchFocus = FocusNode();
  bool _hasMore = true;
  int _totalCount = 0;
  bool searchMode = false;
  String keyword = "";
  _HistoryKind _kind = _HistoryKind.all;
  bool _loadingPage = false;
  Timer? _searchDebounce;

  void _cancelSearchDebounce() {
    _searchDebounce?.cancel();
    _searchDebounce = null;
  }

  @override
  void initState() {
    super.initState();
    _reload();
    _scrollController.addListener(_onScroll);
  }

  void _reload() {
    _cancelSearchDebounce();
    comics.clear();
    _hasMore = true;
    _loadingPage = false;
    if (!searchMode) {
      _totalCount = HistoryManager()
          .count(browsing: widget.browsing, video: _kindVideoFilter);
    }
    _loadPage();
  }

  void _loadPage() {
    final page = HistoryManager().getPage(
      limit: _pageSize,
      after: comics.isEmpty ? null : comics.last,
      keyword: searchMode ? keyword : '',
      browsing: widget.browsing,
      video: _kindVideoFilter,
    );
    comics.addAll(page);
    _hasMore = page.length == _pageSize;
  }

  void _onScroll() {
    if (!mounted || _searchDebounce != null || !_hasMore || _loadingPage) {
      return;
    }
    if (_scrollController.position.extentAfter >= 800) return;
    _loadingPage = true;
    setState(_loadPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadingPage = false;
    });
  }

  bool? get _kindVideoFilter => switch (_kind) {
        _HistoryKind.all => null,
        _HistoryKind.comic => false,
        _HistoryKind.video => true,
      };

  @override
  void dispose() {
    _cancelSearchDebounce();
    _scrollController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _confirmRemoval([History? history]) {
    final manager = HistoryManager();
    return showDialog<void>(
      context: context,
      builder: (_) => _HistoryRemovalDialog(
        clearAll: history == null,
        browsing: widget.browsing,
        onRemove: () async {
          if (widget.browsing) {
            if (history == null) {
              await manager.clearBrowsingHistory();
            } else {
              await manager.removeBrowsingHistory(history);
            }
          } else if (history == null) {
            await manager.clearHistory();
          } else {
            await manager.remove(history.target);
          }
          if (mounted) setState(_reload);
        },
      ),
    );
  }

  Widget buildTitle() {
    if (searchMode) {
      return TextField(
        focusNode: _searchFocus,
        decoration:
            InputDecoration(border: InputBorder.none, hintText: "搜索".tl),
        onChanged: (s) {
          keyword = s.toLowerCase();
          _cancelSearchDebounce();
          _searchDebounce = Timer(const Duration(milliseconds: 180), () {
            _searchDebounce = null;
            if (mounted) setState(_reload);
          });
        },
      );
    } else {
      return Text("${(widget.browsing ? "浏览记录" : "历史记录").tl}($_totalCount)");
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SmoothCustomScrollView(
        controller: _scrollController,
        slivers: [
          SliverAppbar(
            title: buildTitle(),
            actions: [
              if (_kind == _HistoryKind.all)
                Tooltip(
                  message: "清除".tl,
                  child: IconButton(
                    icon: const Icon(Icons.delete_forever),
                    onPressed: () => unawaited(_confirmRemoval()),
                  ),
                ),
              Tooltip(
                message: "搜索".tl,
                child: IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: () {
                    setState(() {
                      _cancelSearchDebounce();
                      searchMode = !searchMode;
                      if (!searchMode) {
                        keyword = "";
                      }
                      _reload();
                    });
                    if (searchMode) _searchFocus.requestFocus();
                  },
                ),
              )
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: SegmentedButton<_HistoryKind>(
                key: const Key('history-kind-filter'),
                segments: [
                  ButtonSegment(value: _HistoryKind.all, label: Text("全部".tl)),
                  ButtonSegment(
                      value: _HistoryKind.comic, label: Text("漫画".tl)),
                  ButtonSegment(
                      value: _HistoryKind.video, label: Text("视频".tl)),
                ],
                selected: {_kind},
                showSelectedIcon: false,
                expandedInsets: EdgeInsets.zero,
                onSelectionChanged: (selection) {
                  final next = selection.single;
                  if (next == _kind) return;
                  setState(() {
                    _kind = next;
                    _reload();
                  });
                },
              ),
            ),
          ),
          if (comics.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Center(child: Text("暂无记录".tl)),
              ),
            )
          else
            buildComics(comics),
          SliverPadding(
            padding:
                EdgeInsets.only(top: MediaQuery.of(context).padding.bottom),
          )
        ],
      ),
    );
  }

  Map<String, String> _headersFor(History history) {
    return {
      if (sourceIdMatches(history.type.value, hanimeKey)) ...hanimeImageHeaders,
      if (sourceIdMatches(history.type.value, rule34videoKey)) ...{
        'User-Agent': webUA,
        'Referer': 'https://rule34video.com/',
      },
      if (sourceIdMatches(history.type.value, missavKey)) ...{
        'User-Agent':
            ComicSource.find(missavKey)?.data['userAgent'] as String? ?? webUA,
        'Referer': '${MissAvVideoUrl.baseUrl}/',
      },
      if (sourceIdMatches(history.type.value, jableKey))
        'Referer': 'https://jable.tv/',
      if (sourceIdMatches(history.type.value, iwaraKey))
        'Referer': 'https://iwara.tv/',
      if (history.type == HistoryType.ehentai) "cookie": EhNetwork().cookiesStr,
      if (history.type == HistoryType.ehentai ||
          history.type == HistoryType.hitomi)
        "User-Agent": webUA,
      if (history.type == HistoryType.hitomi) "Referer": "https://hitomi.la/"
    };
  }

  Widget buildComics(List<History> comics_) {
    return SliverGrid(
      gridDelegate: SliverGridDelegateWithItemHeight(
        itemCount: comics_.length,
        heightForIndex: (index, _) =>
            sourceKeyForId(comics_[index].type.value) != null ? 102 : 164,
      ),
      delegate:
          SliverChildBuilderDelegate(childCount: comics_.length, (context, i) {
        final history = comics_[i];
        final videoKey = sourceKeyForId(history.type.value);
        if (videoKey != null) {
          return VideoLandscapeListRow(
            key: widget.browsing
                ? ValueKey((history.type.value, history.target))
                : Key(history.target),
            title: history.title,
            coverUrl: history.cover,
            sourceKey: videoKey,
            headers: _headersFor(history),
            subtitle: history.subtitle,
            badge: history.type.name,
            trailingText: timeToString(history.time),
            onLongPress: () => unawaited(_confirmRemoval(history)),
            onTap: () => unawaited(_openComic(history)),
          );
        }
        final comic = ComicItemBrief(
          history.title,
          history.subtitle,
          0,
          history.cover.isNotEmpty
              ? history.cover
              : getJmCoverUrl(history.target),
          history.target,
          [],
        );
        return NormalComicTile(
          key: widget.browsing
              ? ValueKey((history.type.value, history.target))
              : Key(history.target),
          sourceKey: history.type.comicSource?.key,
          onLongTap: () => unawaited(_confirmRemoval(history)),
          description_: timeToString(history.time),
          coverPath: comic.path,
          name: comic.title,
          subTitle_: comic.author,
          badgeName: history.type.name,
          headers: _headersFor(history),
          onTap: () => unawaited(_openComic(history)),
        );
      }),
    );
  }

  Future<void> _openComic(History history) async {
    await toComicPageWithHistory(context, history);
    if (mounted) setState(_reload);
  }
}

class _HistoryRemovalDialog extends StatefulWidget {
  const _HistoryRemovalDialog({
    required this.clearAll,
    required this.onRemove,
    this.browsing = false,
  });

  final bool clearAll;
  final bool browsing;
  final Future<void> Function() onRemove;

  @override
  State<_HistoryRemovalDialog> createState() => _HistoryRemovalDialogState();
}

class _HistoryRemovalDialogState extends State<_HistoryRemovalDialog> {
  bool _removing = false;
  bool _failed = false;

  Future<void> _remove() async {
    if (_removing) return;
    setState(() {
      _removing = true;
      _failed = false;
    });
    try {
      await widget.onRemove();
      if (!mounted) return;
      final route = ModalRoute.of(context)!;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else if (route.isActive) {
        navigator.removeRoute(route);
      }
    } catch (error, stack) {
      Log.error('History',
          'Failed to delete history: ${safeNetworkError(error)}\n$stack');
      if (!mounted) return;
      setState(() {
        _removing = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_removing,
      child: AlertDialog(
        title: Text(widget.clearAll ? "清除记录".tl : "删除".tl),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text((widget.browsing
                    ? (widget.clearAll ? "要清除浏览记录吗?" : "要删除这条浏览记录吗")
                    : (widget.clearAll ? "要清除历史记录吗?" : "要删除这条历史记录吗"))
                .tl),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text("操作失败".tl,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _removing ? null : () => Navigator.of(context).pop(),
            child: Text("取消".tl),
          ),
          TextButton(
            onPressed: _removing ? null : () => unawaited(_remove()),
            child: _removing
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.clearAll ? "清除".tl : "删除".tl),
          ),
        ],
      ),
    );
  }
}

Future<void> toComicPageWithHistory(
    BuildContext context, History history) async {
  if (history.type == HistoryType.localFolder) {
    await context.to<void>(() => LocalBookPage(history.target));
    return;
  }
  if (sourceIdMatches(history.type.value, rule34videoKey)) {
    final id = r34HistoryVideoId(history.target);
    if (id == null) return;
    final local = await findR34DownloadedVideo(id);
    if (!context.mounted) return;
    final enabled = ComicSource.find(rule34videoKey) != null;
    if (!enabled && local == null) {
      showToast(message: 'Comic Source Not Found');
      return;
    }
    await context.to<void>(() => R34VideoPage(
        id: id,
        downloaded: local,
        allowNetwork: enabled,
        cover: history.cover));
    return;
  }
  if (sourceIdMatches(history.type.value, missavKey)) {
    final id = missAvHistoryVideoId(history.target);
    if (id == null) return;
    if (ComicSource.find(missavKey) == null) {
      showToast(message: 'Comic Source Not Found');
      return;
    }
    await context.to<void>(() => MissAvVideoPage(id: id, cover: history.cover));
    return;
  }
  if (sourceIdMatches(history.type.value, jableKey)) {
    final id = jableHistoryId(history.target);
    if (id == null) return;
    if (ComicSource.find(jableKey) == null) {
      showToast(message: 'Comic Source Not Found');
      return;
    }
    await context.to<void>(() => JableVideoPage(id: id, cover: history.cover));
    return;
  }
  if (sourceIdMatches(history.type.value, iwaraKey)) {
    final id = iwaraHistoryId(history.target);
    if (id == null) return;
    if (ComicSource.find(iwaraKey) == null) {
      showToast(message: 'Comic Source Not Found');
      return;
    }
    await context.to<void>(() => IwaraVideoPage(id: id, cover: history.cover));
    return;
  }
  if (sourceIdMatches(history.type.value, hanimeKey)) {
    final id = hanimeHistoryId(history.target);
    if (id == null) return;
    if (ComicSource.find(hanimeKey) == null) {
      showToast(message: 'Comic Source Not Found');
      return;
    }
    await context.to<void>(() => HanimeVideoPage(id: id, cover: history.cover));
    return;
  }
  var source = history.type.comicSource;
  if (source == null) {
    showToast(message: "Comic Source Not Found");
    return;
  }
  await context.to<void>(
    () => ComicPage(
      sourceKey: source.key,
      id: history.target,
      cover: history.cover,
    ),
  );
}

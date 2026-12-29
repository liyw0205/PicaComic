import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Source-specific data and callbacks for [VideoDetailShellPage].
///
/// The shell owns loading/error/empty states, generation-based cancellation,
/// refresh, cover/tags/actions/recommendation layout and download bookkeeping.
/// Parsers, network classes, player routes and favorite storage stay untouched.
abstract class VideoDetailAdapter<T extends HistoryMixin, TRelated extends Object> {
  String get sourceName;
  String get sourceKey;
  String get downloadIdPrefix;
  String get appBarTitle;

  Map<String, String> get imageHeaders;
  Future<Res<T>> load(String id, CancelToken token);
  String idOf(T data);
  String titleOf(T data);
  String? coverOf(T data, String? fallbackCover);
  String? subTitleOf(T data);
  String urlOf(T data);
  String? introductionOf(T data) => null;
  Map<String, List<String>>? tagsOf(T data) => const {};
  List<TRelated> relatedOf(T data) => const [];
  bool hasPlayableSources(T data);

  String relatedSectionTitle();
  Widget buildRelatedTile(TRelated item);
  Widget? recommendationBuilder(T data, BuildContext context) => null;

  /// Called before an explicit user refresh (pull-to-refresh / refresh button)
  /// so sources with a read cache can bypass it. Initial load and error retry
  /// do not call this.
  void onRefresh() {}

  void onTagTap(T data, String value, String key);
  void openFavoritePanel(
      BuildContext context, T data, void Function(bool) updateFavorite);
  bool isDownloaded(String downloadId);
  bool isDownloading(String downloadId);
  bool enqueueDownload(T data);
  FavoriteItem toFavoriteItem(T data);

  Future<void> openPlayer(BuildContext context, T data);
  String get logName;
}

/// Shared detail page shell for Jable and Iwara video pages.
class VideoDetailShellPage<T extends HistoryMixin, TRelated extends Object>
    extends StatefulWidget {
  const VideoDetailShellPage({
    required this.id,
    this.cover,
    required this.adapter,
    super.key,
  });

  final String id;
  final String? cover;
  final VideoDetailAdapter<T, TRelated> adapter;

  @override
  State<VideoDetailShellPage<T, TRelated>> createState() =>
      _VideoDetailShellPageState<T, TRelated>();
}

class _VideoDetailShellPageState<T extends HistoryMixin, TRelated extends Object>
    extends State<VideoDetailShellPage<T, TRelated>> {
  final _tag = 'detail ${Object().hashCode}';
  CancelToken? _request;
  T? _video;
  String? _error;
  bool _loading = true;
  bool _opening = false;
  int _generation = 0;
  bool _current(int run) => mounted && run == _generation;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final run = ++_generation;
    _request?.cancel();
    final token = _request = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await widget.adapter.load(widget.id, token);
    if (!_current(run)) return;
    setState(() {
      _loading = false;
      if (result.error) {
        _error = result.errorMessage;
      } else {
        _video = result.data;
      }
    });
    if (!result.error && HistoryManager().isOpen) {
      try {
        await HistoryManager().addBrowsingHistory(
            History.fromModel(model: result.data, ep: 0, page: 0));
      } catch (error) {
        Log.warning(widget.adapter.logName,
            'History write failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _refresh() async {
    widget.adapter.onRefresh();
    await _load();
  }

  Future<void> _play() async {
    final video = _video;
    if (_opening || video == null || !widget.adapter.hasPlayableSources(video)) {
      return;
    }
    setState(() => _opening = true);
    try {
      await widget.adapter.openPlayer(context, video);
    } catch (error) {
      Log.warning(widget.adapter.logName,
          'Player open failed: ${error.runtimeType}');
      if (mounted) {
        showToast(message: sourceFailureMessage(error, '播放器打开失败，请重试'));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _download(T video) {
    final manager = DownloadManager();
    final downloadId =
        '${widget.adapter.downloadIdPrefix}-${widget.adapter.idOf(video)}';
    if (manager.isExists(downloadId) || widget.adapter.isDownloaded(downloadId)) {
      showToast(message: '已下载');
      return;
    }
    if (manager.downloading.any((item) => item.id == downloadId) ||
        widget.adapter.isDownloading(downloadId)) {
      showToast(message: '下载中');
      return;
    }
    if (widget.adapter.enqueueDownload(video)) {
      showToast(message: '已加入下载队列');
    }
  }

  void _updateFavorite(T video, bool value) {
    final logic = StateController.findOrNull<ComicPageLogic<T>>(tag: _tag);
    if (logic == null || logic.favorite == value) return;
    logic.favorite = value;
    logic.update();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return CloudflareScopeMarker.sources(
      {widget.adapter.sourceKey},
      child: video == null
          ? Scaffold(
              appBar: AppBar(title: Text(widget.adapter.appBarTitle)),
              body: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : NetworkError(
                      message: _error == null
                          ? '视频不可用'
                          : sourceFailureMessage(null, _error),
                      withAppbar: false,
                      retry: () => unawaited(_load())),
            )
          : _VideoDetailBody<T, TRelated>(
              detailPageTag: _tag,
              adapter: widget.adapter,
              video: video,
              fallbackCover: widget.cover,
              detailTag: _tag,
              opening: _opening,
              onPlay: _play,
              onRefresh: _refresh,
              onDownload: _download,
              onFavoritePanel: (context, item) =>
                  widget.adapter.openFavoritePanel(
                      context, item, (value) => _updateFavorite(item, value)),
            ),
    );
  }

  @override
  void dispose() {
    ++_generation;
    _request?.cancel();
    super.dispose();
  }
}

class _VideoDetailBody<T extends HistoryMixin, TRelated extends Object>
    extends BaseComicPage<T> {
  const _VideoDetailBody({
    required this.adapter,
    required this.video,
    required this.fallbackCover,
    required this.detailTag,
    required this.opening,
    required this.onPlay,
    required this.onRefresh,
    required this.onDownload,
    required this.onFavoritePanel,
    required this.detailPageTag,
  });

  final String detailPageTag;

  @override
  String get tag => detailPageTag;

  final VideoDetailAdapter<T, TRelated> adapter;
  final T video;
  final String? fallbackCover;
  final String detailTag;
  final bool opening;
  final Future<void> Function() onPlay;
  final Future<void> Function() onRefresh;
  final void Function(T) onDownload;
  final void Function(BuildContext, T) onFavoritePanel;

  @override
  String get title => adapter.titleOf(video);
  @override
  bool get videoDetailLayout => true;
  @override
  String get id => adapter.idOf(video);
  @override
  String get sourceKey => adapter.sourceKey;
  @override
  String get source => adapter.sourceName;
  @override
  String get downloadedId =>
      '${adapter.downloadIdPrefix}-${adapter.idOf(video)}';
  @override
  String get url => adapter.urlOf(video);
  @override
  String? get cover => adapter.coverOf(video, fallbackCover);
  @override
  String? get subTitle => adapter.subTitleOf(video);
  @override
  int? get pages => null;
  @override
  Map<String, String> get headers => adapter.imageHeaders;
  @override
  Map<String, List<String>>? get tags => adapter.tagsOf(video);
  @override
  String? get introduction => adapter.introductionOf(video);
  @override
  Card? get uploaderInfo => null;
  @override
  EpsData? get eps => null;
  @override
  ThumbnailsData? get thumbnailsCreator => null;
  @override
  Future<Res<T>> loadData() async => Res(video);
  @override
  bool? get favoriteOnPlatformInitial => false;

  @override
  Future<bool> loadFavorite(T data) async {
    final local = (await LocalFavoritesManager()
            .find(adapter.idOf(data), FavoriteType(sourceIdForKey(adapter.sourceKey))))
        .isNotEmpty;
    return local;
  }

  @override
  FavoriteItem toLocalFavoriteItem() => adapter.toFavoriteItem(video);

  @override
  Widget? recommendationBuilder(T data) {
    final related = adapter.relatedOf(data);
    if (related.isEmpty) return null;
    final custom = adapter.recommendationBuilder(data, context);
    if (custom != null) return custom;
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(adapter.relatedSectionTitle(),
                  style: Theme.of(context).textTheme.titleMedium))),
      SliverLayoutBuilder(builder: (context, constraints) {
        final columns = videoListColumns();
        final width =
            (constraints.crossAxisExtent - 32 - (columns - 1) * 16) / columns;
        return SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
                itemCount: related.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: width * 9 / 16 + 76,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 16),
                itemBuilder: (_, index) =>
                    adapter.buildRelatedTile(related[index])));
      }),
    ]);
  }

  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() => onDownload(video);

  @override
  void openFavoritePanel() => onFavoritePanel(context, video);

  @override
  void tapOnTag(String value, String key) =>
      adapter.onTagTap(video, value, key);

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      VideoDetailActions(
          playKey: Key('$sourceKey-detail-play'),
          playLabel:
              adapter.hasPlayableSources(video) ? null : '暂无可用视频源'.tl,
          onPlay: opening || !adapter.hasPlayableSources(video)
              ? null
              : () => unawaited(onPlay()),
          downloadKey: Key('$sourceKey-download'),
          onDownload: adapter.hasPlayableSources(video) ? download : null,
          favoriteAdded: favorite,
          favoriteKey: Key('$sourceKey-detail-favorite'),
          onFavorite: openFavoritePanel,
          onShare: () => unawaited(Share.share(
              '${adapter.titleOf(video)}\n${adapter.urlOf(video)}')),
          onOpenInBrowser: () => unawaited(launchUrl(
              Uri.parse(adapter.urlOf(video)),
              mode: LaunchMode.externalApplication)));

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    if (cover == null) return super.buildCover(context, logic, height, width);
    return GestureDetector(
        key: Key('$sourceKey-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(
                cover!, '$detailTag-image', headers: headers))),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
                width: width,
                height: height,
                child: Stack(fit: StackFit.expand, children: [
                  Hero(
                      tag: '$detailTag-image',
                      child: VideoCover(
                          image: CachedImageProvider(cover!, headers: headers),
                          shrinkToFit: false)),
                  Positioned(
                      left: 8,
                      top: 8,
                      child: IconButton.filledTonal(
                          key: Key('$sourceKey-cover-play'),
                          tooltip: '播放'.tl,
                          onPressed: opening ||
                                  !adapter.hasPlayableSources(video)
                              ? null
                              : () => unawaited(onPlay()),
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget build(BuildContext context) =>
      StateBuilder<ComicPageLogic<T>>(
          tag: tag,
          init: ComicPageLogic<T>()..loading = false,
          builder: (logic) {
            logic.data = video;
            return Scaffold(
                body: RefreshIndicator(
                    onRefresh: onRefresh,
                    child: CustomScrollView(
                        controller: logic.controller,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverAppbar(title: Text(adapter.appBarTitle), actions: [
                            IconButton(
                                tooltip: '刷新'.tl,
                                icon: const Icon(Icons.refresh),
                                onPressed: opening
                                    ? null
                                    : () => unawaited(onRefresh())),
                            IconButton(
                                key: Key('$sourceKey-appbar-download'),
                                tooltip: '下载'.tl,
                                onPressed: () => openDownloadManager(context),
                                icon: const Icon(Icons.download_outlined)),
                          ]),
                          buildComicInfo(logic, context),
                          buildTags(logic, context),
                          ...buildIntroduction(context),
                          ...buildRecommendation(context),
                          SliverPadding(
                              padding: EdgeInsets.only(
                                  bottom: MediaQuery.paddingOf(context).bottom +
                                      24)),
                        ])));
          });
}

/// Opens the shared favorite panel with duplicate-tap protection.
void showVideoFavoritePanel(
    BuildContext context, FavoriteComicWidget widget) {
  showFavoriteComicPanel(context, widget);
}

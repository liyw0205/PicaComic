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
abstract class VideoDetailAdapter<T extends HistoryMixin,
    TRelated extends Object> {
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

  // Optional hooks for sources with extra detail capabilities (R34 offline /
  // quality picker, Hanime author subscription / series). Defaults preserve
  // the original Jable / Iwara behavior.

  /// Prefix used for test/automation keys (`$keyPrefix-detail-play`, etc.).
  String get keyPrefix => sourceKey;
  String get actionPlayKey => '$keyPrefix-detail-play';
  String get actionDownloadKey => '$keyPrefix-download';
  String get actionFavoriteKey => '$keyPrefix-detail-favorite';
  String get actionShareKey => '$keyPrefix-detail-share';
  String get appBarDownloadKey => '$keyPrefix-appbar-download';
  String get detailCoverKey => '$keyPrefix-detail-cover';
  String get coverPlayKey => '$keyPrefix-cover-play';
  String downloadIdOf(T data) => idOf(data);
  bool canDownload(T data) => hasPlayableSources(data);
  bool canPlay(T data) => hasPlayableSources(data);
  bool isVideoDownloaded(T data) => false;
  bool downloadEnabled(T data) => true;
  void Function()? downloadActionOf(T data) => null;

  /// Load with explicit-refresh awareness (e.g. local download fallback).
  Future<Res<T>> loadDetail(String id, CancelToken token,
          {bool explicitRefresh = false}) =>
      load(id, token);

  /// Whether browsing history should be written for [data].
  bool recordBrowsingHistory(T data) => true;

  bool? favoriteOnPlatformInitialOf(T data) => null;
  Future<bool>? loadFavoriteExtra(T data) => null;
  bool extraFavoriteOnLoad() => false;
  bool currentFavoriteOf(T data) => false;
  void onExternalFavoriteChanged(T data, bool value) {}
  void wrapHostTag(String tag) {}
  void updatePageContext(BuildContext context) {}
  Future<void> loadFavoriteInto(T data) async {}

  String? tagDisplaySuffixOf(T data, String text, String key) => null;
  Widget? subTitleWidgetOf(BuildContext context, T data) => null;

  Future<void> openFavorite(
      BuildContext context, T data, void Function(bool) updateFavorite) async {
    openFavoritePanel(context, data, updateFavorite);
  }

  /// Wraps the entire page (including error/loading states).
  Widget wrapPage(BuildContext context, Widget child) => child;

  /// Top-of-list status slivers (e.g. inline error or progress banners).
  List<Widget> statusSlivers(T data) => const [];

  /// Custom action buttons; return null for the standard VideoDetailActions.
  Widget? buildCustomActions(BuildContext context, T data, bool center,
          void Function(void Function()) refreshPage) =>
      null;

  /// Custom cover widget (e.g. local file cover).
  Widget? buildCustomCover(BuildContext context, T data, double height,
          double width, String heroTag, VoidCallback? onPlay) =>
      null;

  /// Custom error state; return null for the standard NetworkError.
  Widget? buildCustomError(
          BuildContext context, String? error, Future<void> Function() retry) =>
      null;

  /// Custom AppBar actions; return null for the default refresh/download pair.
  List<Widget>? buildAppBarActions(
          Future<void> Function() refresh, bool busy) =>
      null;

  /// Called after returning from the player (e.g. refresh resume position).
  Future<void> onPlayerReturned(BuildContext context) async {}

  /// Optional full-page overlay hosted beside the shell content (e.g. MissAV's
  /// invisible rendered-detail browser and CF session transport). It never
  /// paints over the shell UI.
  Widget? buildOverlay({
    required VoidCallback onReload,
    required VoidCallback onInvalidate,
  }) =>
      null;

  /// Key identifying the current overlay session. Changing it recreates or
  /// removes the overlay when retry or language switching invalidates the old
  /// transport.
  Object? get overlayKey => null;

  /// Whether the adapter owns detail loading itself (e.g. a rendered-browser
  /// transport with its own retry/language state machine). When true the shell
  /// reads [hostedData]/[hostedError]/[hostedLoading] and does not call [load].
  bool get managesOwnDetail => false;
  T? get hostedData => null;
  String? get hostedError => null;
  bool get hostedLoading => false;
  Listenable? get hostedChanges => null;
  Future<void> retryHostedLoad() async {}

  Listenable? get availabilityChanges => null;
  String? unavailableErrorMessage() => null;

  void attachHostState({
    required void Function() setStateCallback,
    required void Function(ComicPageLogic<dynamic> logic, bool value)
        updateFavoriteState,
  }) {}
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

class _VideoDetailShellPageState<T extends HistoryMixin,
    TRelated extends Object> extends State<VideoDetailShellPage<T, TRelated>> {
  final _tag = 'detail ${Object().hashCode}';
  CancelToken? _request;
  T? _video;
  String? _error;
  bool _loading = true;
  bool _opening = false;
  int _generation = 0;
  bool _current(int run) => mounted && run == _generation;

  bool get _managed => widget.adapter.managesOwnDetail;

  @override
  void initState() {
    super.initState();
    widget.adapter.availabilityChanges?.addListener(_availabilityChanged);
    if (_managed) {
      widget.adapter.hostedChanges?.addListener(_hostedChanged);
    } else {
      unawaited(_load());
    }
  }

  void _hostedChanged() {
    if (mounted) setState(() {});
  }

  void _availabilityChanged() {
    if (!mounted) return;
    ++_generation;
    _request?.cancel();
    setState(() {
      _loading = false;
      _error = widget.adapter.unavailableErrorMessage();
    });
  }

  Future<void> _retry() async {
    if (_managed) {
      await widget.adapter.retryHostedLoad();
      return;
    }
    await _load(explicitRefresh: true);
  }

  void _reloadOverlay() {
    if (!mounted) return;
    if (_managed) {
      setState(() {});
      return;
    }
    ++_generation;
    _request?.cancel();
    setState(() {
      _loading = false;
      _error = null;
      _video = null;
    });
    unawaited(_load());
  }

  void _invalidateOverlay() {
    if (!mounted) return;
    if (_managed) {
      setState(() {});
      return;
    }
    ++_generation;
    _request?.cancel();
    setState(() {
      _loading = false;
      _video = null;
    });
  }

  Future<void> _load({bool explicitRefresh = false}) async {
    final run = ++_generation;
    _request?.cancel();
    final token = _request = CancelToken();
    setState(() {
      _loading = true;
      if (_video == null) _error = null;
    });
    final result = await widget.adapter
        .loadDetail(widget.id, token, explicitRefresh: explicitRefresh);
    if (!_current(run) || token.isCancelled) return;
    setState(() {
      _loading = false;
      if (result.error) {
        _error = result.errorMessage;
      } else {
        _video = result.data;
        _error = null;
      }
    });
    if (!result.error &&
        widget.adapter.recordBrowsingHistory(result.data) &&
        HistoryManager().isOpen) {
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
    if (_managed) {
      await widget.adapter.retryHostedLoad();
      return;
    }
    await _load(explicitRefresh: true);
  }

  Future<void> _play() async {
    final video = _managed ? widget.adapter.hostedData : _video;
    if (_opening ||
        video == null ||
        !widget.adapter.hasPlayableSources(video)) {
      return;
    }
    setState(() => _opening = true);
    try {
      await widget.adapter.openPlayer(context, video);
    } catch (error) {
      Log.warning(
          widget.adapter.logName, 'Player open failed: ${error.runtimeType}');
      if (mounted) {
        showToast(message: sourceFailureMessage(error, '播放器打开失败，请重试'));
      }
    } finally {
      try {
        await widget.adapter.onPlayerReturned(context);
      } catch (_) {}
      if (mounted) setState(() => _opening = false);
    }
  }

  void _download(T video) {
    final manager = DownloadManager();
    final downloadId =
        '${widget.adapter.downloadIdPrefix}-${widget.adapter.downloadIdOf(video)}';
    if (manager.isExists(downloadId) ||
        widget.adapter.isDownloaded(downloadId)) {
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
      setState(() {});
    }
  }

  void _updateFavorite(T video, bool value) {
    widget.adapter.onExternalFavoriteChanged(video, value);
    final logic = StateController.findOrNull<ComicPageLogic<T>>(tag: _tag);
    if (logic != null) {
      logic.favorite = value;
      logic.update();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final video = _managed ? widget.adapter.hostedData : _video;
    final error = _managed ? widget.adapter.hostedError : _error;
    final loading = _managed ? widget.adapter.hostedLoading : _loading;
    widget.adapter.attachHostState(
      setStateCallback: () {
        if (mounted) setState(() {});
      },
      updateFavoriteState: (logic, value) {
        final dynamicController = logic;
        dynamicController.favorite = value;
        dynamicController.update();
        if (mounted) setState(() {});
      },
    );
    final defaultError = NetworkError(
        message: error == null ? '视频不可用' : sourceFailureMessage(null, error),
        withAppbar: false,
        retry: () => unawaited(_retry()));
    final errorBody =
        widget.adapter.buildCustomError(context, error, _retry) ?? defaultError;
    final loadingBody = video != null
        ? _VideoDetailBody<T, TRelated>(
            detailPageTag: _tag,
            adapter: widget.adapter,
            video: video,
            fallbackCover: widget.cover,
            detailTag: _tag,
            opening: _opening,
            busy: loading || _opening,
            onPlay: _play,
            onRefresh: _refresh,
            onReloadPage: () => setState(() {}),
            onDownload: _download,
            onFavoritePanel: (context, item) => widget.adapter.openFavorite(
                context, item, (value) => _updateFavorite(item, value)),
          )
        : Scaffold(
            appBar: AppBar(
                title: Text(widget.adapter.appBarTitle),
                actions: widget.adapter.buildAppBarActions(_refresh, _loading)),
            body: loading && video == null && error == null
                ? (widget.adapter.buildCustomError(context, null, _retry) ??
                    const Center(child: CircularProgressIndicator()))
                : SafeArea(top: false, child: errorBody),
          );
    return CloudflareScopeMarker.sources(
      {widget.adapter.sourceKey},
      child: Stack(children: [
        widget.adapter.wrapPage(context, loadingBody),
        if (widget.adapter.overlayKey != null)
          KeyedSubtree(
            key: ValueKey(widget.adapter.overlayKey!),
            child: widget.adapter.buildOverlay(
                  onReload: _reloadOverlay,
                  onInvalidate: _invalidateOverlay,
                ) ??
                const SizedBox.shrink(),
          ),
      ]),
    );
  }

  @override
  void dispose() {
    widget.adapter.availabilityChanges?.removeListener(_availabilityChanged);
    if (_managed) {
      widget.adapter.hostedChanges?.removeListener(_hostedChanged);
    }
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
    required this.busy,
    required this.onPlay,
    required this.onRefresh,
    required this.onReloadPage,
    required this.onDownload,
    required this.onFavoritePanel,
    required this.detailPageTag,
  });

  final String detailPageTag;
  final bool busy;
  final VoidCallback onReloadPage;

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
      '${adapter.downloadIdPrefix}-${adapter.downloadIdOf(video)}';
  @override
  String get url => adapter.urlOf(video);
  @override
  String? get cover => adapter.coverOf(video, fallbackCover);
  @override
  String? get subTitle => adapter.subTitleOf(video);
  @override
  Widget? subTitleWidget(BuildContext context) =>
      adapter.subTitleWidgetOf(context, video);
  @override
  void openFavoritePanel() => onFavoritePanel(context, video);
  @override
  String? tagDisplaySuffix(String text, String key) =>
      adapter.tagDisplaySuffixOf(video, text, key);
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
  bool? get favoriteOnPlatformInitial =>
      adapter.favoriteOnPlatformInitialOf(video);

  @override
  Future<bool> loadFavorite(T data) async {
    final extraFuture = adapter.loadFavoriteExtra(data);
    if (extraFuture != null) return extraFuture;
    if (adapter.extraFavoriteOnLoad()) {
      final local = (await LocalFavoritesManager().find(adapter.idOf(data),
              FavoriteType(sourceIdForKey(adapter.sourceKey))))
          .isNotEmpty;
      return local || (adapter.favoriteOnPlatformInitialOf(data) ?? false);
    }
    final local = (await LocalFavoritesManager().find(adapter.idOf(data),
            FavoriteType(sourceIdForKey(adapter.sourceKey))))
        .isNotEmpty;
    return local;
  }

  @override
  FavoriteItem toLocalFavoriteItem() => adapter.toFavoriteItem(video);

  @override
  Widget? recommendationBuilder(T data) {
    final custom = adapter.recommendationBuilder(data, context);
    final related = adapter.relatedOf(data);
    if (related.isEmpty && custom == null) return null;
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
            sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: width * 9 / 16 + 76,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 16),
                delegate: SliverChildBuilderDelegate(
                    (_, index) => adapter.buildRelatedTile(related[index]),
                    childCount: related.length,
                    addAutomaticKeepAlives: false)));
      }),
    ]);
  }

  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() {
    final action = adapter.downloadActionOf(video);
    if (action != null) {
      action();
      return;
    }
    onDownload(video);
  }

  @override
  void tapOnTag(String value, String key) {
    adapter.updatePageContext(context);
    adapter.onTagTap(video, value, key);
  }

  @override
  Widget buildActions(ComicPageLogic logic, BuildContext context, bool center) {
    final custom = adapter.buildCustomActions(
        context, video, center, (fn) => onReloadPage());
    if (custom != null) return custom;
    return VideoDetailActions(
        playKey: Key(adapter.actionPlayKey),
        playLabel: adapter.hasPlayableSources(video) ? null : '暂无可用视频源'.tl,
        onPlay: opening || !adapter.canPlay(video)
            ? null
            : () => unawaited(onPlay()),
        downloadKey: Key(adapter.actionDownloadKey),
        downloaded: adapter.isVideoDownloaded(video),
        onDownload: adapter.downloadEnabled(video) && adapter.canDownload(video)
            ? download
            : null,
        favoriteAdded: favorite,
        favoriteKey: Key(adapter.actionFavoriteKey),
        shareKey: Key(adapter.actionShareKey),
        onFavorite: openFavoritePanel,
        onShare: () => unawaited(
            Share.share('${adapter.titleOf(video)}\n${adapter.urlOf(video)}')),
        onOpenInBrowser: () => unawaited(launchUrl(
            Uri.parse(adapter.urlOf(video)),
            mode: LaunchMode.externalApplication)));
  }

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    final custom = adapter.buildCustomCover(context, video, height, width,
        '$detailTag-image', opening ? null : () => unawaited(onPlay()));
    if (custom != null) return custom;
    if (cover == null) return super.buildCover(context, logic, height, width);
    return GestureDetector(
        key: Key(adapter.detailCoverKey),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(cover!, '$detailTag-image',
                headers: headers))),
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
                          key: Key(adapter.coverPlayKey),
                          tooltip: '播放'.tl,
                          onPressed:
                              opening || !adapter.hasPlayableSources(video)
                                  ? null
                                  : () => unawaited(onPlay()),
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget build(BuildContext context) => StateBuilder<ComicPageLogic<T>>(
      tag: tag,
      init: ComicPageLogic<T>()..loading = false,
      builder: (logic) {
        bindPageContext(context);
        adapter.wrapHostTag(tag);
        adapter.updatePageContext(context);
        unawaited(adapter.loadFavoriteInto(video));
        logic.data = video;
        logic.favorite = adapter.extraFavoriteOnLoad()
            ? adapter.currentFavoriteOf(video)
            : logic.favorite;
        return Scaffold(
            body: RefreshIndicator(
                onRefresh: onRefresh,
                child: CustomScrollView(
                    controller: logic.controller,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverAppbar(
                          title: Text(adapter.appBarTitle),
                          actions: adapter.buildAppBarActions(
                                  onRefresh, busy) ??
                              [
                                IconButton(
                                    tooltip: '刷新'.tl,
                                    icon: const Icon(Icons.refresh),
                                    onPressed: busy
                                        ? null
                                        : () => unawaited(onRefresh())),
                                IconButton(
                                    key: Key(adapter.appBarDownloadKey),
                                    tooltip: '下载'.tl,
                                    onPressed: () =>
                                        openDownloadManager(context),
                                    icon: const Icon(Icons.download_outlined)),
                              ]),
                      for (final sliver in adapter.statusSlivers(video))
                        SliverToBoxAdapter(child: sliver),
                      buildComicInfo(logic, context),
                      buildTags(logic, context),
                      ...buildIntroduction(context),
                      ...buildRecommendation(context),
                      SliverPadding(
                          padding: EdgeInsets.only(
                              bottom:
                                  MediaQuery.paddingOf(context).bottom + 24)),
                    ])));
      });
}

/// Opens the shared favorite panel with duplicate-tap protection.
void showVideoFavoritePanel(BuildContext context, FavoriteComicWidget widget) {
  showFavoriteComicPanel(context, widget);
}

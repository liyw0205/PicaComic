import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/hanime_state.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/favorite_action.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/series_session.dart';
import 'package:share_plus/share_plus.dart';

import 'browse_page.dart';
import 'browser_host.dart';

/// Tests drive a fake VideoPlayerPlatform and do not need a local stream
/// relay HTTP server for each episode switch.
@visibleForTesting
bool hanimeDebugDirectStreamForTest = false;

class HanimeVideoPage extends StatefulWidget {
  const HanimeVideoPage(
      {required this.id, this.cover, this.network, super.key});
  final String id;
  final String? cover;
  final HanimeNetwork? network;
  @override
  State<HanimeVideoPage> createState() => _HanimeVideoPageState();
}

class _HanimeVideoPageState extends State<HanimeVideoPage> {
  late final _network = widget.network ?? HanimeNetwork();
  final _tag = 'Hanime detail ${Object().hashCode}';
  CancelToken? _request;
  HanimeVideo? _video;
  String? _error;
  bool _loading = true, _opening = false;
  bool _artistBusy = false;
  bool? _artistSubscribed;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _network.availabilityChanges?.addListener(_sourceChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  void _sourceChanged() {
    if (_network.isAvailable) return;
    ++_generation;
    _request?.cancel();
    if (mounted) {
      setState(() {
        _loading = false;
        _error = '漫画源已关闭或已变更';
      });
    }
  }

  Future<void> _load() async {
    if (_opening) return;
    final run = ++_generation;
    _request?.cancel();
    final token = _request = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await _network.getVideo(widget.id, cancelToken: token);
    if (!mounted || run != _generation) return;
    setState(() {
      _loading = false;
      _error = result.errorMessage;
      if (!result.error) {
        _video = result.data;
        _artistSubscribed = result.data.artistSubscribed;
      }
    });
    if (!result.error &&
        result.data.artistSubscribed == null &&
        result.data.artistId != null &&
        _network.source?.isLogin == true) {
      unawaited(_probeArtistSubscription(run, result.data.id));
    }
    if (!result.error && HistoryManager().isOpen) {
      try {
        await HistoryManager().addBrowsingHistory(
            History.fromModel(model: result.data, ep: 0, page: 0));
      } catch (error) {
        Log.warning(
            'Hanime', 'Browsing history write failed: ${error.runtimeType}');
      }
    }
  }

  /// Explicit user refresh must not be served from the read cache.
  Future<void> _refresh() async {
    _network.dropReadCache();
    await _load();
  }

  Future<void> _probeArtistSubscription(int run, String id) async {
    final result = await _network.getVideo(id, cancelToken: _request);
    if (!mounted ||
        run != _generation ||
        result.error ||
        result.data.artistSubscribed == null) {
      return;
    }
    setState(() => _artistSubscribed = result.data.artistSubscribed);
  }

  Future<void> _toggleArtistSubscription() async {
    final video = _video;
    if (video == null || _artistBusy) return;
    if (_network.source?.isLogin != true) {
      showToast(message: '请先登录 Hanime 账号');
      return;
    }
    final artistId = video.artistId;
    if (artistId == null || artistId.isEmpty) {
      showToast(message: '未获取到作者信息，请刷新重试');
      return;
    }
    final target = !(_artistSubscribed ?? false);
    if (!target) {
      final label =
          video.authorName.isNotEmpty ? video.authorName : video.subTitle;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('取消关注作者'),
          content: Text('确定取消关注「$label」吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('取消关注'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted || _video?.id != video.id) return;
    }
    setState(() => _artistBusy = true);
    try {
      final result = await runHanimeFavoriteAction(() =>
          _network.setArtistSubscribed(
              videoId: video.id, artistId: artistId, subscribed: target));
      if (!mounted || _video?.id != video.id) return;
      if (result.error) {
        showToast(message: result.errorMessageWithoutNull);
      } else {
        setState(() => _artistSubscribed = target);
        showToast(message: target ? '已关注作者' : '已取消关注');
      }
    } finally {
      if (mounted) setState(() => _artistBusy = false);
    }
  }

  Future<void> _play() async {
    final video = _video;
    if (_opening ||
        video == null ||
        video.sources.isEmpty ||
        !_network.isAvailable) {
      return;
    }
    final run = _generation;
    setState(() => _opening = true);
    R34Playback? playback;
    R34SeriesSession? session;
    final exited = Completer<bool>();
    try {
      final store = hanimeWatchStore;
      final saved = await store.read(video.id);
      if (!mounted || run != _generation || !_network.isAvailable) return;
      R34Playback buildPlayback(PlayableVideo item, R34WatchState? state) =>
          R34Playback(
              id: item.id,
              network: _network,
              directStream: hanimeDebugDirectStreamForTest,
              initialVideo: item,
              initialPosition: state?.resumePosition ?? Duration.zero,
              initialQuality: state?.quality ?? '',
              initialSpeed: state?.speed ?? 1);
      // Refresh signed stream URLs when first opening an old detail page.
      // Episode switches already fetched fresh metadata in the series session.
      final engine = playback = R34Playback(
          id: video.id,
          network: _network,
          initialPosition: saved?.resumePosition ?? Duration.zero,
          initialQuality: saved?.quality ?? '',
          initialSpeed: saved?.speed ?? 1);
      // Only a playlist containing the current episode establishes its order.
      // Do not prepend it to an arbitrary list of related videos.
      final episodes = video.playlist.any((item) => item.id == video.id)
          ? video.playlist
              .map((item) => VideoEpisode(
                  id: item.id,
                  title: item.title,
                  cover: item.cover,
                  subtitle:
                      item.duration.isNotEmpty ? item.duration : item.info))
              .toList()
          : <VideoEpisode>[];
      final viewing = session = R34SeriesSession(
          video: video,
          playback: engine,
          episodes: episodes,
          network: _network,
          store: store,
          history: HistoryManager(),
          canAutoplay: () =>
              WidgetsBinding.instance.lifecycleState == null ||
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed,
          buildPlayback: buildPlayback);
      // Keep the native player above the app's nested source navigator so
      // landscape fullscreen uses the entire window, not the side-rail pane.
      final navigator = App.navigatorKey.currentState ??
          Navigator.of(context, rootNavigator: true);
      await navigator.push(AppPageRoute<void>(
          builder: (_) => ListenableBuilder(
              listenable: viewing,
              builder: (_, __) => R34PlayerPage(
                  video: viewing.video,
                  playback: viewing.playback,
                  episodes: episodes,
                  onEpisodeSelected: viewing.select,
                  exitResult: exited.future,
                  onProgress: viewing.observe,
                  onSaveForSwitch: viewing.saveForSwitch))));
    } catch (error) {
      Log.warning('Hanime', 'Player open failed: ${error.runtimeType}');
      if (mounted) showToast(message: '播放器打开失败，请重试');
    } finally {
      try {
        if (session != null) {
          await session.close();
        } else {
          await playback?.close();
          playback?.dispose();
        }
        exited.complete(true);
      } catch (error) {
        exited.complete(false);
        Log.warning(
            'Hanime', 'Watch history write failed: ${error.runtimeType}');
      } finally {
        session?.dispose();
      }
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  void dispose() {
    ++_generation;
    _request?.cancel();
    _network.availabilityChanges?.removeListener(_sourceChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CloudflareScopeMarker.sources(
        {hanimeKey},
        child: _buildPage(context),
      );

  Widget _buildPage(BuildContext context) =>
      HanimeBrowserHost(network: _network, child: _body(context));

  Widget _body(BuildContext context) {
    if (_loading || _error != null || _video == null) {
      return Scaffold(
          appBar: AppBar(title: const Text('Hanime')),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : NetworkError(
                  message: _error == null
                      ? '视频不可用'
                      : sourceFailureMessage(null, _error),
                  withAppbar: false,
                  retry:
                      _network.isAvailable ? () => unawaited(_load()) : null));
    }
    return _HanimeDetail(
        context: context,
        video: _video!,
        fallbackCover: widget.cover,
        detailTag: _tag,
        onPlay: _play,
        onRefresh: _refresh,
        opening: _opening,
        network: _network,
        artistSubscribed: _artistSubscribed,
        artistBusy: _artistBusy,
        onAuthorTap: () => unawaited(_toggleArtistSubscription()));
  }
}

class _HanimeDetail extends BaseComicPage<HanimeVideo> {
  const _HanimeDetail(
      {required this.context,
      required this.video,
      required this.fallbackCover,
      required this.detailTag,
      required this.onPlay,
      required this.onRefresh,
      required this.opening,
      required this.network,
      required this.artistSubscribed,
      required this.artistBusy,
      required this.onAuthorTap});
  @override
  final BuildContext context;
  final HanimeVideo video;
  final String? fallbackCover;
  final String detailTag;
  final Future<void> Function() onPlay, onRefresh;
  final bool opening;
  final HanimeNetwork network;
  final bool? artistSubscribed;
  final bool artistBusy;
  final VoidCallback onAuthorTap;

  @override
  String get title => video.title;
  @override
  bool get videoDetailLayout => true;
  @override
  String get tag => detailTag;
  @override
  String get id => video.id;
  @override
  String get sourceKey => hanimeKey;
  @override
  String get source => 'Hanime';
  @override
  String get downloadedId => 'hanime-$id';
  @override
  String get url => video.publicUrl;
  @override
  String? get cover => video.cover.isNotEmpty
      ? video.cover
      : fallbackCover?.isNotEmpty == true
          ? fallbackCover
          : null;
  @override
  String? get subTitle => video.subTitle.isEmpty ? null : video.subTitle;
  @override
  Widget? subTitleWidget(BuildContext context) {
    final label =
        video.authorName.isNotEmpty ? video.authorName : video.subTitle;
    if (label.isEmpty) return null;
    final scheme = Theme.of(context).colorScheme;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(
        child: InkWell(
          key: const Key('hanime-author-subscribe'),
          onTap: onAuthorTap,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(label,
                style: TextStyle(fontSize: 14, color: scheme.primary)),
          ),
        ),
      ),
      if (artistSubscribed == true) ...[
        const SizedBox(width: 4),
        Icon(Icons.check_circle,
            key: const Key('hanime-author-subscribed-icon'),
            size: 16,
            color: scheme.primary),
      ] else if (artistBusy) ...[
        const SizedBox(width: 6),
        const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2)),
      ],
    ]);
  }

  @override
  int? get pages => null;
  @override
  Map<String, List<String>> get tags => {'标签': video.tags};
  @override
  String? tagDisplaySuffix(String text, String key) {
    final count = key == '标签' ? video.tagCounts[text] : null;
    return count == null ? null : '($count)';
  }

  @override
  Map<String, String> get headers => hanimeImageHeaders;
  @override
  String? get introduction =>
      video.description.isEmpty ? null : video.description;
  @override
  Card? get uploaderInfo => null;
  @override
  EpsData? get eps => null;
  @override
  ThumbnailsData? get thumbnailsCreator => null;
  @override
  Future<Res<HanimeVideo>> loadData() async => Res(video);
  @override
  bool? get favoriteOnPlatformInitial => video.isSaved;
  bool get _platformSaved =>
      StateController.findOrNull<ComicPageLogic<HanimeVideo>>(tag: detailTag)
          ?.favoriteOnPlatform ??
      video.isSaved;
  @override
  Future<bool> loadFavorite(HanimeVideo data) async {
    final local = (await LocalFavoritesManager()
            .find(id, const FavoriteType(hanimeSourceId)))
        .isNotEmpty;
    return network.source?.isLogin == true ? _platformSaved || local : local;
  }

  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() => _downloadVideo();

  void _downloadVideo() {
    final manager = DownloadManager();
    final downloadId = 'hanime-$id';
    if (manager.isExists(downloadId)) {
      showToast(message: '已下载');
      return;
    }
    if (manager.downloading.any((item) => item.id == downloadId)) {
      showToast(message: '下载中');
      return;
    }
    if (manager.addExtraVideoDownload(video)) {
      showToast(message: '已加入下载队列');
    }
  }

  @override
  void openFavoritePanel() {
    unawaited(_showFavorites());
  }

  Future<void> _showFavorites() async {
    final loggedIn = network.source?.isLogin == true;
    try {
      favoriteComic(FavoriteComicWidget(
        havePlatformFavorite: loggedIn,
        needLoadFolderData: false,
        folders: loggedIn ? const {'0': 'Hanime'} : const {},
        initialFolder: loggedIn && !_platformSaved ? '0' : null,
        favoriteOnPlatform: loggedIn ? _platformSaved : false,
        localFavoriteItem: toLocalFavoriteItem(),
        setFavorite: (value) {
          if (favorite != value) {
            favorite = value;
            update();
          }
        },
        cancelPlatformFavorite: loggedIn
            ? () async {
                final result = await runHanimeFavoriteAction(
                    () => network.setSaved(video.id, saved: false));
                if (!result.error) {
                  StateController.findOrNull<ComicPageLogic<HanimeVideo>>(
                          tag: detailTag)
                      ?.favoriteOnPlatform = false;
                  final local = await LocalFavoritesManager()
                      .find(video.id, const FavoriteType(hanimeSourceId));
                  if (favorite != local.isNotEmpty) {
                    favorite = local.isNotEmpty;
                    update();
                  }
                }
                return result;
              }
            : null,
        selectFolderCallback: (folder, type) async {
          if (type == 0) {
            final result = await runHanimeFavoriteAction(
                () => network.setSaved(video.id, saved: true));
            if (!result.error) {
              StateController.findOrNull<ComicPageLogic<HanimeVideo>>(
                      tag: detailTag)
                  ?.favoriteOnPlatform = true;
              if (!favorite) {
                favorite = true;
                update();
              }
            }
            return result;
          }
          await LocalFavoritesManager().addComic(folder, toLocalFavoriteItem());
          if (!favorite) {
            favorite = true;
            update();
          }
          return const Res(true);
        },
      ));
    } catch (error) {
      Log.warning('Hanime', 'Favorite panel failed: ${error.runtimeType}');
      if (context.mounted) showToast(message: '本地收藏操作失败，请重试');
    }
  }

  @override
  FavoriteItem toLocalFavoriteItem() => FavoriteItem(
      target: video.id,
      name: video.title,
      coverPath: video.cover,
      author: video.subTitle,
      type: const FavoriteType(hanimeSourceId),
      tags: video.tags);
  @override
  void tapOnTag(String value, String key) {
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => HanimeBrowsePage(tag: value, network: network))));
  }

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      VideoDetailActions(
          playLabel: video.sources.isEmpty ? '暂无可用视频源' : null,
          onPlay: opening || video.sources.isEmpty ? null : onPlay,
          downloadKey: const Key('hanime-download'),
          onDownload: video.sources.isEmpty ? null : _downloadVideo,
          favoriteAdded: favorite,
          onFavorite: openFavoritePanel,
          onShare: () =>
              unawaited(Share.share('${video.title}\n${video.publicUrl}')));

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    if (cover == null) return super.buildCover(context, logic, height, width);
    return GestureDetector(
        key: const Key('hanime-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(cover!, 'image$tag',
                headers: hanimeImageHeaders))),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
                width: width,
                height: height,
                child: Stack(fit: StackFit.expand, children: [
                  Hero(
                      tag: 'image$tag',
                      child: VideoCover(
                          image: CachedImageProvider(cover!,
                              headers: hanimeImageHeaders),
                          shrinkToFit: false)),
                  Positioned(
                      left: 8,
                      top: 8,
                      child: IconButton.filledTonal(
                          key: const Key('hanime-cover-play'),
                          tooltip: '播放',
                          onPressed: opening || video.sources.isEmpty
                              ? null
                              : () => unawaited(onPlay()),
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  Widget _section(String title, List<HanimeVideoBrief> videos) =>
      SliverMainAxisGroup(slivers: [
        SliverToBoxAdapter(
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(title,
                    style: Theme.of(context).textTheme.titleMedium))),
        SliverLayoutBuilder(builder: (context, constraints) {
          final columns = videoListColumns();
          final width =
              (constraints.crossAxisExtent - 32 - (columns - 1) * 16) / columns;
          return SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                  itemCount: videos.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisExtent: width * 9 / 16 + 110,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 16),
                  itemBuilder: (_, i) =>
                      HanimeTile(video: videos[i], network: network)));
        }),
      ]);

  @override
  Widget? recommendationBuilder(HanimeVideo data) =>
      SliverMainAxisGroup(slivers: [
        if (data.series.isNotEmpty) _section('系列剧集', data.series),
        if (data.related.isNotEmpty) _section('相关推荐', data.related),
      ]);

  @override
  Widget build(BuildContext context) =>
      StateBuilder<ComicPageLogic<HanimeVideo>>(
          tag: tag,
          init: ComicPageLogic<HanimeVideo>()..loading = false,
          builder: (logic) {
            logic.data = video;
            return Scaffold(
                body: RefreshIndicator(
                    onRefresh: onRefresh,
                    child: CustomScrollView(
                        controller: logic.controller,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverAppbar(title: const Text('Hanime'), actions: [
                            IconButton(
                                tooltip: '刷新',
                                icon: const Icon(Icons.refresh),
                                onPressed: opening
                                    ? null
                                    : () => unawaited(onRefresh())),
                            IconButton(
                                key: const Key('hanime-appbar-download'),
                                tooltip: '下载',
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

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'browse_page.dart' show R34VideoListPage, R34VideoTile;
import 'playback.dart';
import 'player_page.dart';
import 'viewing_session.dart';
Future<R34DownloadedVideo?> findR34DownloadedVideo(String id) async {
  if (!isR34VideoId(id)) return null;
  final item = await DownloadManager()
      .getComicOrNull(r34DownloadId(id.split('/').first));
  return item is R34DownloadedVideo ? item : null;
}

class R34RelatedVideosSliver extends StatefulWidget {
  const R34RelatedVideosSliver({
    required this.network,
    required this.currentVideoId,
    required this.onOpen,
    this.path,
    this.tagName,
    super.key,
  });

  final Rule34VideoNetwork network;
  final String currentVideoId;
  final String? path;
  final String? tagName;
  final ValueChanged<R34Link> onOpen;

  @override
  State<R34RelatedVideosSliver> createState() =>
      _R34RelatedVideosSliverState();
}

class _R34RelatedVideosSliverState extends State<R34RelatedVideosSliver> {
  static const _pageSize = 24;
  final List<R34VideoBrief> _items = [];
  final Set<String> _seen = {};
  CancelToken? _cancelToken;
  int _page = 1;
  int? _maxPages;
  bool _loading = false;
  bool _loadedOnce = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMore());
  }

  bool get _hasMore => _maxPages != null && _page <= _maxPages!;

  Future<void> _loadMore() async {
    if (_loading || (_loadedOnce && !_hasMore) || !widget.network.isAvailable) {
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
    });
    final token = CancelToken();
    _cancelToken?.cancel();
    _cancelToken = token;
    try {
      final page = _page;
      final result = await widget.network.getList(
          widget.path ?? Rule34VideoNetwork.latestPath, page,
          sort: R34Sort.latest, cancelToken: token);
      if (!mounted || token.isCancelled) return;
      setState(() {
        _loadedOnce = true;
        if (result.error) {
          _failed = _items.isEmpty;
          return;
        }
        _maxPages = result.subData is int ? result.subData as int : page;
        final currentNumber = widget.currentVideoId.split('/').first;
        for (final video in result.data) {
          if (video.id.split('/').first == currentNumber) continue;
          if (_seen.add(video.id)) _items.add(video);
        }
        _page = page + 1;
        // Some category pages repeat a single page when total pages are absent.
        if (result.data.length < _pageSize && _maxPages! > page) {
          _maxPages = page;
        }
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loadedOnce && _items.isEmpty) {
      return SliverToBoxAdapter(
          child: SizedBox(
              height: 80,
              child: Center(
                  child: _loading
                      ? const CircularProgressIndicator()
                      : TextButton(
                          onPressed: _failed ? _loadMore : null,
                          child: Text(_failed ? '重试'.tl : '暂无相关推荐'.tl)))));
    }
    if (_items.isEmpty) {
      return SliverToBoxAdapter(
          child: Center(
              child: TextButton(
                  onPressed: _failed ? _loadMore : null,
                  child: Text(_failed ? '加载失败，点击重试'.tl : '暂无相关推荐'.tl))));
    }
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(
          child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(widget.tagName == null
                  ? '相关推荐'.tl
                  : '${widget.tagName} · ${'相关推荐'.tl}'))),
      SliverLayoutBuilder(builder: (context, constraints) {
        final columns = videoListColumns();
        final width =
            (constraints.crossAxisExtent - 32 - (columns - 1) * 16) / columns;
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        return SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
                itemCount: _items.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: width * 9 / 16 + 16 + 68 * textScale,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 16),
                itemBuilder: (context, index) {
                  final video = _items[index];
                  return R34VideoTile(
                      video: video,
                      network: widget.network,
                      onOpen: () => _openRelated(video));
                }));
      }),
      if (_hasMore || _failed)
        SliverToBoxAdapter(
            child: SizedBox(
                height: 56,
                child: Center(
                    child: _loading
                        ? const CircularProgressIndicator()
                        : TextButton(
                            key: const Key('r34-related-more'),
                            onPressed: () => unawaited(_loadMore()),
                            child: Text(
                                _failed ? '加载失败，点击重试'.tl : '加载更多'.tl))))),
    ]);
  }

  void _openRelated(R34VideoBrief video) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => R34VideoPage(
            id: video.id, cover: video.cover, network: widget.network)));
  }
}

Future<void> openR34VideoPlayer(BuildContext context, R34Video video,
    {R34DownloadedVideo? downloaded,
    bool allowNetwork = true,
    Rule34VideoNetwork? network,
    R34WatchStore? store,
    FutureOr<bool> Function()? isCurrent,
    VoidCallback? onOpened,
    R34Playback Function(R34WatchState?)? playbackBuilder}) async {
  store ??= R34WatchStore.instance;
  final saved = await store.read(video.id);
  final current = isCurrent == null || await isCurrent();
  if (!context.mounted || !current) return;
  final path = DownloadManager().path;
  final playback = playbackBuilder?.call(saved) ??
      R34Playback(
          id: video.id,
          network: network,
          allowNetwork: allowNetwork,
          localFile: path != null && downloaded?.video.number == video.number
              ? downloaded!.filePath(path)
              : null,
          localQuality: downloaded?.quality ?? '',
          initialPosition: saved?.resumePosition ?? Duration.zero,
          initialQuality: saved?.quality ?? '',
          initialSpeed: saved?.speed ?? 1);
  if (playback.id != video.id) {
    playback.dispose();
    throw ArgumentError('Playback identity does not match video');
  }
  final session = R34ViewingSession(video, store, HistoryManager());
  final exited = Completer<bool>();
  try {
    // Video playback must sit above MainPage's nested navigator. Otherwise a
    // landscape rotation exposes NaviPane's side rail and leaves the player
    // constrained to the content pane instead of covering the window.
    final navigator = App.navigatorKey.currentState ??
        Navigator.of(context, rootNavigator: true);
    final route = navigator.push(AppPageRoute<void>(
        builder: (_) => R34PlayerPage(
            video: video,
            playback: playback,
            onProgress: session.observe,
            exitResult: exited.future,
            onSaveForSwitch: () async {
              await playback.setPlaying(false);
              session.observe(playback);
              await session.flush(finalSave: true);
            })));
    onOpened?.call();
    await route;
  } finally {
    var saved = false;
    try {
      session.observe(playback);
      await playback.close();
      playback.dispose();
      await session.close();
      saved = true;
    } finally {
      exited.complete(saved);
    }
  }
}

void openR34VideoDetail(BuildContext context, R34VideoBrief video,
    {Rule34VideoNetwork? network}) {
  network ??= Rule34VideoNetwork();
  if (!network.isAvailable) return;
  final client = network;
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          R34VideoPage(id: video.id, cover: video.cover, network: client)));
}


class R34VideoPage extends StatefulWidget {
  const R34VideoPage({
    required this.id,
    this.cover,
    this.network,
    this.downloaded,
    this.allowNetwork = true,
    this.store,
    this.playbackBuilder,
    super.key,
  });

  final String id;
  final String? cover;
  final Rule34VideoNetwork? network;
  final R34DownloadedVideo? downloaded;
  final bool allowNetwork;
  final R34WatchStore? store;
  final R34Playback Function(R34WatchState?)? playbackBuilder;

  @override
  State<R34VideoPage> createState() => _R34VideoPageState();
}

class _R34VideoPageState extends State<R34VideoPage> {
  late final R34DetailAdapter _adapter = R34DetailAdapter(
    network: widget.network ?? Rule34VideoNetwork(),
    allowNetwork: widget.allowNetwork,
    downloaded: widget.downloaded,
    store: widget.store,
    playbackBuilder: widget.playbackBuilder,
    initialCover: widget.cover,
  );

  @override
  void didUpdateWidget(covariant R34VideoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _adapter.allowNetworkField = widget.allowNetwork;
  }

  @override
  Widget build(BuildContext context) =>
      VideoDetailShellPage<R34Video, R34VideoBrief>(
        id: widget.id,
        cover: widget.cover,
        adapter: _adapter,
      );
}

class R34DetailAdapter extends VideoDetailAdapter<R34Video, R34VideoBrief> {
  R34DetailAdapter({
    required Rule34VideoNetwork network,
    required bool allowNetwork,
    required this.downloaded,
    required this.store,
    required this.playbackBuilder,
    required String? initialCover,
  })  : _network = network,
        allowNetworkField = allowNetwork,
        _hostState = _R34HostState(store);

  final Rule34VideoNetwork _network;
  bool allowNetworkField;
  @override
  Listenable? get availabilityChanges => _network.availabilityChanges;
  @override
  String? unavailableErrorMessage() => Rule34VideoNetwork.unavailableMessage;
  final R34DownloadedVideo? downloaded;
  final R34WatchStore? store;
  final R34Playback Function(R34WatchState?)? playbackBuilder;
  final _R34HostState _hostState;

  bool get _online => allowNetworkField && _network.isAvailable;
  R34WatchStore get _watchStore => store ?? R34WatchStore.instance;

  @override
  String get sourceName => 'Rule34Video';
  @override
  String get sourceKey => rule34videoKey;
  @override
  String get downloadIdPrefix => 'rule34video';
  @override
  String get appBarTitle => 'Rule34Video';
  @override
  String get logName => 'Rule34Video';
  @override
  String get keyPrefix => 'r34';
  @override
  String get actionDownloadKey => 'r34-detail-download';
  @override
  String get coverPlayKey => 'r34-detail-cover-play';
  @override
  @override
  String downloadIdOf(R34Video data) => data.number;


  @override
  Map<String, String> get imageHeaders =>
      {'Referer': '${Rule34VideoNetwork.baseUrl}/'};

  @override
  void onRefresh() {}

  @override
  bool recordBrowsingHistory(R34Video data) => true;

  void _attachState() {
    _hostState.online = _online;
    _hostState.loggedIn =
        ComicSource.find(rule34videoKey)?.isLogin == true;
  }

  @override
  void attachHostState({
    required void Function() setStateCallback,
    required void Function(ComicPageLogic<dynamic> logic, bool value)
        updateFavoriteState,
  }) {
    _hostState.onHostSetState = setStateCallback;
    _hostState.onUpdateFavoriteLogic = updateFavoriteState;
  }

  @override
  Future<Res<R34Video>> load(String id, CancelToken token) =>
      loadDetail(id, token);

  @override
  Future<Res<R34Video>> loadDetail(String id, CancelToken token,
      {bool explicitRefresh = false}) async {
    _attachState();
    try {
      if (!isR34VideoId(id)) {
        return const Res.error('视频加载失败');
      }
      final local = downloaded ?? await findR34DownloadedVideo(id);
      if (token.isCancelled) return const Res.error('视频加载失败');
      final saved = await _watchStore.read(id);
      if (token.isCancelled) return const Res.error('视频加载失败');
      final coverPath =
          local == null ? null : DownloadManager().getCover(local.id);
      final localCover =
          coverPath != null && await coverPath.exists() ? coverPath : null;
      R34Video? video = local?.video;
      _hostState.errorMessage = null;
      if (_online) {
        final result = await _network.getVideo(id, cancelToken: token);
        if (token.isCancelled) return const Res.error('视频加载失败');
        if (!result.error) {
          video = result.data;
        } else if (video == null) {
          final challenge = CloudflareException.fromString(
              result.errorMessage ?? '');
          if (challenge != null) {
            _hostState.errorMessage = challenge.toString();
          } else {
            _hostState.errorMessage = '视频加载失败';
          }
          return Res.error(_hostState.errorMessage ?? '视频加载失败');
        } else {
          // Refresh failed while local download is available: keep local data
          // and surface the inline error banner like the previous page did.
          _hostState.errorMessage = '视频加载失败';
        }
      }
      if (video == null || video.number != id.split('/').first) {
        _hostState.errorMessage = _online
            ? (Rule34VideoNetwork.unavailableMessage.isEmpty
                ? '视频加载失败'
                : '视频加载失败')
            : '视频加载失败';
        if (!_network.isAvailable) {
          _hostState.errorMessage = Rule34VideoNetwork.unavailableMessage;
        }
        return Res.error(_hostState.errorMessage ?? '视频加载失败');
      }
      final favorite = await LocalFavoritesManager()
          .find(video.id, const FavoriteType(rule34videoSourceId));
      if (token.isCancelled) return const Res.error('视频加载失败');
      _hostState.downloaded = local;
      _hostState.saved = saved;
      _hostState.localCover = localCover;
      _hostState.remoteFavorite = video.isFavorite;
      _hostState.quality = video.sources.isEmpty
          ? local?.quality ?? ''
          : defaultR34Quality(video.sources);
      _hostState.localFavorite = favorite.isNotEmpty;
      _hostState.canPlayOffline = local != null;
      return Res(video);
    } catch (error) {
      _hostState.errorMessage = error is CloudflareException
          ? error.toString()
          : '视频加载失败';
      return Res.error(_hostState.errorMessage ?? '视频加载失败');
    }
  }

  @override
  String idOf(R34Video data) => data.id;
  @override
  String titleOf(R34Video data) => data.title;
  @override
  String? coverOf(R34Video data, String? fallbackCover) =>
      data.poster.isNotEmpty
          ? data.poster
          : (fallbackCover?.isNotEmpty == true ? fallbackCover : null);
  @override
  String? subTitleOf(R34Video data) {
    final text = [data.duration, data.views, data.added]
        .where((value) => value.isNotEmpty)
        .join(' | ');
    return text.isEmpty ? null : text;
  }

  @override
  String urlOf(R34Video data) => data.publicUrl;
  @override
  Map<String, List<String>>? tagsOf(R34Video data) => {
        if (data.uploader != null) '上传者': [data.uploader!.name],
        if (data.artists.isNotEmpty)
          '作者': data.artists.map((link) => link.name).toList(),
        if (data.categories.isNotEmpty)
          '分类': data.categories.map((link) => link.name).toList(),
        if (data.tags.isNotEmpty)
          '标签': data.tags.map((link) => link.name).toList(),
      };
  @override
  List<R34VideoBrief> relatedOf(R34Video data) => const [];
  @override
  bool hasPlayableSources(R34Video data) => data.sources.isNotEmpty;
  @override
  bool canPlay(R34Video data) =>
      !(_hostState.playing) && (_online || _hostState.downloaded != null);
  @override
  bool canDownload(R34Video data) => _online && data.sources.isNotEmpty;
  @override
  bool downloadEnabled(R34Video data) => _online && data.sources.isNotEmpty;
  @override
  bool isVideoDownloaded(R34Video data) => _hostState.downloaded != null;
  @override
  void Function()? downloadActionOf(R34Video data) => () => _download(data);
  @override
  String relatedSectionTitle() => '相关推荐'.tl;
  @override
  Widget buildRelatedTile(R34VideoBrief item) =>
      R34VideoTile(video: item, network: _network);

  @override
  bool? favoriteOnPlatformInitialOf(R34Video data) =>
      _hostState.loggedIn && data.isFavorite;

  @override
  bool extraFavoriteOnLoad() => true;

  BuildContext? get currentCtx => _hostState.currentContext;

  @override
  void onTagTap(R34Video data, String value, String key) {
    if (!_online) return;
    final links = switch (key) {
      '上传者' => data.uploader == null ? const <R34Link>[] : [data.uploader!],
      '作者' => data.artists,
      '分类' => data.categories,
      _ => data.tags,
    };
    final link = links.where((l) => l.name == value).firstOrNull;
    if (link != null && currentCtx != null) {
      Navigator.of(currentCtx!).push(MaterialPageRoute<void>(
          builder: (_) => R34VideoListPage(
              path: link.path,
              title: link.name,
              network: _network,
              onOpenVideo: (ctx, v) => openR34VideoDetail(ctx, v, network: _network))));
    }
  }



  @override
  Widget? recommendationBuilder(R34Video data, BuildContext context) {
    _hostState.currentContext = context;
    if (!_online) return null;
    final link = data.categories.firstOrNull ??
        (data.tags.isNotEmpty ? data.tags.first : null);
    return R34RelatedVideosSliver(
      key: ValueKey('r34-related-${link?.path ?? 'latest'}-${data.id}'),
      path: link?.path,
      tagName: link?.name,
      currentVideoId: data.id,
      network: _network,
      onOpen: (l) => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => R34VideoListPage(
              path: l.path,
              title: l.name,
              network: _network,
              onOpenVideo: (ctx, v) =>
                  openR34VideoDetail(ctx, v, network: _network)))),
    );
  }

  @override
  Widget? subTitleWidgetOf(BuildContext context, R34Video data) => null;

  @override
  Widget? buildCustomCover(BuildContext context, R34Video data, double height,
      double width, String heroTag, VoidCallback? onPlay) {
    final localCover = _hostState.localCover;
    ImageProvider? image;
    if (localCover != null) {
      image = FileImage(localCover);
    } else if (_online && data.poster.isNotEmpty) {
      image = CachedImageProvider(data.poster, headers: imageHeaders);
    }
    if (image == null) return SizedBox(width: width, height: height);
    return GestureDetector(
        key: const Key('r34-detail-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => localCover != null
                ? Scaffold(
                    appBar: AppBar(title: Text('图片'.tl)),
                    body: Center(
                        child:
                            InteractiveViewer(child: Image.file(localCover))))
                : ShowImagePageWithHero(data.poster, heroTag,
                    headers: imageHeaders))),
        child: SizedBox(
            width: width,
            height: height,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(fit: StackFit.expand, children: [
                  Hero(
                      tag: heroTag,
                      child: VideoCover(image: image, shrinkToFit: false)),
                  Positioned(
                      left: 8,
                      top: 8,
                      child: IconButton.filledTonal(
                          key: const Key('r34-detail-cover-play'),
                          tooltip: '播放'.tl,
                          onPressed: onPlay,
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget? buildCustomActions(BuildContext context, R34Video data, bool center,
      void Function(void Function()) refreshPage) {
    _hostState.currentContext = context;
    final saved = _hostState.saved;
    return Column(
      crossAxisAlignment:
          center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        VideoDetailActions(
          playKey: const Key('r34-detail-play'),
          onPlay: !canPlay(data) ? null : () => unawaited(_openPlayer(context, data)),
          playLabel: saved == null ||
                  saved.position == Duration.zero ||
                  saved.position >= saved.duration
              ? null
              : '${'继续播放'.tl} ${_time(saved.position)}',
          downloadKey: const Key('r34-detail-download'),
          downloaded: _hostState.downloaded != null,
          onDownload: _online && data.sources.isNotEmpty
              ? () => _download(data)
              : null,
          favoriteKey: const Key('r34-detail-favorite'),
          favoriteAdded: _hostState.isFavorite(data),
          onFavorite: () => unawaited(_favorites(context, data)),
          shareKey: const Key('r34-detail-share'),
          onShare: () => unawaited(Share.share('${data.title}\n${data.publicUrl}')),
        ),
        if (data.sources.isNotEmpty)
          SizedBox(
            width: 200,
            child: DropdownButton<String>(
              key: const Key('r34-download-quality'),
              value: _hostState.quality.isEmpty &&
                      !data.sources.any((s) => s.label == _hostState.quality)
                  ? (data.sources.isNotEmpty ? data.sources.first.label : null)
                  : _hostState.quality,
              itemHeight: null,
              isExpanded: true,
              items: [
                for (final source in data.sources)
                  DropdownMenuItem(
                      value: source.label,
                      child: Text('${'下载'.tl} ${source.label}')),
              ],
              onChanged: (quality) {
                if (quality != null) {
                  _hostState.quality = quality;
                  refreshPage(() {});
                }
              },
            ),
          ),
      ],
    );
  }

  @override
  List<Widget> statusSlivers(R34Video data) => [
        if (_hostState.errorMessage != null)
          Padding(
              padding: const EdgeInsets.all(16),
              child: InlineError(_hostState.errorMessage!.tl)),
      ];

  @override
  List<Widget>? buildAppBarActions(
          Future<void> Function() refresh, bool busy) =>
      [
        Builder(builder: (context) {
          return IconButton(
              tooltip: '使用浏览器打开'.tl,
              icon: const Icon(Icons.open_in_new),
              onPressed: () => unawaited(_external(context)));
        }),
        Builder(builder: (context) {
          return IconButton(
              tooltip: '刷新'.tl,
              icon: const Icon(Icons.refresh),
              onPressed: busy || !_online ? null : () => unawaited(refresh()));
        }),
        Builder(builder: (context) {
          return IconButton(
              key: const Key('r34-appbar-download'),
              tooltip: '下载'.tl,
              icon: const Icon(Icons.download_outlined),
              onPressed: () => openDownloadManager(context));
        }),
      ];

  @override
  Widget? buildCustomError(BuildContext context, String? error,
      Future<void> Function() retry) {
    final loading = error == null && _hostState.errorMessage == null;
    if (loading) return null;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (error != null && error.contains('CloudflareException:'))
          SizedBox(
              height: 200,
              child: NetworkError(
                  message: error, withAppbar: false, retry: () => unawaited(retry())))
        else if (error != null && error == Rule34VideoNetwork.unavailableMessage)
          NetworkError(
              message: Rule34VideoNetwork.unavailableMessage,
              withAppbar: false,
              retry: () => unawaited(retry()))
        else
          InlineError(error ?? '视频加载失败', textAlign: TextAlign.center),
        if (error != null &&
            !error.contains('CloudflareException:') &&
            error != Rule34VideoNetwork.unavailableMessage)
          TextButton.icon(
              key: const Key('r34-detail-retry'),
              onPressed: () => unawaited(retry()),
              icon: const Icon(Icons.refresh),
              label: Text('重试'.tl)),
        if (error == Rule34VideoNetwork.unavailableMessage)
          TextButton.icon(
              key: const Key('r34-detail-retry'),
              onPressed: () => unawaited(retry()),
              icon: const Icon(Icons.refresh),
              label: Text('重试'.tl)),
      ]),
    );
  }

  @override
  void openFavoritePanel(BuildContext context, R34Video data,
      void Function(bool) updateFavorite) =>
      _favorites(context, data);

  Future<void> _favorites(BuildContext context, R34Video video) async {
    if (_hostState.favoriteBusy) return;
    _hostState.favoriteBusy = true;
    final item = toFavoriteItem(video);
    final loggedIn = ComicSource.find(rule34videoKey)?.isLogin == true;
    try {
      showVideoFavoritePanel(
        context,
        FavoriteComicWidget(
          havePlatformFavorite: loggedIn,
          needLoadFolderData: false,
          folders: loggedIn ? const {'0': 'Rule34Video'} : const {},
          initialFolder:
              loggedIn && !_hostState.remoteFavorite ? '0' : null,
          favoriteOnPlatform:
              loggedIn ? _hostState.remoteFavorite : false,
          localFavoriteItem: item,
          cancelPlatformFavorite: loggedIn
              ? () async {
                  final result =
                      await _network.setFavorite(video.id, add: false);
                  if (!result.error) {
                    _hostState.remoteFavorite = false;
                    final local = await LocalFavoritesManager().find(
                        video.id, const FavoriteType(rule34videoSourceId));
                    _hostState.localFavorite = local.isNotEmpty;
                    _hostState.refreshFavorite(context);
                  }
                  return result;
                }
              : null,
          selectFolderCallback: (folder, type) async {
            if (type == 0) {
              final result =
                  await _network.setFavorite(video.id, add: true);
              if (!result.error) {
                _hostState.remoteFavorite = true;
                _hostState.localFavorite = true;
                _hostState.refreshFavorite(context);
              }
              return result;
            }
            await LocalFavoritesManager().addComic(folder, item);
            _hostState.localFavorite = true;
            _hostState.refreshFavorite(context);
            return const Res(true);
          },
          setFavorite: (value) {
            _hostState.localFavorite = value;
            _hostState.refreshFavorite(context);
          },
        ),
      );
    } catch (_) {
      if (context.mounted) showToast(message: '收藏面板打开失败'.tl);
    } finally {
      _hostState.favoriteBusy = false;
    }
  }

  @override
  void onExternalFavoriteChanged(R34Video data, bool value) {
    _hostState.localFavorite = value;
  }

  void _download(R34Video video) {
    if (!_online || video.sources.isEmpty) return;
    final manager = DownloadManager();
    final id = r34DownloadId(video.number);
    if (manager.isExists(id)) {
      showToast(message: '已下载');
    } else if (manager.downloading.any((item) => item.id == id)) {
      showToast(message: '下载中');
    } else {
      manager.addRule34VideoDownload(video, _hostState.quality);
      showToast(message: '已加入下载队列');
    }
  }

  @override
  bool enqueueDownload(R34Video data) {
    if (!_online || data.sources.isEmpty) return false;
    DownloadManager().addRule34VideoDownload(data, _hostState.quality);
    return true;
  }

  @override
  bool isDownloaded(String downloadId) =>
      _hostState.downloaded != null &&
      r34DownloadId(_hostState.downloaded!.video.number) == downloadId;

  @override
  bool isDownloading(String downloadId) => DownloadManager()
      .downloading
      .any((item) => item.id == downloadId);

  @override
  FavoriteItem toFavoriteItem(R34Video video) => FavoriteItem(
      target: video.id,
      name: video.title,
      coverPath: video.cover,
      author: video.subTitle ?? '',
      type: const FavoriteType(rule34videoSourceId),
      tags: [...video.artists, ...video.categories, ...video.tags]
          .map((link) => link.name)
          .toList());

  @override
  Future<void> openPlayer(BuildContext context, R34Video data) =>
      _openPlayer(context, data);

  Future<void> _openPlayer(BuildContext context, R34Video video) async {
    if (_hostState.playing) return;
    _hostState.playing = true;
    _hostState.onHostSetState?.call();
    try {
      await openR34VideoPlayer(context, video,
          downloaded: _hostState.downloaded,
          allowNetwork: _online,
          network: _network,
          store: _watchStore,
          playbackBuilder: playbackBuilder);
      final saved = await _watchStore.read(video.id);
      _hostState.saved = saved;
    } catch (error) {
      Log.warning('Video', 'Player opening failed: ${error.runtimeType}');
      if (context.mounted) showToast(message: '播放记录保存失败'.tl);
    } finally {
      _hostState.playing = false;
      _hostState.onHostSetState?.call();
    }
  }

  Future<void> _external(BuildContext context) async {
    try {
      final opened = await launchUrl(
          Uri.parse(
              '${Rule34VideoNetwork.baseUrl}/video/${_hostState.currentId}/'),
          mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) showToast(message: '链接打开失败'.tl);
    } catch (_) {
      if (context.mounted) showToast(message: '链接打开失败'.tl);
    }
  }

  @override
  Future<void> onPlayerReturned(BuildContext context) async {
    _hostState.onHostSetState?.call();
  }

  static String _time(Duration position) {
    final seconds = position.inSeconds;
    final minutes = (seconds ~/ 60 % 60).toString().padLeft(2, '0');
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    return seconds >= 3600
        ? '${seconds ~/ 3600}:$minutes:$remainder'
        : '$minutes:$remainder';
  }
}

class _R34HostState {
  _R34HostState(R34WatchStore? store);

  R34DownloadedVideo? downloaded;
  R34WatchState? saved;
  File? localCover;
  String quality = '';
  bool remoteFavorite = false;
  bool localFavorite = false;
  bool online = true;
  bool loggedIn = false;
  bool playing = false;
  bool favoriteBusy = false;
  bool canPlayOffline = false;
  String? errorMessage;
  void Function()? onHostSetState;
  void Function(ComicPageLogic<dynamic> logic, bool value)?
      onUpdateFavoriteLogic;
  BuildContext? currentContext;

  String get currentId => downloaded?.video.id ?? '';

  bool isFavorite(R34Video video) =>
      loggedIn ? (remoteFavorite || localFavorite) : localFavorite;

  void refreshFavorite(BuildContext context) {
    onHostSetState?.call();
  }
}

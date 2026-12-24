import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'browse_page.dart';
import 'playback.dart';
import 'player_page.dart';
import 'viewing_session.dart';

Future<R34DownloadedVideo?> findR34DownloadedVideo(String id) async {
  if (!isR34VideoId(id)) return null;
  final item = await DownloadManager()
      .getComicOrNull(r34DownloadId(id.split('/').first));
  return item is R34DownloadedVideo ? item : null;
}

class _R34DetailContent extends BaseComicPage<R34Video> {
  const _R34DetailContent(
      {required this.tag,
      required this.video,
      required this.favoriteOnPlatform,
      required this.online,
      required this.status,
      required this.actions,
      required this.onPlay,
      required this.playEnabled,
      required this.onRefresh,
      required this.onLink,
      this.fallbackCover,
      this.localCover});

  @override
  final String tag;
  final R34Video video;
  final bool favoriteOnPlatform;
  final bool online;
  final List<Widget> status;
  final Widget Function(BuildContext, bool) actions;
  final Future<void> Function() onPlay;
  final bool playEnabled;
  final Future<void> Function() onRefresh;
  final ValueChanged<R34Link> onLink;
  final String? fallbackCover;
  final File? localCover;

  @override
  String get title => video.title;
  @override
  bool get videoDetailLayout => true;
  @override
  String get id => video.id;
  @override
  String get source => 'Rule34Video';
  @override
  String get sourceKey => rule34videoKey;
  @override
  String get downloadedId => r34DownloadId(video.number);
  @override
  String get url => video.publicUrl;
  @override
  String? get cover => video.poster.isNotEmpty ? video.poster : fallbackCover;
  @override
  Map<String, String> get headers => video.imageHeaders;
  @override
  String get subTitle => [video.duration, video.views, video.added]
      .where((value) => value.isNotEmpty)
      .join(' | ');
  Map<String, List<R34Link>> get _links => {
        if (video.uploader != null) '上传者': [video.uploader!],
        if (video.artists.isNotEmpty) '作者': video.artists,
        if (video.categories.isNotEmpty) '分类': video.categories,
        if (video.tags.isNotEmpty) '标签': video.tags,
      };
  @override
  Map<String, List<String>> get tags => _links.map(
      (key, links) => MapEntry(key, links.map((link) => link.name).toList()));
  @override
  int? get pages => null;
  @override
  String? get introduction => null;
  @override
  Card? get uploaderInfo => null;
  @override
  EpsData? get eps => null;
  @override
  ThumbnailsData? get thumbnailsCreator => null;
  @override
  Future<Res<R34Video>> loadData() async => Res(video);
  @override
  bool? get favoriteOnPlatformInitial => favoriteOnPlatform;
  @override
  Future<bool> loadFavorite(R34Video data) async {
    final local = (await LocalFavoritesManager()
            .find(data.id, const FavoriteType(rule34videoSourceId)))
        .isNotEmpty;
    return ComicSource.find(rule34videoKey)?.isLogin == true
        ? favoriteOnPlatform || local
        : local;
  }

  @override
  FavoriteItem toLocalFavoriteItem() =>
      FavoriteItem.fromBaseComic(video.toBrief());
  @override
  Widget? recommendationBuilder(R34Video data) => null;
  @override
  void read(History? history) {}
  @override
  void download() {}
  @override
  void openFavoritePanel() {}
  @override
  void tapOnTag(String value, String key) {
    if (!online) return;
    final link = _links[key]?.where((link) => link.name == value).firstOrNull;
    if (link != null) onLink(link);
  }

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      actions(context, center);

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    ImageProvider? image;
    if (localCover != null) {
      image = FileImage(localCover!);
    } else if (online && cover?.isNotEmpty == true) {
      image = CachedImageProvider(cover!, headers: headers);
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
                            InteractiveViewer(child: Image.file(localCover!))))
                : ShowImagePageWithHero(cover!, 'image$tag',
                    headers: headers))),
        child: SizedBox(
            width: width,
            height: height,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(fit: StackFit.expand, children: [
                  Hero(
                      tag: 'image$tag',
                      child: AnimatedImage(image: image, fit: BoxFit.contain)),
                  Positioned(
                      left: 8,
                      top: 8,
                      child: IconButton.filledTonal(
                          key: const Key('r34-detail-cover-play'),
                          tooltip: '播放'.tl,
                          onPressed:
                              playEnabled ? () => unawaited(onPlay()) : null,
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget build(BuildContext context) => StateBuilder<ComicPageLogic<R34Video>>(
      tag: tag,
      init: ComicPageLogic<R34Video>()..loading = false,
      builder: (logic) {
        logic.data = video;
        return RefreshIndicator(
            onRefresh: onRefresh,
            child: CustomScrollView(
                controller: logic.controller,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  for (final widget in status)
                    SliverToBoxAdapter(child: widget),
                  buildComicInfo(logic, context),
                  buildTags(logic, context),
                  SliverPadding(
                      padding: EdgeInsets.only(
                          bottom: MediaQuery.paddingOf(context).bottom + 24)),
                ]));
      });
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
  final _tag = 'Rule34Video detail ${Object().hashCode}';
  late final Rule34VideoNetwork _network =
      widget.network ?? Rule34VideoNetwork();
  bool get _online => widget.allowNetwork && _network.isAvailable;
  R34WatchStore get _store => widget.store ?? R34WatchStore.instance;
  R34Video? _video;
  R34DownloadedVideo? _downloaded;
  R34WatchState? _saved;
  File? _localCover;
  CancelToken? _request;
  int _generation = 0;
  bool _loading = true;
  bool _favorite = false;
  bool _openingPlayer = false;
  bool _openingLink = false;
  bool _openingFavorites = false;
  bool _remoteFavorite = false;
  String? _error;
  String _quality = '';

  @override
  void initState() {
    super.initState();
    _network.availabilityChanges?.addListener(_sourceChanged);
    unawaited(_load());
  }

  void _sourceChanged() {
    if (!widget.allowNetwork || _network.isAvailable || !mounted) return;
    ++_generation;
    _request?.cancel();
    setState(() {
      _loading = false;
      _error = Rule34VideoNetwork.unavailableMessage;
      if (_downloaded != null) _video = _downloaded!.video;
    });
  }

  bool _current(int run) => mounted && run == _generation;

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(text.tl)));
    }
  }

  Future<void> _load() async {
    final run = ++_generation;
    _request?.cancel();
    final token = CancelToken();
    _request = token;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!isR34VideoId(widget.id)) throw const FormatException('Invalid ID');
      final local =
          widget.downloaded ?? await findR34DownloadedVideo(widget.id);
      if (!_current(run)) return;
      final saved = await _store.read(widget.id);
      if (!_current(run)) return;
      final cover = local == null ? null : DownloadManager().getCover(local.id);
      final localCover = cover != null && await cover.exists() ? cover : null;
      if (!_current(run)) return;
      R34Video? video = local?.video;
      if (_online) {
        final result = await _network.getVideo(widget.id, cancelToken: token);
        if (!_current(run)) return;
        if (!result.error) {
          video = result.data;
        } else if (video == null) {
          final challenge =
              CloudflareException.fromString(result.errorMessage ?? '');
          if (challenge != null) throw challenge;
          throw StateError('Video unavailable');
        }
      }
      if (video == null || video.number != widget.id.split('/').first) {
        throw StateError('Video unavailable');
      }
      final favorite = await LocalFavoritesManager()
          .find(video.id, const FavoriteType(rule34videoSourceId));
      if (!_current(run)) return;
      await HistoryManager()
          .addBrowsingHistory(History.fromModel(model: video, ep: 0, page: 0));
      if (!_current(run)) return;
      final loadedVideo = video;
      setState(() {
        _downloaded = local;
        _saved = saved;
        _localCover = localCover;
        _video = loadedVideo;
        _remoteFavorite = loadedVideo.isFavorite;
        _favorite = ComicSource.find(rule34videoKey)?.isLogin == true
            ? loadedVideo.isFavorite || favorite.isNotEmpty
            : favorite.isNotEmpty;
        _quality = loadedVideo.sources.isEmpty
            ? local?.quality ?? ''
            : defaultR34Quality(loadedVideo.sources);
        _loading = false;
      });
    } catch (error) {
      if (!_current(run)) return;
      Log.warning('Video', 'Detail load failed: ${error.runtimeType}');
      setState(() {
        _loading = false;
        _error = error is CloudflareException ? error.toString() : '视频加载失败';
      });
    }
  }

  Future<void> _play() async {
    final video = _video;
    if (video == null || _openingPlayer) return;
    setState(() => _openingPlayer = true);
    try {
      await openR34VideoPlayer(context, video,
          downloaded: _downloaded,
          allowNetwork: _online,
          network: _network,
          store: _store,
          playbackBuilder: widget.playbackBuilder);
      final saved = await _store.read(video.id);
      if (mounted) setState(() => _saved = saved);
    } catch (error) {
      Log.warning('Video', 'Player opening failed: ${error.runtimeType}');
      _message('播放记录保存失败');
    } finally {
      if (mounted) setState(() => _openingPlayer = false);
    }
  }

  Future<void> _favorites() async {
    final video = _video;
    if (video == null || _openingFavorites) return;
    setState(() => _openingFavorites = true);
    final item = FavoriteItem(
        target: video.id,
        name: video.title,
        coverPath: video.cover,
        author: video.subTitle ?? '',
        type: const FavoriteType(rule34videoSourceId),
        tags: [...video.artists, ...video.categories, ...video.tags]
            .map((link) => link.name)
            .toList());
    final loggedIn = ComicSource.find(rule34videoKey)?.isLogin == true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.6,
          child: FavoriteComicWidget(
            havePlatformFavorite: loggedIn,
            needLoadFolderData: false,
            folders: loggedIn ? const {'0': 'Rule34Video'} : const {},
            initialFolder: loggedIn && !_remoteFavorite ? '0' : null,
            favoriteOnPlatform: loggedIn ? _remoteFavorite : false,
            localFavoriteItem: item,
            cancelPlatformFavorite: loggedIn
                ? () async {
                    final result =
                        await _network.setFavorite(video.id, add: false);
                    if (!result.error && mounted) {
                      final local = await LocalFavoritesManager().find(
                          video.id, const FavoriteType(rule34videoSourceId));
                      setState(() {
                        _remoteFavorite = false;
                        _favorite = local.isNotEmpty;
                      });
                      StateController.findOrNull<ComicPageLogic<R34Video>>(
                              tag: _tag)
                          ?.favoriteOnPlatform = false;
                    }
                    return result;
                  }
                : null,
            selectFolderCallback: (folder, type) async {
              if (type == 0) {
                final result = await _network.setFavorite(video.id, add: true);
                if (!result.error && mounted) {
                  setState(() {
                    _remoteFavorite = true;
                    _favorite = true;
                  });
                  StateController.findOrNull<ComicPageLogic<R34Video>>(
                          tag: _tag)
                      ?.favoriteOnPlatform = true;
                }
                return result;
              }
              await LocalFavoritesManager().addComic(folder, item);
              if (mounted) setState(() => _favorite = true);
              return const Res(true);
            },
            setFavorite: (favorite) {
              if (mounted) setState(() => _favorite = favorite);
              final logic =
                  StateController.findOrNull<ComicPageLogic<R34Video>>(
                      tag: _tag);
              if (logic != null) {
                logic.favorite = favorite;
                logic.update();
              }
            },
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _openingFavorites = false);
    }
  }

  void _download() {
    final video = _video;
    if (!_online || video == null || video.sources.isEmpty) return;
    final manager = DownloadManager();
    final id = r34DownloadId(video.number);
    if (manager.isExists(id)) {
      _message('已下载');
    } else if (manager.downloading.any((item) => item.id == id)) {
      _message('下载中');
    } else {
      manager.addRule34VideoDownload(video, _quality);
      _message('已加入下载队列');
    }
  }

  Future<void> _external() async {
    if (_openingLink || !isR34VideoId(widget.id)) return;
    setState(() => _openingLink = true);
    try {
      final opened = await launchUrl(
          Uri.parse('${Rule34VideoNetwork.baseUrl}/video/${widget.id}/'),
          mode: LaunchMode.externalApplication);
      if (!opened) _message('链接打开失败');
    } catch (error) {
      _message('链接打开失败');
    } finally {
      if (mounted) setState(() => _openingLink = false);
    }
  }

  void _category(R34Link link) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => R34VideoListPage(
            path: link.path,
            title: link.name,
            network: _network,
            onOpenVideo: (context, video) =>
                openR34VideoDetail(context, video, network: _network))));
  }

  Widget _body() {
    final video = _video;
    if (video == null) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_error?.contains('CloudflareException:') == true)
          SizedBox(
              height: 200,
              child: NetworkError(
                  message: _error!,
                  withAppbar: false,
                  retry: () => unawaited(_load())))
        else
          Text((_error ?? '视频加载失败').tl),
        TextButton.icon(
            key: const Key('r34-detail-retry'),
            onPressed: () => unawaited(_load()),
            icon: const Icon(Icons.refresh),
            label: Text('重试'.tl)),
      ]));
    }
    return _R34DetailContent(
        tag: _tag,
        video: video,
        favoriteOnPlatform: _remoteFavorite,
        fallbackCover: widget.cover,
        localCover: _localCover,
        online: _online,
        status: [
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(16), child: Text(_error!.tl)),
        ],
        onRefresh: _load,
        onLink: _category,
        onPlay: _play,
        playEnabled: !_openingPlayer && (_online || _downloaded != null),
        actions: (context, center) => Column(
                crossAxisAlignment: center
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    SizedBox(
                        width: 64,
                        height: 72,
                        child: InkWell(
                            key: const Key('r34-detail-favorite'),
                            onTap: _openingFavorites
                                ? null
                                : () => unawaited(_favorites()),
                            borderRadius: BorderRadius.circular(8),
                            child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                      _favorite
                                          ? Icons.collections_bookmark
                                          : Icons.collections_bookmark_outlined,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary),
                                  const SizedBox(height: 8),
                                  Text((_favorite ? '已收藏' : '收藏').tl),
                                ]))),
                    SizedBox(
                        width: 64,
                        height: 72,
                        child: InkWell(
                            key: const Key('r34-detail-share'),
                            onTap: () => unawaited(Share.share(
                                '${video.title}\n${video.publicUrl}')),
                            borderRadius: BorderRadius.circular(8),
                            child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.share,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary),
                                  const SizedBox(height: 8),
                                  Text('分享'.tl),
                                ]))),
                  ]),
                  Wrap(spacing: 12, runSpacing: 8, children: [
                    FilledButton.icon(
                        key: const Key('r34-detail-play'),
                        onPressed:
                            _openingPlayer || (!_online && _downloaded == null)
                                ? null
                                : () => unawaited(_play()),
                        icon: const Icon(Icons.play_arrow),
                        label: Text(_saved == null ||
                                _saved!.position == Duration.zero ||
                                _saved!.position >= _saved!.duration
                            ? '播放'.tl
                            : '${'继续播放'.tl} ${_time(_saved!.position)}')),
                    OutlinedButton.icon(
                        key: const Key('r34-detail-download'),
                        label: Text((_downloaded != null ? '已下载' : '下载').tl),
                        icon: const Icon(Icons.download_outlined),
                        onPressed: _online && video.sources.isNotEmpty
                            ? _download
                            : null),
                  ]),
                  if (video.sources.isNotEmpty)
                    SizedBox(
                        width: 200,
                        child: DropdownButton<String>(
                            key: const Key('r34-download-quality'),
                            value: _quality,
                            isExpanded: true,
                            items: [
                              for (final source in video.sources)
                                DropdownMenuItem(
                                    value: source.label,
                                    child: Text('${'下载'.tl} ${source.label}')),
                            ],
                            onChanged: (quality) {
                              if (quality != null) {
                                setState(() => _quality = quality);
                              }
                            })),
                ]));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Rule34Video'), actions: [
        IconButton(
            tooltip: '使用浏览器打开'.tl,
            icon: const Icon(Icons.open_in_new),
            onPressed: _openingLink ? null : () => unawaited(_external())),
        IconButton(
            tooltip: '刷新'.tl,
            icon: const Icon(Icons.refresh),
            onPressed: _loading || !_online ? null : () => unawaited(_load())),
        IconButton(
            key: const Key('r34-appbar-download'),
            tooltip: '下载'.tl,
            icon: const Icon(Icons.download_outlined),
            onPressed: () => openDownloadManager(context)),
      ]),
      body: SafeArea(top: false, child: _body()));

  @override
  void dispose() {
    _network.availabilityChanges?.removeListener(_sourceChanged);
    ++_generation;
    _request?.cancel();
    super.dispose();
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

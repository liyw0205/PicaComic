import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'browse_page.dart';

R34WatchStore? _iwaraStore;
R34WatchStore get iwaraWatchStore {
  final path = '${App.dataPath}/iwara_playback.json';
  if (_iwaraStore?.path != path) {
    _iwaraStore =
        R34WatchStore(path, validateId: isIwaraId, identity: (id) => id);
  }
  return _iwaraStore!;
}

void openIwaraVideoDetail(BuildContext context, IwaraVideoBrief video,
    {IwaraNetwork? network}) {
  network ??= IwaraNetwork();
  if (!network.isAvailable) return;
  final client = network;
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          IwaraVideoPage(id: video.id, cover: video.cover, network: client)));
}

Future<void> openIwaraPlayer(BuildContext context, IwaraVideo video,
    {IwaraNetwork? network, R34WatchStore? store}) async {
  store ??= iwaraWatchStore;
  final saved = await store.read(video.id);
  if (!context.mounted) return;
  final playback = R34Playback(
      id: video.id,
      network: network ?? IwaraNetwork(),
      // Iwara stream URLs are short-lived and served from a media host that
      // only needs public site headers, so play them without a relay.
      directStream: true,
      streamHeaders: iwaraImageHeaders,
      initialPosition: saved?.resumePosition ?? Duration.zero,
      initialQuality: saved?.quality ?? '',
      initialSpeed: saved?.speed ?? 1);
  final session = R34ViewingSession(video, store, HistoryManager());
  final exited = Completer<bool>();
  try {
    final navigator = App.navigatorKey.currentState ??
        Navigator.of(context, rootNavigator: true);
    await navigator.push(AppPageRoute<void>(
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
  } finally {
    try {
      session.observe(playback);
      await playback.close();
      playback.dispose();
      await session.close();
      exited.complete(true);
    } catch (error) {
      exited.complete(false);
      Log.warning('Iwara', 'Watch save failed: ${error.runtimeType}');
    }
  }
}

class IwaraVideoPage extends StatefulWidget {
  const IwaraVideoPage({required this.id, this.cover, this.network, super.key});

  final String id;
  final String? cover;
  final IwaraNetwork? network;

  @override
  State<IwaraVideoPage> createState() => _IwaraVideoPageState();
}

class _IwaraVideoPageState extends State<IwaraVideoPage> {
  final _tag = 'Iwara detail ${Object().hashCode}';
  late final IwaraNetwork _network = widget.network ?? IwaraNetwork();
  CancelToken? _request;
  IwaraVideo? _video;
  String? _error;
  bool _loading = true;
  bool _opening = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _network.availabilityChanges?.addListener(_sourceChanged);
    unawaited(_load());
  }

  void _sourceChanged() {
    if (_network.isAvailable) return;
    ++_generation;
    _request?.cancel();
    if (mounted) {
      setState(() {
        _loading = false;
        _error = IwaraNetwork.unavailableMessage;
      });
    }
  }

  bool _current(int run) => mounted && run == _generation;

  Future<void> _load() async {
    final run = ++_generation;
    _request?.cancel();
    final token = _request = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await _network.getVideo(widget.id, cancelToken: token);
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
        Log.warning('Iwara', 'History write failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _play() async {
    final video = _video;
    if (_opening || video == null || video.sources.isEmpty) return;
    setState(() => _opening = true);
    try {
      await openIwaraPlayer(context, video, network: _network);
    } catch (error) {
      Log.warning('Iwara', 'Player open failed: ${error.runtimeType}');
      if (mounted) showToast(message: '播放器打开失败，请重试');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _openTag(IwaraLink link) async {
    final match = RegExp(r'[?&]tags=([^&]+)').firstMatch(link.path);
    final tag = match == null ? link.name : Uri.decodeComponent(match[1]!);
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => IwaraListPage(
              network: _network,
              tag: tag,
              title: '#$tag',
              onOpenVideo: openIwaraVideoDetail,
            )));
  }

  @override
  Widget build(BuildContext context) {
    if (_video == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Iwara')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : NetworkError(
                message: _error ?? '视频不可用',
                withAppbar: false,
                retry: _network.isAvailable ? () => unawaited(_load()) : null),
      );
    }
    return _IwaraDetail(
      video: _video!,
      fallbackCover: widget.cover,
      detailTag: _tag,
      opening: _opening,
      onPlay: _play,
      onRefresh: _load,
      onTag: _openTag,
      network: _network,
    );
  }

  @override
  void dispose() {
    ++_generation;
    _request?.cancel();
    _network.availabilityChanges?.removeListener(_sourceChanged);
    super.dispose();
  }
}

class _IwaraDetail extends BaseComicPage<IwaraVideo> {
  const _IwaraDetail(
      {required this.video,
      required this.fallbackCover,
      required this.detailTag,
      required this.opening,
      required this.onPlay,
      required this.onRefresh,
      required this.onTag,
      required this.network});

  final IwaraVideo video;
  final String? fallbackCover;
  final String detailTag;
  final bool opening;
  final Future<void> Function() onPlay;
  final Future<void> Function() onRefresh;
  final ValueChanged<IwaraLink> onTag;
  final IwaraNetwork network;

  @override
  String get title => video.title;
  @override
  bool get videoDetailLayout => true;
  @override
  String get tag => detailTag;
  @override
  String get id => video.id;
  @override
  String get sourceKey => iwaraKey;
  @override
  String get source => 'Iwara';
  @override
  String get downloadedId => 'iwara-${video.id}';
  @override
  String get url => video.publicUrl;
  @override
  String? get cover => video.poster.isNotEmpty
      ? video.poster
      : fallbackCover?.isNotEmpty == true
          ? fallbackCover
          : null;
  @override
  String? get subTitle => [
        if (video.author.isNotEmpty) video.author,
        if (video.views.isNotEmpty) '${'播放'.tl} ${video.views}',
        if (video.likes.isNotEmpty) '${'点赞'.tl} ${video.likes}',
        if (video.added.isNotEmpty) video.added,
      ].join(' · ');
  @override
  int? get pages => null;
  @override
  Map<String, String> get headers => iwaraImageHeaders;
  @override
  Map<String, List<String>>? get tags => video.tags.isEmpty
      ? null
      : {'标签': video.tags.map((link) => link.name).toList()};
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
  Future<Res<IwaraVideo>> loadData() async => Res(video);
  @override
  bool? get favoriteOnPlatformInitial => false;

  @override
  Future<bool> loadFavorite(IwaraVideo data) async {
    final local = (await LocalFavoritesManager()
            .find(data.id, const FavoriteType(iwaraSourceId)))
        .isNotEmpty;
    return local;
  }

  @override
  FavoriteItem toLocalFavoriteItem() =>
      FavoriteItem.fromBaseComic(video.toBrief());
  @override
  Widget? recommendationBuilder(IwaraVideo data) {
    if (data.related.isEmpty) return null;
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text('相关推荐'.tl,
                  style: Theme.of(context).textTheme.titleMedium))),
      SliverLayoutBuilder(builder: (context, constraints) {
        final columns = (constraints.crossAxisExtent / 260).floor().clamp(2, 5);
        final width =
            (constraints.crossAxisExtent - 32 - (columns - 1) * 16) / columns;
        return SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
                itemCount: data.related.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: width * 9 / 16 + 76,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 16),
                itemBuilder: (_, index) => IwaraVideoTile(
                    video: data.related[index], network: network)));
      }),
    ]);
  }

  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() {
    final manager = DownloadManager();
    final downloadId = 'iwara-${video.id}';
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
  void openFavoritePanel() => favoriteComic(FavoriteComicWidget(
        havePlatformFavorite: false,
        needLoadFolderData: false,
        folders: const {},
        localFavoriteItem: toLocalFavoriteItem(),
        setFavorite: (value) {
          if (favorite != value) {
            favorite = value;
            update();
          }
        },
        selectFolderCallback: (folder, type) async {
          await LocalFavoritesManager().addComic(folder, toLocalFavoriteItem());
          if (!favorite) {
            favorite = true;
            update();
          }
          return const Res(true);
        },
      ));

  @override
  void tapOnTag(String value, String key) {
    final link = video.tags.where((entry) => entry.name == value).firstOrNull;
    if (link != null) onTag(link);
  }

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      Wrap(
          spacing: 12,
          runSpacing: 8,
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          children: [
            FilledButton.icon(
                key: const Key('iwara-detail-play'),
                onPressed: opening || video.sources.isEmpty
                    ? null
                    : () => unawaited(onPlay()),
                icon: const Icon(Icons.play_arrow),
                label: Text(video.sources.isEmpty ? '暂无可用视频源'.tl : '播放'.tl)),
            IconButton(
                tooltip: '分享'.tl,
                icon: const Icon(Icons.share),
                onPressed: () => unawaited(
                    Share.share('${video.title}\n${video.publicUrl}'))),
            IconButton(
                tooltip: '收藏'.tl,
                onPressed: openFavoritePanel,
                icon: const Icon(Icons.collections_bookmark_outlined)),
            IconButton(
                key: const Key('iwara-download'),
                tooltip: '下载'.tl,
                onPressed: video.sources.isEmpty ? null : download,
                icon: const Icon(Icons.download_outlined)),
            IconButton(
                tooltip: '使用浏览器打开'.tl,
                icon: const Icon(Icons.open_in_new),
                onPressed: () => unawaited(launchUrl(Uri.parse(video.publicUrl),
                    mode: LaunchMode.externalApplication))),
          ]);

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    if (cover == null) return super.buildCover(context, logic, height, width);
    return GestureDetector(
        key: const Key('iwara-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) =>
                ShowImagePageWithHero(cover!, 'image$tag', headers: headers))),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
                width: width,
                height: height,
                child: Stack(fit: StackFit.expand, children: [
                  Hero(
                      tag: 'image$tag',
                      child: AnimatedImage(
                          image: CachedImageProvider(cover!, headers: headers),
                          fit: BoxFit.contain)),
                  Positioned(
                      left: 8,
                      top: 8,
                      child: IconButton.filledTonal(
                          key: const Key('iwara-cover-play'),
                          tooltip: '播放'.tl,
                          onPressed: opening || video.sources.isEmpty
                              ? null
                              : () => unawaited(onPlay()),
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget build(BuildContext context) =>
      StateBuilder<ComicPageLogic<IwaraVideo>>(
          tag: tag,
          init: ComicPageLogic<IwaraVideo>()..loading = false,
          builder: (logic) {
            logic.data = video;
            return Scaffold(
                body: RefreshIndicator(
                    onRefresh: onRefresh,
                    child: CustomScrollView(
                        controller: logic.controller,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverAppbar(title: const Text('Iwara'), actions: [
                            IconButton(
                                tooltip: '刷新'.tl,
                                icon: const Icon(Icons.refresh),
                                onPressed: opening
                                    ? null
                                    : () => unawaited(onRefresh())),
                            IconButton(
                                key: const Key('iwara-appbar-download'),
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

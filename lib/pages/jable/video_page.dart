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
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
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

R34WatchStore? _jableStore;
R34WatchStore get jableWatchStore {
  final path = '${App.dataPath}/jable_playback.json';
  if (_jableStore?.path != path) {
    _jableStore = R34WatchStore(path,
        validateId: isJableId, identity: (id) => normalizeJableId(id));
  }
  return _jableStore!;
}

void openJableVideoDetail(BuildContext context, JableVideoBrief video,
    {JableNetwork? network}) {
  network ??= JableNetwork();
  if (!network.isAvailable) return;
  final client = network;
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          JableVideoPage(id: video.id, cover: video.cover, network: client)));
}

Future<void> openJablePlayer(BuildContext context, JableVideo video,
    {JableNetwork? network, R34WatchStore? store}) async {
  store ??= jableWatchStore;
  final saved = await store.read(video.id);
  if (!context.mounted) return;
  final playback = R34Playback(
      id: video.id,
      network: network ?? JableNetwork(),
      // Jable serves a multi-file HLS playlist, which the single-file relay
      // cannot proxy; the native player requests it directly with site headers.
      directStream: true,
      streamHeaders: jableImageHeaders,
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
      Log.warning('Jable', 'Watch save failed: ${error.runtimeType}');
    }
  }
}

class JableVideoPage extends StatefulWidget {
  const JableVideoPage({required this.id, this.cover, this.network, super.key});

  final String id;
  final String? cover;
  final JableNetwork? network;

  @override
  State<JableVideoPage> createState() => _JableVideoPageState();
}

class _JableVideoPageState extends State<JableVideoPage> {
  final _tag = 'Jable detail ${Object().hashCode}';
  late final JableNetwork _network = widget.network ?? JableNetwork();
  CancelToken? _request;
  JableVideo? _video;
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
        _error = JableNetwork.unavailableMessage;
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
        Log.warning('Jable', 'History write failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _play() async {
    final video = _video;
    if (_opening || video == null || video.sources.isEmpty) return;
    setState(() => _opening = true);
    try {
      await openJablePlayer(context, video, network: _network);
    } catch (error) {
      Log.warning('Jable', 'Player open failed: ${error.runtimeType}');
      if (mounted) showToast(message: '播放器打开失败，请重试');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _openLink(JableLink link) async {
    final path = link.path;
    if (path.contains('/models/')) return;
    if (path.contains('/tags/')) {
      final match = RegExp(r'/tags/([^/]+)/?$').firstMatch(path);
      if (match == null) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => JableListPage(
                network: _network,
                path: '/tags/${match[1]}/',
                title: link.name,
                onOpenVideo: openJableVideoDetail,
              )));
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_video == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Jable')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : NetworkError(
                message: _error ?? '视频不可用',
                withAppbar: false,
                retry: _network.isAvailable ? () => unawaited(_load()) : null),
      );
    }
    return _JableDetail(
      video: _video!,
      fallbackCover: widget.cover,
      detailTag: _tag,
      opening: _opening,
      onPlay: _play,
      onRefresh: _load,
      onLink: _openLink,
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

class _JableDetail extends BaseComicPage<JableVideo> {
  const _JableDetail(
      {required this.video,
      required this.fallbackCover,
      required this.detailTag,
      required this.opening,
      required this.onPlay,
      required this.onRefresh,
      required this.onLink,
      required this.network});

  final JableVideo video;
  final String? fallbackCover;
  final String detailTag;
  final bool opening;
  final Future<void> Function() onPlay;
  final Future<void> Function() onRefresh;
  final ValueChanged<JableLink> onLink;
  final JableNetwork network;

  @override
  String get title => video.title;
  @override
  bool get videoDetailLayout => true;
  @override
  String get tag => detailTag;
  @override
  String get id => video.id;
  @override
  String get sourceKey => jableKey;
  @override
  String get source => 'Jable';
  @override
  String get downloadedId => 'jable-${video.id}';
  @override
  String get url => video.publicUrl;
  @override
  String? get cover => video.poster.isNotEmpty
      ? video.poster
      : fallbackCover?.isNotEmpty == true
          ? fallbackCover
          : null;
  @override
  String? get subTitle => video.subTitle;
  @override
  int? get pages => null;
  @override
  Map<String, String> get headers => jableImageHeaders;
  @override
  Map<String, List<String>> get tags => {
        if (video.performers.isNotEmpty)
          '女优': video.performers.map((link) => link.name).toList(),
        if (video.tags.isNotEmpty)
          '标签': video.tags.map((link) => link.name).toList(),
      };
  @override
  String? get introduction => null;
  @override
  Card? get uploaderInfo => null;
  @override
  EpsData? get eps => null;
  @override
  ThumbnailsData? get thumbnailsCreator => null;
  @override
  Future<Res<JableVideo>> loadData() async => Res(video);
  @override
  bool? get favoriteOnPlatformInitial => false;

  @override
  Future<bool> loadFavorite(JableVideo data) async {
    final local = (await LocalFavoritesManager()
            .find(data.id, const FavoriteType(jableSourceId)))
        .isNotEmpty;
    return local;
  }

  @override
  FavoriteItem toLocalFavoriteItem() =>
      FavoriteItem.fromBaseComic(video.toBrief());
  @override
  Widget? recommendationBuilder(JableVideo data) {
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
                itemBuilder: (_, index) => JableVideoTile(
                    video: data.related[index], network: network)));
      }),
    ]);
  }

  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() {
    final manager = DownloadManager();
    final downloadId = 'jable-${video.id}';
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
    final links = key == '女优' ? video.performers : video.tags;
    final link = links.where((entry) => entry.name == value).firstOrNull;
    if (link != null) onLink(link);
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
                key: const Key('jable-detail-play'),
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
                key: const Key('jable-download'),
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
        key: const Key('jable-cover'),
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
                          key: const Key('jable-cover-play'),
                          tooltip: '播放'.tl,
                          onPressed: opening || video.sources.isEmpty
                              ? null
                              : () => unawaited(onPlay()),
                          icon: const Icon(Icons.play_arrow)))
                ]))));
  }

  @override
  Widget build(BuildContext context) =>
      StateBuilder<ComicPageLogic<JableVideo>>(
          tag: tag,
          init: ComicPageLogic<JableVideo>()..loading = false,
          builder: (logic) {
            logic.data = video;
            return Scaffold(
                body: RefreshIndicator(
                    onRefresh: onRefresh,
                    child: CustomScrollView(
                        controller: logic.controller,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverAppbar(title: const Text('Jable'), actions: [
                            IconButton(
                                tooltip: '刷新'.tl,
                                icon: const Icon(Icons.refresh),
                                onPressed: opening
                                    ? null
                                    : () => unawaited(onRefresh())),
                            IconButton(
                                key: const Key('jable-appbar-download'),
                                tooltip: '下载'.tl,
                                onPressed: () => openDownloadManager(context),
                                icon: const Icon(Icons.download_outlined)),
                          ]),
                          buildComicInfo(logic, context),
                          buildTags(logic, context),
                          ...buildRecommendation(context),
                          SliverPadding(
                              padding: EdgeInsets.only(
                                  bottom: MediaQuery.paddingOf(context).bottom +
                                      24)),
                        ])));
          });
}

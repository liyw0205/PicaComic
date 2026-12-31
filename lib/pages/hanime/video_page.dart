import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/hanime_state.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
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
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/series_session.dart';

import 'package:pica_comic/tools/translations.dart';

import 'browse_page.dart';
import 'browser_host.dart';

/// Tests drive a fake VideoPlayerPlatform and do not need a local stream
/// relay HTTP server for each episode switch.
@visibleForTesting
bool hanimeDebugDirectStreamForTest = false;

class HanimeVideoPage extends StatelessWidget {
  const HanimeVideoPage(
      {required this.id, this.cover, this.network, super.key});
  final String id;
  final String? cover;
  final HanimeNetwork? network;

  @override
  Widget build(BuildContext context) {
    final client = network ?? HanimeNetwork();
    return VideoDetailShellPage<HanimeVideo, HanimeVideoBrief>(
      id: id,
      cover: cover,
      adapter: HanimeDetailAdapter(network: client, fallbackCover: cover),
    );
  }
}

class HanimeDetailAdapter
    extends VideoDetailAdapter<HanimeVideo, HanimeVideoBrief> {
  HanimeDetailAdapter({required this.network, this.fallbackCover});

  final HanimeNetwork network;
  final String? fallbackCover;
  bool _opening = false;
  bool? _artistSubscribed;
  bool _artistBusy = false;
  bool _artistProbed = false;
  void Function()? _onHostSetState;
  String? _tag;
  BuildContext? _pageContext;

  @override
  String get sourceName => 'Hanime';
  @override
  String get sourceKey => hanimeKey;
  @override
  String get downloadIdPrefix => 'hanime';
  @override
  String get appBarTitle => 'Hanime';
  @override
  String get logName => 'Hanime';
  @override
  String get keyPrefix => 'hanime';
  @override
  String get actionDownloadKey => 'hanime-download';
  @override
  String get detailCoverKey => 'hanime-cover';
  @override
  String get coverPlayKey => 'hanime-cover-play';
  @override
  Map<String, String> get imageHeaders => hanimeImageHeaders;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String? unavailableErrorMessage() => '漫画源已关闭或已变更';

  @override
  void attachHostState({
    required void Function() setStateCallback,
    required void Function(ComicPageLogic<dynamic> logic, bool value)
        updateFavoriteState,
  }) {
    _onHostSetState = setStateCallback;
  }

  @override
  Future<Res<HanimeVideo>> load(String id, CancelToken token) =>
      loadDetail(id, token);

  @override
  Future<Res<HanimeVideo>> loadDetail(String id, CancelToken token,
      {bool explicitRefresh = false}) async {
    if (!_networkAvailable()) {
      return const Res.error('漫画源已关闭或已变更');
    }
    final result = await network.getVideo(id, cancelToken: token);
    if (token.isCancelled) return const Res.error('漫画源已关闭或已变更');
    if (!result.error) {
      _artistSubscribed = result.data.artistSubscribed;
      if (result.data.artistSubscribed == null &&
          result.data.artistId != null &&
          network.source?.isLogin == true &&
          !_artistProbed) {
        _artistProbed = true;
        unawaited(_probeArtistSubscription(id, token));
      }
    }
    return result;
  }

  bool _networkAvailable() => network.isAvailable;

  Future<void> _probeArtistSubscription(
      String id, CancelToken token) async {
    final result = await network.getVideo(id, cancelToken: token);
    if (token.isCancelled || result.error || result.data.artistSubscribed == null) {
      return;
    }
    _artistSubscribed = result.data.artistSubscribed;
    _onHostSetState?.call();
  }

  @override
  void onRefresh() => network.dropReadCache();
  @override
  String idOf(HanimeVideo data) => data.id;
  @override
  String titleOf(HanimeVideo data) => data.title;
  @override
  String? coverOf(HanimeVideo data, String? fallbackCover) =>
      data.cover.isNotEmpty
          ? data.cover
          : fallbackCover?.isNotEmpty == true
              ? fallbackCover
              : null;
  @override
  String? subTitleOf(HanimeVideo data) =>
      data.subTitle.isEmpty ? null : data.subTitle;
  @override
  String urlOf(HanimeVideo data) => data.publicUrl;
  @override
  String? introductionOf(HanimeVideo data) =>
      data.description.isEmpty ? null : data.description;
  @override
  Map<String, List<String>>? tagsOf(HanimeVideo data) => {'标签': data.tags};
  @override
  String? tagDisplaySuffixOf(HanimeVideo data, String text, String key) {
    final count = key == '标签' ? data.tagCounts[text] : null;
    return count == null ? null : '($count)';
  }

  @override
  List<HanimeVideoBrief> relatedOf(HanimeVideo data) => const [];
  @override
  bool hasPlayableSources(HanimeVideo data) => data.sources.isNotEmpty;
  @override
  String relatedSectionTitle() => '相关推荐'.tl;
  @override
  Widget buildRelatedTile(HanimeVideoBrief item) =>
      HanimeTile(video: item, network: network);

  @override
  Widget? recommendationBuilder(HanimeVideo data, BuildContext context) {
    if (data.series.isEmpty && data.related.isEmpty) return null;
    return SliverMainAxisGroup(slivers: [
      if (data.series.isNotEmpty) _section(context, '系列剧集', data.series),
      if (data.related.isNotEmpty) _section(context, '相关推荐', data.related),
    ]);
  }

  Widget _section(
          BuildContext context, String title, List<HanimeVideoBrief> videos) =>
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
              sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisExtent: width * 9 / 16 + 110,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 16),
                  delegate: SliverChildBuilderDelegate(
                      (_, i) => HanimeTile(video: videos[i], network: network),
                      childCount: videos.length,
                      addAutomaticKeepAlives: false)));
        }),
      ]);

  @override
  Widget? subTitleWidgetOf(BuildContext context, HanimeVideo data) {
    _pageContext = context;
    final label =
        data.authorName.isNotEmpty ? data.authorName : data.subTitle;
    if (label.isEmpty) return null;
    final scheme = Theme.of(context).colorScheme;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(
        child: InkWell(
          key: const Key('hanime-author-subscribe'),
          onTap: () => unawaited(_toggleArtistSubscription(data)),
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(label,
                style: TextStyle(fontSize: 14, color: scheme.primary)),
          ),
        ),
      ),
      if (_artistSubscribed == true) ...[
        const SizedBox(width: 4),
        Icon(Icons.check_circle,
            key: const Key('hanime-author-subscribed-icon'),
            size: 16,
            color: scheme.primary),
      ] else if (_artistBusy) ...[
        const SizedBox(width: 6),
        const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2)),
      ],
    ]);
  }

  Future<void> _toggleArtistSubscription(HanimeVideo video) async {
    if (_artistBusy) return;
    if (network.source?.isLogin != true) {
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
      final ctx = _pageContext;
      if (ctx == null || !ctx.mounted) return;
      final confirmed = await showDialog<bool>(
        context: ctx,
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
      if (confirmed != true) return;
    }
    _artistBusy = true;
    _onHostSetState?.call();
    try {
      final result = await runHanimeFavoriteAction(() =>
          network.setArtistSubscribed(
              videoId: video.id, artistId: artistId, subscribed: target));
      if (result.error) {
        showToast(message: result.errorMessageWithoutNull);
      } else {
        _artistSubscribed = target;
        showToast(message: target ? '已关注作者' : '已取消关注');
      }
    } finally {
      _artistBusy = false;
      _onHostSetState?.call();
    }
  }

  @override
  void onTagTap(HanimeVideo data, String value, String key) {
    final ctx = _pageContext;
    if (ctx == null || !ctx.mounted) return;
    unawaited(Navigator.of(ctx).push(MaterialPageRoute<void>(
        builder: (_) => HanimeBrowsePage(tag: value, network: network))));
  }

  @override
  @override
  void wrapHostTag(String tag) => _tag = tag;
  @override
  void updatePageContext(BuildContext context) => _pageContext = context;

  @override
  bool? favoriteOnPlatformInitialOf(HanimeVideo data) =>
      data.isSaved;

  @override
  bool extraFavoriteOnLoad() => true;

  @override
  bool currentFavoriteOf(HanimeVideo data) => _lastFavoriteValue ||
      (network.source?.isLogin == true && data.isSaved);

  bool _localFavoriteCache = false;

  @override
  Future<bool>? loadFavoriteExtra(HanimeVideo data) async {
    var local = _localFavoriteCache;
    try {
      local = (await LocalFavoritesManager()
              .find(data.id, const FavoriteType(hanimeSourceId)))
          .isNotEmpty;
      _localFavoriteCache = local;
    } catch (_) {}
    final saved = _platformSaved(data);
    final fav = network.source?.isLogin == true ? saved || local : local;
    if (fav != _lastFavoriteValue) {
      _lastFavoriteValue = fav;
      _onHostSetState?.call();
    }
    return fav;
  }

  bool _lastFavoriteValue = false;

  bool _platformSaved(HanimeVideo data) {
    if (_tag != null) {
      final logic =
          StateController.findOrNull<ComicPageLogic<HanimeVideo>>(tag: _tag);
      if (logic?.favoriteOnPlatform != null) {
        return logic!.favoriteOnPlatform!;
      }
    }
    return data.isSaved;
  }

  @override
  Future<void> loadFavoriteInto(HanimeVideo data) async {}

  @override
  void openFavoritePanel(BuildContext context, HanimeVideo data,
      void Function(bool) updateFavorite) async {
    await _showFavorites(context, data, updateFavorite);
  }

  @override
  void onExternalFavoriteChanged(HanimeVideo data, bool value) {
    if (!value) {
      // setFavorite(false) inside FavoriteComicWidget means a folder was
      // unchecked; recompute platform state via logic below.
    }
  }

  Future<void> _showFavorites(BuildContext context, HanimeVideo data, void Function(bool) updateFavorite) async {
    try {
      _localFavoriteCache = (await LocalFavoritesManager().find(
              data.id, const FavoriteType(hanimeSourceId)))
          .isNotEmpty;
    } catch (_) {}
    if (!context.mounted) return;
    final loggedIn = network.source?.isLogin == true;
    final platformSaved = _platformSaved(data);
    final localItem = toFavoriteItem(data);
    try {
      showVideoFavoritePanel(
        context,
        FavoriteComicWidget(
          havePlatformFavorite: loggedIn,
          needLoadFolderData: false,
          folders: loggedIn ? const {'0': 'Hanime'} : const {},
          initialFolder: loggedIn && !platformSaved ? '0' : null,
          favoriteOnPlatform: loggedIn ? platformSaved : false,
          localFavoriteItem: localItem,
          setFavorite: (value) {
            _localFavoriteCache = value || (loggedIn && _platformSaved(data));
            updateFavorite(_localFavoriteCache);
          },
          cancelPlatformFavorite: loggedIn
              ? () async {
                  final result = await runHanimeFavoriteAction(
                      () => network.setSaved(data.id, saved: false));
                  if (!result.error) {
                    if (_tag != null) {
                      StateController.findOrNull<ComicPageLogic<HanimeVideo>>(
                              tag: _tag)
                          ?.favoriteOnPlatform = false;
                    }
                    final local = await LocalFavoritesManager().find(
                        data.id, const FavoriteType(hanimeSourceId));
                    _localFavoriteCache = local.isNotEmpty;
                    updateFavorite(_localFavoriteCache);
                  }
                  return result;
                }
              : null,
          selectFolderCallback: (folder, type) async {
            if (type == 0) {
              final result = await runHanimeFavoriteAction(
                  () => network.setSaved(data.id, saved: true));
              if (!result.error) {
                if (_tag != null) {
                  StateController.findOrNull<ComicPageLogic<HanimeVideo>>(
                          tag: _tag)
                      ?.favoriteOnPlatform = true;
                }
                _localFavoriteCache = true;
                updateFavorite(true);
              }
              return result;
            }
            await LocalFavoritesManager().addComic(folder, localItem);
            _localFavoriteCache = true;
            updateFavorite(true);
            return const Res(true);
          },
        ),
      );
    } catch (error) {
      Log.warning('Hanime', 'Favorite panel failed: ${error.runtimeType}');
      if (context.mounted) showToast(message: '本地收藏操作失败，请重试');
    }
  }

  @override
  bool isDownloaded(String downloadId) =>
      DownloadManager().isExists(downloadId);
  @override
  bool isDownloading(String downloadId) => DownloadManager()
      .downloading
      .any((item) => item.id == downloadId);
  @override
  bool enqueueDownload(HanimeVideo data) =>
      DownloadManager().addExtraVideoDownload(data);
  @override
  FavoriteItem toFavoriteItem(HanimeVideo data) => FavoriteItem(
      target: data.id,
      name: data.title,
      coverPath: data.cover,
      author: data.subTitle,
      type: const FavoriteType(hanimeSourceId),
      tags: data.tags);

  @override
  Widget wrapPage(BuildContext context, Widget child) =>
      HanimeBrowserHost(network: network, child: child);

  @override
  Future<void> openPlayer(BuildContext context, HanimeVideo video) async {
    if (_opening || video.sources.isEmpty || !_networkAvailable()) return;
    _opening = true;
    _onHostSetState?.call();
    R34Playback? playback;
    R34SeriesSession? session;
    final exited = Completer<bool>();
    try {
      final store = hanimeWatchStore;
      final saved = await store.read(video.id);
      if (!_networkAvailable()) return;
      R34Playback buildPlayback(PlayableVideo item, R34WatchState? state) =>
          R34Playback(
              id: item.id,
              network: network,
              directStream: hanimeDebugDirectStreamForTest,
              initialVideo: item,
              initialPosition: state?.resumePosition ?? Duration.zero,
              initialQuality: state?.quality ?? '',
              initialSpeed: state?.speed ?? 1);
      final engine = playback = R34Playback(
          id: video.id,
          network: network,
          initialPosition: saved?.resumePosition ?? Duration.zero,
          initialQuality: saved?.quality ?? '',
          initialSpeed: saved?.speed ?? 1);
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
          network: network,
          store: store,
          history: HistoryManager(),
          canAutoplay: () =>
              WidgetsBinding.instance.lifecycleState == null ||
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed,
          buildPlayback: buildPlayback);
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
      showToast(message: '播放器打开失败，请重试');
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
        Log.warning('Hanime',
            'Watch history write failed: ${error.runtimeType}');
      } finally {
        session?.dispose();
      }
      _opening = false;
      _onHostSetState?.call();
    }
  }
}

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/iwara/iwara_auth.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/tools/translations.dart';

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

class IwaraVideoPage extends StatelessWidget {
  const IwaraVideoPage({required this.id, this.cover, this.network, super.key});

  final String id;
  final String? cover;
  final IwaraNetwork? network;

  @override
  Widget build(BuildContext context) =>
      VideoDetailShellPage<IwaraVideo, IwaraVideoBrief>(
        id: id,
        cover: cover,
        adapter: IwaraDetailAdapter(network: network),
      );
}

class IwaraDetailAdapter
    extends VideoDetailAdapter<IwaraVideo, IwaraVideoBrief> {
  IwaraDetailAdapter({IwaraNetwork? network})
      : _network = network ?? IwaraNetwork();

  final IwaraNetwork _network;

  @override
  String get sourceName => 'Iwara';
  @override
  String get sourceKey => iwaraKey;
  @override
  String get downloadIdPrefix => 'iwara';
  @override
  String get appBarTitle => 'Iwara';
  @override
  String get logName => 'Iwara';
  @override
  Map<String, String> get imageHeaders => iwaraImageHeaders;

  @override
  Future<Res<IwaraVideo>> load(String id, CancelToken token) =>
      _network.getVideo(id, cancelToken: token);

  @override
  String idOf(IwaraVideo data) => data.id;
  @override
  String titleOf(IwaraVideo data) => data.title;
  @override
  String? coverOf(IwaraVideo data, String? fallbackCover) =>
      data.poster.isNotEmpty
          ? data.poster
          : fallbackCover?.isNotEmpty == true
              ? fallbackCover
              : null;
  @override
  String? subTitleOf(IwaraVideo data) => [
        if (data.author.isNotEmpty) data.author,
        if (data.views.isNotEmpty) '${'播放'.tl} ${data.views}',
        if (data.likes.isNotEmpty) '${'点赞'.tl} ${data.likes}',
        if (data.added.isNotEmpty) data.added,
      ].join(' · ');
  @override
  String urlOf(IwaraVideo data) => data.publicUrl;
  @override
  String? introductionOf(IwaraVideo data) =>
      data.description.isEmpty ? null : data.description;
  @override
  Map<String, List<String>>? tagsOf(IwaraVideo data) => data.tags.isEmpty
      ? null
      : {'标签': data.tags.map((link) => link.name).toList()};
  @override
  List<IwaraVideoBrief> relatedOf(IwaraVideo data) => data.related;
  @override
  bool hasPlayableSources(IwaraVideo data) => data.sources.isNotEmpty;
  @override
  String relatedSectionTitle() => '相关推荐'.tl;
  @override
  Widget buildRelatedTile(IwaraVideoBrief item) =>
      IwaraVideoTile(video: item, network: _network);

  @override
  void onTagTap(IwaraVideo data, String value, String key) {
    final link = data.tags.where((entry) => entry.name == value).firstOrNull;
    if (link == null) return;
    final match = RegExp(r'[?&]tags=([^&]+)').firstMatch(link.path);
    final tag = match == null ? link.name : Uri.decodeComponent(match[1]!);
    final navigator = App.navigatorKey.currentState;
    if (navigator == null) return;
    navigator.push(MaterialPageRoute<void>(
        builder: (_) => IwaraListPage(
              network: _network,
              tag: tag,
              title: '#$tag',
              onOpenVideo: openIwaraVideoDetail,
            )));
  }

  @override
  void openFavoritePanel(BuildContext context, IwaraVideo data,
      void Function(bool) updateFavorite) {
    final logged = IwaraAuth.instance.isLoggedIn;
    showVideoFavoritePanel(context, videoFavoriteWidget(
      localFavoriteItem: FavoriteItem.fromBaseComic(data.toBrief()),
      havePlatformFavorite: logged,
      favoriteOnPlatform: false,
      platformName: 'Iwara'.tl,
      setFavorite: updateFavorite,
      addPlatformFavorite: () =>
          IwaraAccountApi().setLiked(data.id, liked: true),
      cancelPlatformFavorite: () =>
          IwaraAccountApi().setLiked(data.id, liked: false),
    ));
  }

  @override
  bool isDownloaded(String downloadId) => false;
  @override
  bool isDownloading(String downloadId) => false;
  @override
  bool enqueueDownload(IwaraVideo data) =>
      DownloadManager().addExtraVideoDownload(data);
  @override
  FavoriteItem toFavoriteItem(IwaraVideo data) =>
      FavoriteItem.fromBaseComic(data.toBrief());
  @override
  Future<void> openPlayer(BuildContext context, IwaraVideo data) =>
      openIwaraPlayer(context, data, network: _network);
}

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/player_page.dart';
import 'package:pica_comic/pages/rule34video/viewing_session.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/tools/translations.dart';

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

class JableVideoPage extends StatelessWidget {
  const JableVideoPage({required this.id, this.cover, this.network, super.key});

  final String id;
  final String? cover;
  final JableNetwork? network;

  @override
  Widget build(BuildContext context) => VideoDetailShellPage<JableVideo, JableVideoBrief>(
        id: id,
        cover: cover,
        adapter: JableDetailAdapter(network: network),
      );
}

class JableDetailAdapter extends VideoDetailAdapter<JableVideo, JableVideoBrief> {
  JableDetailAdapter({JableNetwork? network})
      : _network = network ?? JableNetwork();

  final JableNetwork _network;

  @override
  String get sourceName => 'Jable';
  @override
  String get sourceKey => jableKey;
  @override
  String get downloadIdPrefix => 'jable';
  @override
  String get appBarTitle => 'Jable';
  @override
  String get logName => 'Jable';
  @override
  Map<String, String> get imageHeaders => jableImageHeaders;

  @override
  Future<Res<JableVideo>> load(String id, CancelToken token) =>
      _network.getVideo(id, cancelToken: token);

  @override
  String idOf(JableVideo data) => data.id;
  @override
  String titleOf(JableVideo data) => data.title;
  @override
  String? coverOf(JableVideo data, String? fallbackCover) => data.poster.isNotEmpty
      ? data.poster
      : fallbackCover?.isNotEmpty == true
          ? fallbackCover
          : null;
  @override
  String? subTitleOf(JableVideo data) => data.subTitle;
  @override
  String urlOf(JableVideo data) => data.publicUrl;
  @override
  String? introductionOf(JableVideo data) => null;
  @override
  Map<String, List<String>>? tagsOf(JableVideo data) => {
        if (data.performers.isNotEmpty)
          '女优': data.performers.map((link) => link.name).toList(),
        if (data.tags.isNotEmpty)
          '标签': data.tags.map((link) => link.name).toList(),
      };
  @override
  List<JableVideoBrief> relatedOf(JableVideo data) => data.related;
  @override
  bool hasPlayableSources(JableVideo data) => data.sources.isNotEmpty;
  @override
  String relatedSectionTitle() => '相关推荐'.tl;
  @override
  Widget buildRelatedTile(JableVideoBrief item) =>
      JableVideoTile(video: item, network: _network);

  @override
  void onTagTap(JableVideo data, String value, String key) {
    final links = key == '女优' ? data.performers : data.tags;
    final link = links.where((entry) => entry.name == value).firstOrNull;
    if (link == null) return;
    final match = RegExp(r'/tags/([^/]+)/?$').firstMatch(link.path);
    if (match == null) return;
    final navigator = App.navigatorKey.currentState;
    if (navigator == null) return;
    navigator.push(MaterialPageRoute<void>(
        builder: (_) => JableListPage(
              network: _network,
              path: '/tags/${match[1]}/',
              title: link.name,
              onOpenVideo: openJableVideoDetail,
            )));
  }

  @override
  void openFavoritePanel(BuildContext context, JableVideo data,
      void Function(bool) updateFavorite) {
    final item = FavoriteItem.fromBaseComic(data.toBrief());
    showVideoFavoritePanel(context, videoFavoriteWidget(
      localFavoriteItem: item,
      havePlatformFavorite: false,
      favoriteOnPlatform: false,
      platformName: 'Jable'.tl,
      setFavorite: updateFavorite,
    ));
  }

  @override
  bool isDownloaded(String downloadId) => false;
  @override
  bool isDownloading(String downloadId) => false;
  @override
  bool enqueueDownload(JableVideo data) =>
      DownloadManager().addExtraVideoDownload(data);
  @override
  FavoriteItem toFavoriteItem(JableVideo data) =>
      FavoriteItem.fromBaseComic(data.toBrief());
  @override
  Future<void> openPlayer(BuildContext context, JableVideo data) =>
      openJablePlayer(context, data, network: _network);
}

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/tools/translations.dart';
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
          initialPosition: saved?.position ?? Duration.zero,
          initialQuality: saved?.quality ?? '',
          initialSpeed: saved?.speed ?? 1);
  if (playback.id != video.id) {
    playback.dispose();
    throw ArgumentError('Playback identity does not match video');
  }
  final session = R34ViewingSession(video, store, HistoryManager());
  final exited = Completer<bool>();
  try {
    final route = Navigator.of(context).push(AppPageRoute<void>(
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
          throw StateError('Video unavailable');
        }
      }
      if (video == null || video.number != widget.id.split('/').first) {
        throw StateError('Video unavailable');
      }
      final favorite = await LocalFavoritesManager()
          .find(video.id, FavoriteType(rule34videoKey.hashCode));
      if (!_current(run)) return;
      await HistoryManager()
          .addBrowsingHistory(History.fromModel(model: video, ep: 0, page: 0));
      if (!_current(run)) return;
      setState(() {
        _downloaded = local;
        _saved = saved;
        _localCover = localCover;
        _video = video;
        _favorite = favorite.isNotEmpty;
        _quality = video!.sources.isEmpty
            ? local?.quality ?? ''
            : defaultR34Quality(video.sources);
        _loading = false;
      });
    } catch (error) {
      if (!_current(run)) return;
      Log.warning('Video', 'Detail load failed: ${error.runtimeType}');
      setState(() {
        _loading = false;
        _error = '视频加载失败';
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
        type: FavoriteType(rule34videoKey.hashCode),
        tags: [...video.artists, ...video.categories, ...video.tags]
            .map((link) => link.name)
            .toList());
    try {
      await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (sheetContext) => SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * 0.6,
              child: FavoriteComicWidget(
                  havePlatformFavorite: false,
                  needLoadFolderData: false,
                  localFavoriteItem: item,
                  selectFolderCallback: (folder, _) async {
                    await LocalFavoritesManager().addComic(folder, item);
                    return const Res(true);
                  },
                  setFavorite: (favorite) {
                    if (mounted) setState(() => _favorite = favorite);
                  })));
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

  Widget _links(String label, List<R34Link> links) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label.tl, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final link in links)
            ActionChip(
                label: Text(link.name),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
                onPressed: _online ? () => _category(link) : null),
        ]),
      ]));

  Widget _body() {
    final video = _video;
    if (video == null) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text((_error ?? '视频加载失败').tl),
        TextButton.icon(
            key: const Key('r34-detail-retry'),
            onPressed: () => unawaited(_load()),
            icon: const Icon(Icons.refresh),
            label: Text('重试'.tl)),
      ]));
    }
    final cover = video.poster.isEmpty ? widget.cover : video.poster;
    final ImageProvider? image;
    if (_localCover != null) {
      image = FileImage(_localCover!);
    } else if (_online && cover != null && cover.isNotEmpty) {
      image = CachedImageProvider(cover, headers: const {
        'User-Agent': webUA,
        'Referer': '${Rule34VideoNetwork.baseUrl}/',
      });
    } else {
      image = null;
    }
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      if (_loading) const LinearProgressIndicator(),
      if (_error != null)
        Padding(padding: const EdgeInsets.all(16), child: Text(_error!.tl)),
      if (image != null)
        Center(
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: AnimatedImage(
                        image: image,
                        fit: BoxFit.contain,
                        width: double.infinity,
                        height: double.infinity)))),
      Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(video.title, style: const TextStyle(fontSize: 22)),
                        const SizedBox(height: 8),
                        Text([
                          video.duration,
                          video.views,
                          video.added,
                          if (_downloaded != null) '已下载'.tl,
                        ].where((value) => value.isNotEmpty).join(' | ')),
                        const SizedBox(height: 16),
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          FilledButton.icon(
                              key: const Key('r34-detail-play'),
                              onPressed: _openingPlayer ||
                                      (!_online && _downloaded == null)
                                  ? null
                                  : () => unawaited(_play()),
                              icon: const Icon(Icons.play_arrow),
                              label: Text(_saved == null ||
                                      _saved!.position == Duration.zero ||
                                      _saved!.position >= _saved!.duration
                                  ? '播放'.tl
                                  : '${'继续播放'.tl} ${_time(_saved!.position)}')),
                          IconButton(
                              key: const Key('r34-detail-favorite'),
                              tooltip: (_favorite ? '已收藏' : '收藏').tl,
                              icon: Icon(_favorite
                                  ? Icons.bookmark
                                  : Icons.bookmark_border),
                              onPressed: _openingFavorites
                                  ? null
                                  : () => unawaited(_favorites())),
                          IconButton(
                              key: const Key('r34-detail-download'),
                              tooltip: '下载'.tl,
                              icon: const Icon(Icons.download_outlined),
                              onPressed: _online && video.sources.isNotEmpty
                                  ? _download
                                  : null),
                          if (_online)
                            IconButton(
                                tooltip: '刷新'.tl,
                                icon: const Icon(Icons.refresh),
                                onPressed:
                                    _loading ? null : () => unawaited(_load())),
                        ]),
                        if (video.sources.isNotEmpty)
                          DropdownButton<String>(
                              key: const Key('r34-download-quality'),
                              value: _quality,
                              isExpanded: true,
                              items: [
                                for (final source in video.sources)
                                  DropdownMenuItem(
                                      value: source.label,
                                      child:
                                          Text('${'下载'.tl} ${source.label}')),
                              ],
                              onChanged: (quality) {
                                if (quality != null) {
                                  setState(() => _quality = quality);
                                }
                              }),
                        if (video.uploader != null)
                          _links('上传者', [video.uploader!]),
                        if (video.artists.isNotEmpty)
                          _links('作者', video.artists),
                        if (video.categories.isNotEmpty)
                          _links('分类', video.categories),
                        if (video.tags.isNotEmpty) _links('标签', video.tags),
                      ])))),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Rule34Video'), actions: [
        IconButton(
            tooltip: '使用浏览器打开'.tl,
            icon: const Icon(Icons.open_in_new),
            onPressed: _openingLink ? null : () => unawaited(_external())),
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

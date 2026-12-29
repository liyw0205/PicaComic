import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/media.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/source_error_message.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';

import 'account.dart';
import 'browse_page.dart';
import 'language_button.dart';
import 'player_page.dart';
import 'tile.dart';
import 'rendered_detail.dart';
import 'offline_player.dart';

bool _isMissAvGifPreview(String? url, String? mimeType) {
  final mime = mimeType?.split(';').first.trim().toLowerCase();
  final path = Uri.tryParse(url ?? '')?.path.toLowerCase() ?? '';
  return mime == 'image/gif' || path.endsWith('.gif');
}

class MissAvVideoPage extends StatefulWidget {
  const MissAvVideoPage(
      {required this.id,
      this.cover,
      this.previewUrl,
      this.previewMimeType,
      this.network,
      this.downloaded,
      super.key});
  final String id;
  final String? cover, previewUrl, previewMimeType;
  final MissAvNetwork? network;
  final MissAvDownloadedVideo? downloaded;

  @override
  State<MissAvVideoPage> createState() => _MissAvVideoPageState();
}

class _MissAvVideoPageState extends State<MissAvVideoPage> {
  late MissAvNetwork _network = widget.network ?? MissAvNetwork();
  final String _detailTag = 'MissAV detail ${Object().hashCode}';
  MissAvVideo? _video;
  String? _error, _favoriteError;
  bool _loading = true, _saving = false, _favoriteAdded = false;
  int _generation = 0;
  CancelToken? _request;
  bool _rendered = false;
  MissAvDownloadedVideo? _downloaded;
  bool _previewing = false;
  CancelToken? _downloadRequest;
  bool _preparingDownload = false;
  String? _downloadError;

  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    if (widget.downloaded != null) {
      _downloaded = widget.downloaded;
      _video = widget.downloaded!.video;
      _loading = false;
    } else {
      unawaited(_load());
    }
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _request?.cancel();
    _downloadRequest?.cancel();
    if (mounted)
      setState(() {
        _loading = false;
        _error = '漫画源已关闭或已变更';
      });
  }

  @override
  void dispose() {
    ++_generation;
    _request?.cancel();
    _downloadRequest?.cancel();
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    if (!mounted || !_network.canRenewSession) return;
    setState(() {
      _network = _network.renewedSession();
      _saving = _favoriteAdded = false;
      _favoriteError = _error = null;
      _loading = false;
    });
    if (_video == null) unawaited(_load());
  }

  Future<void> _load() async {
    if (_saving || _preparingDownload) return;
    final run = ++_generation;
    await stopMissAvPreview();
    if (!mounted || run != _generation) return;
    _request?.cancel();
    _request = CancelToken();
    setState(() {
      _loading = true;
      _rendered = false;
      _previewing = false;
      _error = null;
      _favoriteAdded = false;
      _favoriteError = null;
    });
    if (_network.available &&
        _network.browserSessions != null &&
        _network.browserSessions!.forSource(_network.source!) == null) {
      setState(() => _rendered = true);
      return;
    }
    final result = await _network.getDetail(widget.id,
        cancelToken: _request, alternateNames: true);
    if (!mounted || run != _generation) return;
    setState(() {
      if (result.error) {
        // A cleared native WebView session need not work with Dio's TLS client.
        _rendered = _network.browserSessions != null &&
            result.errorMessage?.contains('CloudflareException:') == true;
        _loading = _rendered;
        _error = _rendered ? null : result.errorMessage;
      } else {
        _loading = false;
        _video = result.data;
      }
    });
    if (!result.error) await _recordBrowsing(result.data);
  }

  Future<void> _recordBrowsing(MissAvVideo video) async {
    if (_network.available && HistoryManager().isOpen) {
      try {
        await HistoryManager().addBrowsingHistory(
            History.fromModel(model: video.brief, ep: 0, page: 0));
      } catch (error) {
        Log.warning(
            'MissAV', 'Browsing history save failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _login() async {
    await loginMissAv(context, _network);
    if (mounted && _network.available) await _load();
  }

  Future<bool> _save() async {
    final video = _video;
    final itemId = video?.itemId;
    if (_saving || _favoriteAdded || itemId == null || !_network.available)
      return false;
    final run = _generation;
    setState(() {
      _saving = true;
      _favoriteError = null;
    });
    final result = await _network.addFavoriteFromDetail(
        itemId: itemId, referer: video!.url);
    if (!mounted || run != _generation) return false;
    setState(() {
      _saving = false;
      _favoriteAdded = !result.error;
      _favoriteError = result.errorMessage;
    });
    _syncDetailFavoriteFlag();
    return !result.error;
  }

  Future<bool> _removeSave() async {
    final video = _video;
    final itemId = video?.itemId;
    if (_saving || itemId == null || !_network.available) return false;
    setState(() => _saving = true);
    final result = await _network.removeFavoriteFromDetail(
        itemId: itemId, referer: video!.url);
    if (!mounted) return false;
    setState(() {
      _saving = false;
      if (!result.error) _favoriteAdded = false;
      _favoriteError = result.errorMessage;
    });
    await _syncDetailFavoriteFlag();
    return !result.error;
  }

  Future<void> _syncDetailFavoriteFlag() async {
    final video = _video;
    if (video == null) return;
    final local = await LocalFavoritesManager()
        .find(video.brief.id, const FavoriteType(missavSourceId));
    final value = _favoriteAdded || local.isNotEmpty;
    if (!mounted) return;
    final logic = StateController.findOrNull<ComicPageLogic<MissAvVideo>>(
        tag: _detailTag);
    if (logic != null && logic.favorite != value) {
      logic.favorite = value;
      logic.update();
    }
  }

  void _openFavoriteSheet(BuildContext sheetContext) {
    final video = _video;
    if (video == null) return;
    final item = FavoriteItem.fromBaseComic(video.brief);
    showVideoFavoritePanel(
        sheetContext,
        videoFavoriteWidget(
          localFavoriteItem: item,
          havePlatformFavorite: widget.downloaded == null &&
              video.itemId != null,
          favoriteOnPlatform: _favoriteAdded,
          platformName: 'MissAV',
          setFavorite: (value) {
            final logic =
                StateController.findOrNull<ComicPageLogic<MissAvVideo>>(
                    tag: _detailTag);
            if (logic != null && logic.favorite != value) {
              logic.favorite = value;
              logic.update();
            }
          },
          addPlatformFavorite: video.itemId == null
              ? null
              : () async {
                  final ok = await _save();
                  return ok
                      ? const Res(true)
                      : Res.error(_favoriteError ?? '网络收藏失败');
                },
          cancelPlatformFavorite: video.itemId == null
              ? null
              : () async {
                  final ok = await _removeSave();
                  return ok
                      ? const Res(true)
                      : Res.error(_favoriteError ?? '取消网络收藏失败');
                },
        ));
  }

  Future<void> _play() async {
    if (_video == null) return;
    final root = DownloadManager().path;
    if (_downloaded != null && root != null) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MissAvOfflinePlayer(
              path: _downloaded!.filePath(root), title: _video!.brief.title)));
      return;
    }
    if (!_network.available) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvPlayerPage(video: _video!, network: _network)));
  }

  Future<void> _download() async {
    if (!_network.available || _video == null || _preparingDownload) return;
    final run = _generation;
    final video = _video!;
    final manager = DownloadManager();
    LoadingDialogController? dialog;
    final token = _downloadRequest = CancelToken();
    setState(() {
      _preparingDownload = true;
      _downloadError = null;
    });
    try {
      await manager.init();
      if (!mounted ||
          run != _generation ||
          token.isCancelled ||
          !_network.available) return;
      final id = missAvDownloadId(video.brief.id);
      if (manager.isExists(id)) {
        final saved = await manager.getComicOrNull(id);
        if (!mounted || run != _generation || token.isCancelled) return;
        if (saved is MissAvDownloadedVideo) setState(() => _downloaded = saved);
        showToast(message: '已下载');
      } else if (manager.downloading.any((item) => item.id == id)) {
        if (manager.error && manager.downloading.first.id == id) {
          manager.start();
          showToast(message: '已重试下载');
        } else {
          showToast(message: '下载中');
        }
      } else {
        dialog = showLoadingDialog(context,
            message: '获取下载地址',
            barrierDismissible: false,
            onCancel: () => token.cancel());
        final media = await resolveMissAvMedia(_network, video.url, token);
        if (!mounted ||
            run != _generation ||
            token.isCancelled ||
            !_network.available) return;
        manager.addMissAvDownload(video, initialMediaUrl: media);
        showToast(message: '已加入下载队列');
      }
    } catch (error) {
      if (mounted && run == _generation && !token.isCancelled) {
        setState(() =>
            _downloadError = sourceFailureMessage(error, '下载地址获取失败，请重试'));
      }
    } finally {
      dialog?.close();
      if (mounted) setState(() => _preparingDownload = false);
    }
  }

  Future<void> _languageChanged(String value) async {
    if (_saving || _preparingDownload) return;
    await _network.setLanguage(value);
    if (mounted && _network.available) await _load();
  }

  @override
  Widget build(BuildContext context) => CloudflareScopeMarker.sources(
        {missavKey},
        child: _buildPage(context),
      );

  Widget _buildPage(BuildContext context) => Scaffold(
          body: Stack(children: [
        Positioned.fill(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Column(children: [
                        Expanded(
                            child: NetworkError(
                                message: _error!,
                                retry: _network.available ? _load : null)),
                        if (describeSourceFailure(null, detail: _error)
                                .action ==
                            SourceFailureAction.login)
                          TextButton.icon(
                              onPressed: _login,
                              icon: const Icon(Icons.login),
                              label: const Text('登录')),
                      ])
                    : _video == null
                        ? const SizedBox()
                        : _MissAvDetailContent(
                            tag: _detailTag,
                            recommendationKey:
                                ValueKey((_video!.url, _generation)),
                            video: _video!,
                            fallbackCover: widget.cover,
                            previewUrl: widget.previewUrl,
                            previewMimeType: widget.previewMimeType,
                            previewing: _previewing,
                            onTogglePreview: () =>
                                setState(() => _previewing = !_previewing),
                            network: _network,
                            onCloudflareVerified: _load,
                            favoriteAdded: _favoriteAdded,
                            favoriteError: _favoriteError,
                            saving: _saving,
                            onRefresh: _load,
                            onPlay: _play,
                            onSave: _save,
                            onCancelSave: _removeSave,
                            onOpenFavoritePanel: _openFavoriteSheet,
                            onDownload: _download,
                            preparingDownload: _preparingDownload,
                            downloadError: _downloadError,
                            localCover: _downloaded != null &&
                                    DownloadManager().path != null
                                ? File(
                                    '${DownloadManager().path}/${_downloaded!.directory}/cover.jpg')
                                : null,
                            offline: widget.downloaded != null,
                            onLogin: _login,
                            onLanguage: (value) =>
                                unawaited(_languageChanged(value)),
                            onLink: (link) => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                    builder: (_) => MissAvBrowsePage(
                                        path: link.url,
                                        title: link.bilingualName,
                                        rendered: true,
                                        network: _network))),
                          )),
        if (_rendered)
          Positioned.fill(
              child: MissAvRenderedDetail(
                  key: ValueKey((_generation, _network)),
                  id: widget.id,
                  network: _network,
                  onDetail: (video) {
                    setState(() {
                      _video = video;
                      _loading = false;
                      _error = null;
                    });
                    unawaited(_recordBrowsing(video));
                  },
                  onError: (error) => setState(() {
                        _loading = false;
                        _error = error;
                        _rendered = false;
                      }))),
      ]));
}

/// Reuse comic detail rendering; the parent retains request and mutation guards.
class _MissAvDetailContent extends BaseComicPage<MissAvVideo> {
  const _MissAvDetailContent(
      {required this.tag,
      required this.recommendationKey,
      required this.video,
      required this.network,
      required this.onCloudflareVerified,
      required this.onTogglePreview,
      required this.favoriteAdded,
      required this.favoriteError,
      required this.saving,
      required this.onRefresh,
      required this.onPlay,
      required this.onSave,
      required this.onCancelSave,
      required this.onOpenFavoritePanel,
      required this.onDownload,
      required this.onLogin,
      required this.onLanguage,
      required this.onLink,
      this.fallbackCover,
      this.previewUrl,
      this.previewMimeType,
      this.previewing = false,
      this.localCover,
      this.preparingDownload = false,
      this.downloadError,
      this.offline = false});

  @override
  final String tag;
  final MissAvVideo video;
  final Key recommendationKey;
  final MissAvNetwork network;
  final Future<void> Function() onCloudflareVerified;
  final String? fallbackCover, favoriteError;
  final String? previewUrl, previewMimeType;
  final bool previewing;
  final bool favoriteAdded;
  final bool saving;
  final bool preparingDownload;
  final String? downloadError;
  final bool offline;
  final File? localCover;
  final Future<void> Function() onRefresh,
      onPlay,
      onLogin,
      onDownload;
  final Future<bool> Function() onSave, onCancelSave;
  final void Function(BuildContext context) onOpenFavoritePanel;
  final VoidCallback onTogglePreview;
  final ValueChanged<String> onLanguage;
  final ValueChanged<MissAvLink> onLink;

  @override
  String get title => video.brief.title;
  @override
  bool get videoDetailLayout => true;
  @override
  String get id => video.brief.id;
  @override
  String get source => 'MissAV';
  @override
  String get sourceKey => missavKey;
  @override
  String get downloadedId => missAvDownloadId(id);
  @override
  String get url => video.url;
  @override
  String? get cover => video.brief.cover.isNotEmpty
      ? video.brief.cover
      : fallbackCover?.isNotEmpty == true
          ? fallbackCover
          : null;
  @override
  int? get pages => null;
  @override
  String get subTitle => [
        id.toUpperCase(),
        video.releaseDate,
        video.brief.duration
      ].where((s) => s.isNotEmpty).join(' | ');
  @override
  Map<String, List<String>> get tags => {
        for (final entry in MissAvSite.relationNames.entries)
          if (video.links.any((l) => l.kind == entry.key))
            entry.value: [
              for (final link in video.links.where((l) => l.kind == entry.key))
                link.bilingualName
            ],
        if (video.originalTitle.isNotEmpty)
          '原始标题 / Original title': [video.originalTitle],
      };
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
  Future<Res<MissAvVideo>> loadData() async => Res(video);
  @override
  Future<bool> loadFavorite(MissAvVideo data) async =>
      favoriteAdded ||
      (await LocalFavoritesManager()
              .find(data.brief.id, FavoriteType(missavSourceId)))
          .isNotEmpty;
  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() => unawaited(onDownload());
  @override
  void openFavoritePanel() {
    onOpenFavoritePanel(App.navigatorKey.currentContext ?? context);
  }

  @override
  FavoriteItem toLocalFavoriteItem() => FavoriteItem.fromBaseComic(video.brief);

  @override
  void tapOnTag(String value, String key) {
    final link = video.links
        .where((l) =>
            l.bilingualName == value && MissAvSite.relationNames[l.kind] == key)
        .firstOrNull;
    if (link != null) onLink(link);
  }

  @override
  Widget build(BuildContext context) =>
      StateBuilder<ComicPageLogic<MissAvVideo>>(
          tag: tag,
          init: ComicPageLogic<MissAvVideo>()..loading = false,
          builder: (logic) {
            logic.data = video;
            return RefreshIndicator(
                onRefresh: onRefresh,
                child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    controller: logic.controller,
                    slivers: [
                      SliverAppbar(title: Text(id.toUpperCase()), actions: [
                        if (!saving && !preparingDownload)
                          MissAvLanguageButton(
                              network: network, onChanged: onLanguage),
                        IconButton(
                            tooltip: '刷新',
                            onPressed: saving ||
                                    preparingDownload ||
                                    !network.available
                                ? null
                                : onRefresh,
                            icon: const Icon(Icons.refresh)),
                        IconButton(
                            key: const Key('missav-appbar-download'),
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
                              bottom:
                                  MediaQuery.paddingOf(context).bottom + 24)),
                    ]));
          });

  @override
  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    if (localCover?.existsSync() == true)
      return GestureDetector(
          key: const Key('missav-cover'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                  appBar: AppBar(title: const Text('图片')),
                  body: Center(
                      child:
                          InteractiveViewer(child: Image.file(localCover!)))))),
          child: SizedBox(
              width: width,
              height: height,
              child: VideoCover(
                  image: FileImage(localCover!), shrinkToFit: false)));
    if (offline) return SizedBox(width: width, height: height);
    if (cover == null) return super.buildCover(context, logic, height, width);
    final hasGifPreview = _isMissAvGifPreview(previewUrl, previewMimeType);
    return GestureDetector(
        key: const Key('missav-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(cover!, 'image$tag',
                headers: missAvImageHeaders))),
        child: SizedBox(
            width: width,
            height: height,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(fit: StackFit.expand, children: [
                  if (previewing && hasGifPreview)
                    VideoCover(
                        key: const Key('missav-cover-gif-preview'),
                        image: CachedImageProvider(previewUrl!,
                            headers: missAvImageHeaders),
                        shrinkToFit: false)
                  else
                    Hero(
                        tag: 'image$tag',
                        child: VideoCover(
                            image: CachedImageProvider(cover!,
                                headers: missAvImageHeaders),
                            shrinkToFit: false)),
                  if (hasGifPreview)
                    Positioned(
                        left: 4,
                        top: 4,
                        child: IconButton.filledTonal(
                            key: const Key('missav-cover-preview'),
                            tooltip: previewing ? '停止预览' : '播放预览',
                            onPressed: offline || !network.available
                                ? null
                                : onTogglePreview,
                            icon: Icon(
                                previewing ? Icons.stop : Icons.play_arrow)))
                ]))));
  }

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      Column(
          crossAxisAlignment:
              center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            VideoDetailActions(
                playKey: const Key('missav-play'),
                onPlay: onPlay,
                downloadKey: const Key('missav-download'),
                downloaded: offline,
                preparingDownload: preparingDownload,
                onDownload: offline || !network.available ? null : onDownload,
                favoriteKey: const Key('missav-favorite'),
                favoriteAdded: logic.favorite,
                saving: saving,
                onFavorite: () => onOpenFavoritePanel(context),
                shareKey: const Key('missav-share'),
                onShare: () => unawaited(
                    Share.share('${video.brief.title}\n${video.url}'))),
            if (downloadError != null)
              SizedBox(
                  height: 160,
                  child: NetworkError(
                      message: downloadError!,
                      withAppbar: false,
                      retry: onDownload)),
            if (favoriteError != null) ...[
              SizedBox(
                  height: 160,
                  child: NetworkError(
                      message: sourceFailureMessage(null, favoriteError),
                      withAppbar: false,
                      retry: null)),
              if (describeSourceFailure(null, detail: favoriteError).action ==
                  SourceFailureAction.login)
                TextButton.icon(
                    onPressed: onLogin,
                    icon: const Icon(Icons.login),
                    label: const Text('登录')),
            ],
          ]);

  @override
  Widget? recommendationBuilder(MissAvVideo data) => offline
      ? null
      : MissAvBrowseBody(
          key: recommendationKey,
          path: video.url,
          network: network,
          rendered: true,
          asSliver: true,
          excludeVideoId: video.brief.id,
          onCloudflareVerified: onCloudflareVerified,
          initialVideos: video.recommendations,
          fallbackTags: [
              ...video.links.where((l) => l.kind == 'genres'),
              ...video.links.where((l) => l.kind == 'tags'),
              ...video.links.where((l) => l.kind == 'series'),
              ...video.links.where((l) =>
                  l.kind != 'genres' && l.kind != 'tags' && l.kind != 'series'),
            ]);
}

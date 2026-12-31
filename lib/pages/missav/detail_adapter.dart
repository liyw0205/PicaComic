import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/media.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_error_message.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/show_image_page.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';

import 'account.dart';
import 'browse_page.dart';
import 'language_button.dart';
import 'offline_player.dart';
import 'player_page.dart';
import 'rendered_detail.dart';
import 'tile.dart';

bool _isMissAvGifPreview(String? url, String? mimeType) {
  final mime = mimeType?.split(';').first.trim().toLowerCase();
  final path = Uri.tryParse(url ?? '')?.path.toLowerCase() ?? '';
  return mime == 'image/gif' || path.endsWith('.gif');
}

/// MissAV detail adapter for [VideoDetailShellPage].
///
/// The shell owns the detail layout, loading/error states and favorite panel;
/// this adapter preserves MissAV's rendered-browser/CF transport, language
/// switching, cover previews and download preparation.
class MissAvDetailAdapter
    extends VideoDetailAdapter<MissAvVideo, MissAvVideoBrief> {
  MissAvDetailAdapter({
    required this.id,
    required MissAvNetwork network,
    this.cover,
    this.previewUrl,
    this.previewMimeType,
    MissAvDownloadedVideo? downloaded,
  })  : _network = network,
        downloaded = downloaded,
        _downloaded = downloaded,
        _video = downloaded?.video,
        _loading = downloaded == null,
        _rendered = false;

  final MissAvDownloadedVideo? downloaded;

  final String id;
  final String? cover, previewUrl, previewMimeType;
  final MissAvDownloadedVideo? _downloaded;
  MissAvNetwork _network;
  MissAvVideo? _video;
  String? _error, _favoriteError, _downloadError;
  bool _loading, _saving = false, _favoriteAdded = false;
  bool _rendered, _previewing = false, _preparingDownload = false;
  int _generation = 0;
  int _sessionEpoch = 0;
  CancelToken? _request, _downloadRequest;
  MissAvDownloadedVideo? _localDownload;
  void Function()? _onHostSetState;
  BuildContext? _pageContext;
  final _hosted = _HostedNotifier();
  ComicPageLogic<dynamic>? _favoriteLogic;

  static const _detailTag = 'MissAV detail';

  MissAvNetwork get network => _network;
  MissAvVideo? get video => _video;
  bool get loading => _loading;
  bool get isRendered => _rendered;
  String? get errorMessage => _error;
  File? get localCover {
    final saved = _localDownload;
    final root = DownloadManager().path;
    if (saved == null || root == null) return null;
    final file = File('$root/${saved.directory}/cover.jpg');
    return file.existsSync() ? file : null;
  }

  @override
  void attachHostState({
    required void Function() setStateCallback,
    required void Function(ComicPageLogic<dynamic> logic, bool value)
        updateFavoriteState,
  }) {
    _onHostSetState = setStateCallback;
    _favoriteLogic = null;
  }

  void _notify() {
    _hosted.notify();
    _onHostSetState?.call();
  }

  void _syncFavoriteFlag(bool value) {
    final logic = _favoriteLogic;
    if (logic != null && logic.favorite != value) {
      logic.favorite = value;
      logic.update();
    }
    _notify();
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _request?.cancel();
    _downloadRequest?.cancel();
    _loading = false;
    _error = '漫画源已关闭或已变更';
    _notify();
  }

  void start() {
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    _sessionEpoch = MissAvNetwork.sessionChanges.value;
    if (_video != null) {
      _rendered = _shouldUseRenderedTransport();
    } else {
      unawaited(_load());
    }
  }

  bool _shouldUseRenderedTransport() =>
      _downloaded == null &&
      _network.available &&
      _network.browserSessions != null &&
      _network.browserSessions!.forSource(_network.source!) == null;

  void dispose() {
    ++_generation;
    _request?.cancel();
    _downloadRequest?.cancel();
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    MissAvNetwork.missedSessionChanges.remove(_sessionEpoch);
  }

  void _sessionChanged() {
    if (_network.sessionEpoch != MissAvNetwork.sessionChanges.value) return;
    if (!_network.canRenewSession) {
      MissAvNetwork.missedSessionChanges.add(_sessionEpoch);
      return;
    }
    _network = _network.renewedSession();
    MissAvNetwork.missedSessionChanges.remove(_sessionEpoch);
    _sessionEpoch = MissAvNetwork.sessionChanges.value;
    _saving = _favoriteAdded = false;
    _favoriteError = _error = null;
    _loading = false;
    _notify();
    if (_video == null) unawaited(_load());
  }

  Future<void> _load() async {
    if (_saving || _preparingDownload) return;
    final run = ++_generation;
    await stopMissAvPreview();
    if (run != _generation) return;
    _request?.cancel();
    _request = CancelToken();
    _loading = true;
    _rendered = false;
    _previewing = false;
    _error = null;
    _favoriteAdded = false;
    _favoriteError = null;
    _notify();
    if (_shouldUseRenderedTransport()) {
      _rendered = true;
      _notify();
      return;
    }
    final result = await _network.getDetail(id,
        cancelToken: _request, alternateNames: true);
    if (run != _generation) return;
    if (result.error) {
      _rendered = _network.browserSessions != null &&
          result.errorMessage?.contains('CloudflareException:') == true;
      _loading = _rendered;
      _error = _rendered ? null : result.errorMessage;
    } else {
      _loading = false;
      _video = result.data;
    }
    _notify();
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

  Future<void> _login(BuildContext context) async {
    await loginMissAv(context, _network);
    if (_network.available) await _load();
  }

  Future<bool> _save() async {
    final video = _video;
    final itemId = video?.itemId;
    if (_saving || _favoriteAdded || itemId == null || !_network.available)
      return false;
    final run = _generation;
    _saving = true;
    _favoriteError = null;
    _notify();
    final result = await _network.addFavoriteFromDetail(
        itemId: itemId, referer: video!.url);
    if (run != _generation) return false;
    _saving = false;
    _favoriteAdded = !result.error;
    _favoriteError = result.errorMessage;
    _notify();
    await _syncDetailFavoriteFlag();
    return !result.error;
  }

  Future<bool> _removeSave() async {
    final video = _video;
    final itemId = video?.itemId;
    if (_saving || itemId == null || !_network.available) return false;
    _saving = true;
    _notify();
    final result = await _network.removeFavoriteFromDetail(
        itemId: itemId, referer: video!.url);
    _saving = false;
    if (!result.error) _favoriteAdded = false;
    _favoriteError = result.errorMessage;
    _notify();
    await _syncDetailFavoriteFlag();
    return !result.error;
  }

  Future<void> _syncDetailFavoriteFlag() async {
    final video = _video;
    if (video == null) return;
    final local = await LocalFavoritesManager()
        .find(video.brief.id, const FavoriteType(missavSourceId));
    _syncFavoriteFlag(_favoriteAdded || local.isNotEmpty);
  }

  Future<void> _download(BuildContext context) async {
    if (!_network.available || _video == null || _preparingDownload) return;
    final run = _generation;
    final video = _video!;
    final manager = DownloadManager();
    LoadingDialogController? dialog;
    final token = _downloadRequest = CancelToken();
    _preparingDownload = true;
    _downloadError = null;
    _notify();
    try {
      await manager.init();
      if (run != _generation || token.isCancelled || !_network.available)
        return;
      final downloadId = missAvDownloadId(video.brief.id);
      if (manager.isExists(downloadId)) {
        final saved = await manager.getComicOrNull(downloadId);
        if (run != _generation || token.isCancelled) return;
        if (saved is MissAvDownloadedVideo) _localDownload = saved;
        showToast(message: '已下载');
        _notify();
      } else if (manager.downloading.any((item) => item.id == downloadId)) {
        if (manager.error && manager.downloading.first.id == downloadId) {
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
        if (run != _generation || token.isCancelled || !_network.available) {
          return;
        }
        manager.addMissAvDownload(video, initialMediaUrl: media);
        showToast(message: '已加入下载队列');
      }
    } catch (error) {
      if (run == _generation && !token.isCancelled) {
        _downloadError = sourceFailureMessage(error, '下载地址获取失败，请重试');
        _notify();
      }
    } finally {
      dialog?.close();
      _preparingDownload = false;
      _notify();
    }
  }

  Future<void> _languageChanged(String value) async {
    if (_saving || _preparingDownload) return;
    await _network.setLanguage(value);
    if (_network.available) await _load();
  }

  void _openLink(BuildContext context, MissAvLink link) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvBrowsePage(
            path: link.url,
            title: link.bilingualName,
            rendered: true,
            network: _network)));
  }

  @override
  bool get managesOwnDetail => true;
  @override
  MissAvVideo? get hostedData => _video;
  @override
  String? get hostedError => _error;
  @override
  bool get hostedLoading => _loading;
  @override
  Listenable? get hostedChanges => _hosted;
  @override
  Future<void> retryHostedLoad() => _load();

  @override
  String get sourceName => 'MissAV';
  @override
  String get sourceKey => missavKey;
  @override
  String get downloadIdPrefix => 'missav';
  @override
  String get appBarTitle => 'MissAV';
  @override
  String get logName => 'MissAV';
  @override
  String get keyPrefix => 'missav';
  @override
  String get actionDownloadKey => 'missav-download';
  @override
  String get detailCoverKey => 'missav-cover';
  @override
  String get coverPlayKey => 'missav-cover-play';
  @override
  String get appBarDownloadKey => 'missav-appbar-download';
  @override
  String get actionPlayKey => 'missav-play';
  @override
  String get actionFavoriteKey => 'missav-favorite';
  @override
  String get actionShareKey => 'missav-share';
  @override
  Map<String, String> get imageHeaders => missAvImageHeaders;

  @override
  Listenable? get availabilityChanges =>
      _network.source?.requestEpoch ?? MissAvNetwork.sessionChanges;
  @override
  String? unavailableErrorMessage() => '漫画源已关闭或已变更';

  @override
  Object? get overlayKey => _rendered ? (_generation, _network) : null;

  @override
  Widget? buildOverlay({
    required VoidCallback onReload,
    required VoidCallback onInvalidate,
  }) {
    if (!_rendered) return null;
    return Positioned.fill(
        child: MissAvRenderedDetail(
            key: ValueKey((_generation, _network)),
            id: id,
            network: _network,
            onDetail: (video) {
              _video = video;
              _loading = false;
              _error = null;
              onReload();
              unawaited(_recordBrowsing(video));
            },
            onError: (error) {
              _loading = false;
              _error = error;
              _rendered = false;
              onInvalidate();
            }));
  }

  @override
  Future<Res<MissAvVideo>> load(String id, CancelToken token) async {
    final result =
        await _network.getDetail(id, cancelToken: token, alternateNames: true);
    if (!result.error) await _recordBrowsing(result.data);
    return result;
  }

  @override
  bool recordBrowsingHistory(MissAvVideo data) => false;

  @override
  String idOf(MissAvVideo data) => data.brief.id;
  @override
  String titleOf(MissAvVideo data) => data.brief.title;
  @override
  String? coverOf(MissAvVideo data, String? fallbackCover) =>
      data.brief.cover.isNotEmpty
          ? data.brief.cover
          : fallbackCover?.isNotEmpty == true
              ? fallbackCover
              : null;
  @override
  String? subTitleOf(MissAvVideo data) => [
        data.brief.id.toUpperCase(),
        data.releaseDate,
        data.brief.duration
      ].where((s) => s.isNotEmpty).join(' | ');
  @override
  String urlOf(MissAvVideo data) => data.url;
  @override
  String? introductionOf(MissAvVideo data) =>
      data.description.isEmpty ? null : data.description;
  @override
  Map<String, List<String>>? tagsOf(MissAvVideo data) => {
        for (final entry in MissAvSite.relationNames.entries)
          if (data.links.any((l) => l.kind == entry.key))
            entry.value: [
              for (final link in data.links.where((l) => l.kind == entry.key))
                link.bilingualName
            ],
        if (data.originalTitle.isNotEmpty)
          '原始标题 / Original title': [data.originalTitle],
      };
  @override
  bool hasPlayableSources(MissAvVideo data) => true;
  @override
  bool canPlay(MissAvVideo data) => true;
  @override
  bool canDownload(MissAvVideo data) =>
      _downloaded == null && _network.available;
  @override
  bool downloadEnabled(MissAvVideo data) =>
      !_preparingDownload && _network.available;
  @override
  bool isVideoDownloaded(MissAvVideo data) => _downloaded != null;
  @override
  String downloadIdOf(MissAvVideo data) => data.brief.id;
  @override
  bool isDownloaded(String downloadId) =>
      DownloadManager().isExists(downloadId);
  @override
  bool isDownloading(String downloadId) =>
      DownloadManager().downloading.any((item) => item.id == downloadId);
  @override
  bool enqueueDownload(MissAvVideo data) => false;
  @override
  List<MissAvVideoBrief> relatedOf(MissAvVideo data) => const [];
  @override
  String relatedSectionTitle() => '相关推荐';
  @override
  Widget buildRelatedTile(MissAvVideoBrief item) =>
      MissAvVideoCard(video: item, onOpen: () {});

  @override
  Future<void> openPlayer(BuildContext context, MissAvVideo data) async {
    final root = DownloadManager().path;
    if (_downloaded != null && root != null) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MissAvOfflinePlayer(
              path: downloaded!.filePath(root), title: data.brief.title)));
      return;
    }
    if (!_network.available) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvPlayerPage(video: data, network: _network)));
  }

  bool _favoriteLoaded = false;

  @override
  Future<void> loadFavoriteInto(MissAvVideo data) async {
    if (_favoriteLoaded) return;
    _favoriteLoaded = true;
    try {
      final local = await LocalFavoritesManager()
          .find(data.brief.id, const FavoriteType(missavSourceId));
      _favoriteLogic = StateController.findOrNull<ComicPageLogic<MissAvVideo>>(
          tag: 'detail ${_detailTag.hashCode}');
      _syncFavoriteFlag(_favoriteAdded || local.isNotEmpty);
    } catch (_) {
      // Local favorites database may not be initialized in lightweight hosts.
    }
  }

  @override
  void onExternalFavoriteChanged(MissAvVideo data, bool value) {
    _favoriteAdded = value;
  }

  @override
  void openFavoritePanel(BuildContext context, MissAvVideo data,
      void Function(bool) updateFavorite) {
    final item = FavoriteItem.fromBaseComic(data.brief);
    showVideoFavoritePanel(
        context,
        videoFavoriteWidget(
          localFavoriteItem: item,
          havePlatformFavorite: _downloaded == null && data.itemId != null,
          favoriteOnPlatform: _favoriteAdded,
          platformName: 'MissAV',
          setFavorite: updateFavorite,
          addPlatformFavorite: data.itemId == null
              ? null
              : () async {
                  final ok = await _save();
                  return ok
                      ? const Res(true)
                      : Res.error(_favoriteError ?? '网络收藏失败');
                },
          cancelPlatformFavorite: data.itemId == null
              ? null
              : () async {
                  final ok = await _removeSave();
                  return ok
                      ? const Res(true)
                      : Res.error(_favoriteError ?? '取消网络收藏失败');
                },
        ));
  }

  @override
  FavoriteItem toFavoriteItem(MissAvVideo data) =>
      FavoriteItem.fromBaseComic(data.brief);

  @override
  void updatePageContext(BuildContext context) {
    _pageContext = context;
  }

  @override
  void onTagTap(MissAvVideo data, String value, String key) {
    final link = data.links
        .where((l) =>
            l.bilingualName == value && MissAvSite.relationNames[l.kind] == key)
        .firstOrNull;
    if (link == null) return;
    final context = _pageContext?.mounted == true
        ? _pageContext
        : App.mainNavigatorKey?.currentContext ?? App.globalContext;
    if (context != null) _openLink(context, link);
  }

  @override
  Widget? recommendationBuilder(MissAvVideo data, BuildContext context) {
    if (_downloaded != null) return null;
    return MissAvBrowseBody(
      key: ValueKey((data.url, _generation)),
      path: data.url,
      network: _network,
      rendered: true,
      asSliver: true,
      excludeVideoId: data.brief.id,
      onCloudflareVerified: _load,
      initialVideos: data.recommendations,
      fallbackTags: [
        ...data.links.where((l) => l.kind == 'genres'),
        ...data.links.where((l) => l.kind == 'tags'),
        ...data.links.where((l) => l.kind == 'series'),
        ...data.links.where((l) =>
            l.kind != 'genres' && l.kind != 'tags' && l.kind != 'series'),
      ],
    );
  }

  @override
  List<Widget>? buildAppBarActions(
          Future<void> Function() refresh, bool busy) =>
      [
        if (!_saving && !_preparingDownload)
          MissAvLanguageButton(
              network: _network,
              onChanged: (value) => unawaited(_languageChanged(value))),
        IconButton(
            tooltip: '刷新',
            onPressed:
                busy || !_network.available ? null : () => unawaited(refresh()),
            icon: const Icon(Icons.refresh)),
        IconButton(
            key: const Key('missav-appbar-download'),
            tooltip: '下载',
            onPressed: () {
              final context = _pageContext?.mounted == true
                  ? _pageContext!
                  : App.globalContext ?? App.mainNavigatorKey?.currentContext;
              if (context != null) openDownloadManager(context);
            },
            icon: const Icon(Icons.download_outlined)),
      ];

  @override
  List<Widget> statusSlivers(MissAvVideo data) => [
        if (_downloadError != null)
          SliverToBoxAdapter(
              child: SizedBox(
                  height: 160,
                  child: NetworkError(
                      message: _downloadError!,
                      withAppbar: false,
                      retry: () => unawaited(_download(App.globalContext!))))),
        if (_favoriteError != null) ...[
          SliverToBoxAdapter(
              child: SizedBox(
                  height: 160,
                  child: NetworkError(
                      message: sourceFailureMessage(null, _favoriteError),
                      withAppbar: false,
                      retry: null))),
          if (describeSourceFailure(null, detail: _favoriteError).action ==
              SourceFailureAction.login)
            SliverToBoxAdapter(
                child: TextButton.icon(
                    onPressed: () => unawaited(_login(App.globalContext!)),
                    icon: const Icon(Icons.login),
                    label: const Text('登录'))),
        ],
      ];

  @override
  Widget? buildCustomError(
      BuildContext context, String? error, Future<void> Function() retry) {
    if (_error == null && _loading) return null;
    final message = _error ?? error;
    return Column(children: [
      Expanded(
          child: NetworkError(
              message: message ?? '视频加载失败',
              retry: _network.available ? () => unawaited(_load()) : null)),
      if (message != null &&
          describeSourceFailure(null, detail: message).action ==
              SourceFailureAction.login)
        TextButton.icon(
            onPressed: () => unawaited(_login(context)),
            icon: const Icon(Icons.login),
            label: const Text('登录')),
    ]);
  }

  @override
  Widget? buildCustomCover(BuildContext context, MissAvVideo data,
      double height, double width, String heroTag, VoidCallback? onPlay) {
    final local = localCover;
    if (local != null) {
      return GestureDetector(
          key: const Key('missav-cover'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                  appBar: AppBar(title: const Text('图片')),
                  body: Center(
                      child: InteractiveViewer(child: Image.file(local)))))),
          child: SizedBox(
              width: width,
              height: height,
              child: VideoCover(image: FileImage(local), shrinkToFit: false)));
    }
    if (_downloaded != null) return SizedBox(width: width, height: height);
    final url = coverOf(data, cover);
    if (url == null) return null;
    final hasGifPreview = _isMissAvGifPreview(previewUrl, previewMimeType);
    return GestureDetector(
        key: const Key('missav-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(url, heroTag,
                headers: missAvImageHeaders))),
        child: SizedBox(
            width: width,
            height: height,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(fit: StackFit.expand, children: [
                  if (_previewing && hasGifPreview)
                    VideoCover(
                        key: const Key('missav-cover-gif-preview'),
                        image: CachedImageProvider(previewUrl!,
                            headers: missAvImageHeaders),
                        shrinkToFit: false)
                  else
                    Hero(
                        tag: heroTag,
                        child: VideoCover(
                            image: CachedImageProvider(url,
                                headers: missAvImageHeaders),
                            shrinkToFit: false)),
                  if (hasGifPreview)
                    Positioned(
                        left: 4,
                        top: 4,
                        child: IconButton.filledTonal(
                            key: const Key('missav-cover-preview'),
                            tooltip: _previewing ? '停止预览' : '播放预览',
                            onPressed:
                                _downloaded != null || !_network.available
                                    ? null
                                    : () {
                                        _previewing = !_previewing;
                                        _notify();
                                      },
                            icon: Icon(
                                _previewing ? Icons.stop : Icons.play_arrow)))
                ]))));
  }

  @override
  Widget? buildCustomActions(BuildContext context, MissAvVideo data,
      bool center, void Function(void Function()) refreshPage) {
    return Column(
        crossAxisAlignment:
            center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          VideoDetailActions(
              playKey: const Key('missav-play'),
              onPlay: () => unawaited(openPlayer(context, data)),
              downloadKey: const Key('missav-download'),
              downloaded: _downloaded != null,
              preparingDownload: _preparingDownload,
              onDownload: canDownload(data) && downloadEnabled(data)
                  ? () => unawaited(_download(context))
                  : null,
              favoriteKey: const Key('missav-favorite'),
              favoriteAdded: _favoriteAdded,
              saving: _saving,
              onFavorite: () => openFavoritePanel(
                  context, data, (value) => _syncFavoriteFlag(value)),
              shareKey: const Key('missav-share'),
              onShare: () =>
                  unawaited(Share.share('${data.brief.title}\n${data.url}'))),
        ]);
  }
}

class _HostedNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

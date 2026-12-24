import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/media.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/pages/comic_page.dart';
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
  bool _verifyingCloudflare = false;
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

  Future<void> _verifyCloudflare() async {
    final challenge = CloudflareException.fromString(_error ?? '');
    if (challenge == null || _verifyingCloudflare) return;
    setState(() => _verifyingCloudflare = true);
    var verified = false;
    try {
      await passCloudflare(challenge, () => verified = true);
    } finally {
      if (mounted) setState(() => _verifyingCloudflare = false);
    }
    if (mounted && verified) await _load();
  }

  Future<void> _save() async {
    final video = _video;
    final itemId = video?.itemId;
    if (_saving || _favoriteAdded || itemId == null || !_network.available)
      return;
    final run = _generation;
    setState(() {
      _saving = true;
      _favoriteError = null;
    });
    final result = await _network.addFavoriteFromDetail(
        itemId: itemId, referer: video!.url);
    if (!mounted || run != _generation) return;
    setState(() {
      _saving = false;
      _favoriteAdded = !result.error;
      _favoriteError = result.errorMessage;
    });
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
        setState(() => _downloadError =
            error is CloudflareException ? error.toString() : '下载地址获取失败，请重试');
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
  Widget build(BuildContext context) => Scaffold(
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
                        if (_error!.toLowerCase().contains('login'))
                          TextButton.icon(
                              onPressed: _login,
                              icon: const Icon(Icons.login),
                              label: const Text('登录')),
                        if (CloudflareException.fromString(_error!) != null)
                          TextButton.icon(
                              onPressed: _verifyingCloudflare
                                  ? null
                                  : () => unawaited(_verifyCloudflare()),
                              icon: const Icon(Icons.verified_user_outlined),
                              label:
                                  Text(_verifyingCloudflare ? '正在验证' : '网页验证')),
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
  final Future<void> Function() onRefresh, onPlay, onSave, onLogin, onDownload;
  final VoidCallback onTogglePreview;
  final ValueChanged<String> onLanguage;
  final ValueChanged<MissAvLink> onLink;

  @override
  String get title => video.brief.title;
  @override
  bool get videoDetailLayout => true;
  @override
  double get videoCoverAspectRatio => 3 / 4;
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
  Future<bool> loadFavorite(MissAvVideo data) async => favoriteAdded;
  @override
  void read(History? history) => unawaited(onPlay());
  @override
  void download() => unawaited(onDownload());
  @override
  void openFavoritePanel() => unawaited(onSave());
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
              child: Stack(fit: StackFit.expand, children: [
                Image.file(localCover!, fit: BoxFit.contain),
              ])));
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
                    AnimatedImage(
                        key: const Key('missav-cover-gif-preview'),
                        image: CachedImageProvider(previewUrl!,
                            headers: missAvImageHeaders),
                        fit: BoxFit.contain)
                  else
                    Hero(
                        tag: 'image$tag',
                        child: AnimatedImage(
                            image: CachedImageProvider(cover!,
                                headers: missAvImageHeaders),
                            fit: BoxFit.contain)),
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
            Wrap(spacing: 8, children: [
              _action(context, favoriteAdded ? '已收藏' : '收藏',
                  key: const Key('missav-favorite'),
                  icon: favoriteAdded
                      ? Icons.collections_bookmark
                      : Icons.collections_bookmark_outlined,
                  busy: saving,
                  onTap:
                      saving || favoriteAdded || video.itemId == null || offline
                          ? null
                          : onSave),
              _action(context, '分享',
                  key: const Key('missav-share'),
                  icon: Icons.share,
                  onTap: () =>
                      Share.share('${video.brief.title}\n${video.url}')),
            ]),
            Wrap(spacing: 12, runSpacing: 8, children: [
              FilledButton.icon(
                  key: const Key('missav-play'),
                  onPressed: onPlay,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('播放')),
              OutlinedButton.icon(
                  key: const Key('missav-download'),
                  onPressed: offline || !network.available || preparingDownload
                      ? null
                      : onDownload,
                  icon: preparingDownload
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.download),
                  label: Text(offline ? '已下载' : '下载')),
            ]),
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
                      message: favoriteError!, withAppbar: false, retry: null)),
              if (favoriteError!.toLowerCase().contains('login'))
                TextButton.icon(
                    onPressed: onLogin,
                    icon: const Icon(Icons.login),
                    label: const Text('登录')),
            ],
          ]);

  Widget _action(BuildContext context, String label,
          {required Key key,
          required IconData icon,
          Future<dynamic> Function()? onTap,
          bool busy = false}) =>
      SizedBox(
          width: 64,
          height: 72,
          child: InkWell(
              key: key,
              onTap: onTap == null ? null : () => unawaited(onTap()),
              borderRadius: BorderRadius.circular(8),
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    busy
                        ? const SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(icon,
                            size: 24,
                            color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 8),
                    Text(label),
                  ])));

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

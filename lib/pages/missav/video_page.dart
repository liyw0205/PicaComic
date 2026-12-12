import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/show_image_page.dart';

import 'account.dart';
import 'browse_page.dart';
import 'language_button.dart';
import 'player_page.dart';
import 'tile.dart';

class MissAvVideoPage extends StatefulWidget {
  const MissAvVideoPage(
      {required this.id, this.cover, this.network, super.key});
  final String id;
  final String? cover;
  final MissAvNetwork? network;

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

  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    unawaited(_load());
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _request?.cancel();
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
    if (_saving) return;
    final run = ++_generation;
    await stopMissAvPreview();
    if (!mounted || run != _generation) return;
    _request?.cancel();
    _request = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
      _favoriteAdded = false;
      _favoriteError = null;
    });
    final result = await _network.getDetail(widget.id,
        cancelToken: _request, alternateNames: true);
    if (!mounted || run != _generation) return;
    setState(() {
      _loading = false;
      if (result.error) {
        _error = result.errorMessage;
      } else {
        _video = result.data;
      }
    });
    if (!result.error && _network.available && HistoryManager().isOpen) {
      try {
        await HistoryManager().addBrowsingHistory(
            History.fromModel(model: result.data.brief, ep: 0, page: 0));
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
    if (!_network.available || _video == null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvPlayerPage(video: _video!, network: _network)));
  }

  Future<void> _languageChanged(String value) async {
    if (_saving) return;
    await _network.setLanguage(value);
    if (mounted && _network.available) await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      body: _loading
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
                ])
              : _video == null
                  ? const SizedBox()
                  : _MissAvDetailContent(
                      tag: _detailTag,
                      recommendationKey: ValueKey((_video!.url, _generation)),
                      video: _video!,
                      fallbackCover: widget.cover,
                      network: _network,
                      favoriteAdded: _favoriteAdded,
                      favoriteError: _favoriteError,
                      saving: _saving,
                      onRefresh: _load,
                      onPlay: _play,
                      onSave: _save,
                      onLogin: _login,
                      onLanguage: (value) => unawaited(_languageChanged(value)),
                      onLink: (link) => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => MissAvBrowsePage(
                                  path: link.url,
                                  title: link.bilingualName,
                                  rendered: true,
                                  network: _network))),
                    ));
}

/// Reuse comic detail rendering; the parent retains request and mutation guards.
class _MissAvDetailContent extends BaseComicPage<MissAvVideo> {
  const _MissAvDetailContent(
      {required this.tag,
      required this.recommendationKey,
      required this.video,
      required this.network,
      required this.favoriteAdded,
      required this.favoriteError,
      required this.saving,
      required this.onRefresh,
      required this.onPlay,
      required this.onSave,
      required this.onLogin,
      required this.onLanguage,
      required this.onLink,
      this.fallbackCover});

  @override
  final String tag;
  final MissAvVideo video;
  final Key recommendationKey;
  final MissAvNetwork network;
  final String? fallbackCover, favoriteError;
  final bool favoriteAdded;
  final bool saving;
  final Future<void> Function() onRefresh, onPlay, onSave, onLogin;
  final ValueChanged<String> onLanguage;
  final ValueChanged<MissAvLink> onLink;

  @override
  String get title => video.brief.title;
  @override
  String get id => video.brief.id;
  @override
  String get source => 'MissAV';
  @override
  String get sourceKey => missavKey;
  @override
  String get downloadedId => 'missav:$id';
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
  void download() =>
      throw UnsupportedError('MissAV media download is unavailable');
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
                        if (!saving)
                          MissAvLanguageButton(
                              network: network, onChanged: onLanguage),
                        IconButton(
                            tooltip: '刷新',
                            onPressed:
                                saving || !network.available ? null : onRefresh,
                            icon: const Icon(Icons.refresh)),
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
    if (cover == null) return super.buildCover(context, logic, height, width);
    return GestureDetector(
        key: const Key('missav-cover'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ShowImagePageWithHero(cover!, 'image$tag',
                headers: missAvImageHeaders))),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
                width: width,
                height: height,
                child: Hero(
                    tag: 'image$tag',
                    child: AnimatedImage(
                        image: CachedImageProvider(cover!,
                            headers: missAvImageHeaders),
                        fit: BoxFit.contain)))));
  }

  @override
  Widget buildActions(
          ComicPageLogic logic, BuildContext context, bool center) =>
      Column(
          crossAxisAlignment:
              center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            Wrap(spacing: 12, runSpacing: 8, children: [
              FilledButton.icon(
                  key: const Key('missav-play'),
                  onPressed: onPlay,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('播放')),
              OutlinedButton.icon(
                  key: const Key('missav-favorite'),
                  onPressed: saving || favoriteAdded || video.itemId == null
                      ? null
                      : onSave,
                  icon: saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(favoriteAdded
                          ? Icons.bookmark
                          : Icons.bookmark_border),
                  label: Text(favoriteAdded ? '已收藏' : '收藏')),
            ]),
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

  @override
  Widget? recommendationBuilder(MissAvVideo data) => MissAvBrowseBody(
      key: recommendationKey,
      path: video.url,
      network: network,
      rendered: true,
      asSliver: true,
      excludeVideoId: video.brief.id,
      initialVideos: video.recommendations);
}

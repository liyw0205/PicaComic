import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';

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
  late final _network = widget.network ?? MissAvNetwork();
  final String _detailTag = 'MissAV detail ${Object().hashCode}';
  MissAvVideo? _video;
  MissAvFavoriteState? _favorite;
  String? _error, _favoriteError;
  bool _loading = true, _saving = false;
  int _generation = 0;
  CancelToken? _request;

  @override
  void initState() {
    super.initState();
    _network.source?.requestEpoch.addListener(_sourceChanged);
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
    super.dispose();
  }

  Future<void> _load() async {
    if (_saving) return;
    final run = ++_generation;
    _request?.cancel();
    _request = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
      _favorite = null;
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
    if (!result.error) await _readFavorite(run);
  }

  Future<void> _readFavorite(int run) async {
    final itemId = _video?.itemId;
    if (itemId == null) {
      if (mounted && run == _generation)
        setState(() => _favoriteError = '影片收藏标识未找到');
      return;
    }
    final result =
        await _network.getFavoriteState(itemId, cancelToken: _request);
    if (!mounted || run != _generation || !_network.available) return;
    setState(() {
      _favorite = result.dataOrNull;
      _favoriteError = result.errorMessage;
    });
  }

  Future<void> _login() async {
    await loginMissAv(context, _network);
    if (mounted && _network.available) await _load();
  }

  Future<void> _save() async {
    if (_saving || _favorite == null || !_network.available) return;
    if (!_favorite!.authenticated) {
      await _login();
      return;
    }
    final run = _generation;
    final target = !_favorite!.saved;
    setState(() {
      _saving = true;
      _favoriteError = null;
    });
    final result = await _network.mutateFavorite(_video!.url, target);
    if (!mounted || run != _generation) return;
    // Never optimistically publish a write whose independent readback failed.
    await _readFavorite(run);
    if (!mounted || run != _generation) return;
    setState(() {
      _saving = false;
      if (result.error) _favoriteError = result.errorMessage;
    });
  }

  Future<void> _play() async {
    if (!_network.available || _video == null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MissAvPlayerPage(video: _video!, network: _network)));
    if (mounted && _network.available) await _readFavorite(_generation);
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
                      video: _video!,
                      fallbackCover: widget.cover,
                      network: _network,
                      favoriteState: _favorite,
                      favoriteError: _favoriteError,
                      saving: _saving,
                      onRefresh: _load,
                      onPlay: _play,
                      onSave: _save,
                      onLogin: _login,
                      onReadFavorite: () => _readFavorite(_generation),
                      onLanguage: (value) => unawaited(_languageChanged(value)),
                      onLink: (link) => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => MissAvBrowsePage(
                                  path: link.url,
                                  title: link.bilingualName,
                                  network: _network))),
                    ));
}

/// Reuse comic detail rendering; the parent retains request and mutation guards.
class _MissAvDetailContent extends BaseComicPage<MissAvVideo> {
  const _MissAvDetailContent(
      {required this.tag,
      required this.video,
      required this.network,
      required this.favoriteState,
      required this.favoriteError,
      required this.saving,
      required this.onRefresh,
      required this.onPlay,
      required this.onSave,
      required this.onLogin,
      required this.onReadFavorite,
      required this.onLanguage,
      required this.onLink,
      this.fallbackCover});

  @override
  final String tag;
  final MissAvVideo video;
  final MissAvNetwork network;
  final String? fallbackCover, favoriteError;
  final MissAvFavoriteState? favoriteState;
  final bool saving;
  final Future<void> Function() onRefresh,
      onPlay,
      onSave,
      onLogin,
      onReadFavorite;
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
  Future<bool> loadFavorite(MissAvVideo data) async =>
      favoriteState?.saved ?? false;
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
    return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
            width: width,
            height: height,
            child: AnimatedImage(
                image: CachedImageProvider(cover!, headers: missAvImageHeaders),
                fit: BoxFit.contain)));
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
                  onPressed: saving || favoriteState == null ? null : onSave,
                  icon: saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(favoriteState?.saved == true
                          ? Icons.bookmark
                          : Icons.bookmark_border),
                  label: Text(favoriteState == null
                      ? '收藏状态'
                      : !favoriteState!.authenticated
                          ? '登录收藏'
                          : favoriteState!.saved
                              ? '取消收藏'
                              : '收藏')),
            ]),
            if (favoriteError != null) ...[
              SizedBox(
                  height: 160,
                  child: NetworkError(
                      message: favoriteError!,
                      withAppbar: false,
                      retry: saving || !network.available
                          ? null
                          : onReadFavorite)),
              if (favoriteError!.toLowerCase().contains('login'))
                TextButton.icon(
                    onPressed: onLogin,
                    icon: const Icon(Icons.login),
                    label: const Text('登录')),
            ],
          ]);

  @override
  Widget? recommendationBuilder(MissAvVideo data) =>
      video.recommendations.isEmpty
          ? null
          : SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: MissAvGrid(videos: video.recommendations));
}

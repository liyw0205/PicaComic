import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';

import 'account.dart';
import 'browse_page.dart';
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
    final result = await _network.getDetail(widget.id, cancelToken: _request);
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

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return Scaffold(
      appBar: AppBar(
          title: Text(video?.brief.id.toUpperCase() ?? 'MissAV'),
          actions: [
            IconButton(
                tooltip: '刷新',
                onPressed: _saving || !_network.available ? null : _load,
                icon: const Icon(Icons.refresh)),
          ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Column(children: [
                  Expanded(
                      child: NetworkError(
                          message: _error!,
                          retry: _network.available ? _load : null,
                          withAppbar: false)),
                  if (_error!.toLowerCase().contains('login'))
                    TextButton.icon(
                        onPressed: _login,
                        icon: const Icon(Icons.login),
                        label: const Text('登录')),
                ])
              : video == null
                  ? const SizedBox()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: CustomScrollView(slivers: [
                        SliverToBoxAdapter(
                            child: Center(
                                child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 960),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          AspectRatio(
                                              aspectRatio: 16 / 9,
                                              child: Stack(
                                                  fit: StackFit.expand,
                                                  children: [
                                                    ColoredBox(
                                                        color: Colors.black,
                                                        child: video.brief.cover
                                                                    .isEmpty &&
                                                                (widget.cover
                                                                        ?.isEmpty ??
                                                                    true)
                                                            ? const Icon(
                                                                Icons
                                                                    .movie_outlined,
                                                                color: Colors
                                                                    .white54,
                                                                size: 48)
                                                            : AnimatedImage(
                                                                image: CachedImageProvider(
                                                                    video
                                                                            .brief
                                                                            .cover
                                                                            .isEmpty
                                                                        ? widget
                                                                            .cover!
                                                                        : video
                                                                            .brief
                                                                            .cover,
                                                                    headers:
                                                                        missAvImageHeaders),
                                                                fit: BoxFit
                                                                    .contain)),
                                                    Center(
                                                        child: IconButton.filled(
                                                            key: const Key(
                                                                'missav-play'),
                                                            tooltip: '播放',
                                                            iconSize: 40,
                                                            onPressed: _play,
                                                            icon: const Icon(Icons
                                                                .play_arrow))),
                                                  ])),
                                          Padding(
                                              padding: const EdgeInsets.all(16),
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    SelectableText(
                                                        video.brief.title,
                                                        style: Theme.of(context)
                                                            .textTheme
                                                            .titleLarge),
                                                    const SizedBox(height: 8),
                                                    Text([
                                                      video.brief.id
                                                          .toUpperCase(),
                                                      video.releaseDate,
                                                      video.brief.duration
                                                    ]
                                                        .where(
                                                            (s) => s.isNotEmpty)
                                                        .join(' | ')),
                                                    const SizedBox(height: 16),
                                                    Wrap(
                                                        spacing: 12,
                                                        runSpacing: 8,
                                                        children: [
                                                          FilledButton.icon(
                                                              onPressed: _play,
                                                              icon: const Icon(
                                                                  Icons
                                                                      .play_arrow),
                                                              label: const Text(
                                                                  '播放')),
                                                          OutlinedButton.icon(
                                                              key: const Key(
                                                                  'missav-favorite'),
                                                              onPressed: _saving ||
                                                                      _favorite ==
                                                                          null
                                                                  ? null
                                                                  : _save,
                                                              icon: _saving
                                                                  ? const SizedBox
                                                                      .square(
                                                                      dimension:
                                                                          18,
                                                                      child: CircularProgressIndicator(
                                                                          strokeWidth:
                                                                              2))
                                                                  : Icon(_favorite
                                                                              ?.saved ==
                                                                          true
                                                                      ? Icons
                                                                          .bookmark
                                                                      : Icons
                                                                          .bookmark_border),
                                                              label: Text(_favorite ==
                                                                      null
                                                                  ? '收藏状态加载中'
                                                                  : !_favorite!
                                                                          .authenticated
                                                                      ? '登录收藏'
                                                                      : _favorite!
                                                                              .saved
                                                                          ? '取消收藏'
                                                                          : '收藏')),
                                                        ]),
                                                    if (_favoriteError != null)
                                                      Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  top: 12),
                                                          child: Column(
                                                              crossAxisAlignment:
                                                                  CrossAxisAlignment
                                                                      .start,
                                                              children: [
                                                                SizedBox(
                                                                    height: 160,
                                                                    child: NetworkError(
                                                                        message:
                                                                            _favoriteError!,
                                                                        withAppbar:
                                                                            false,
                                                                        retry: _saving || !_network.available
                                                                            ? null
                                                                            : () =>
                                                                                unawaited(_readFavorite(_generation)))),
                                                                if (_favoriteError!
                                                                        .contains(
                                                                            'Login') ||
                                                                    _favoriteError!
                                                                        .contains(
                                                                            'login'))
                                                                  TextButton.icon(
                                                                      onPressed:
                                                                          _login,
                                                                      icon: const Icon(
                                                                          Icons
                                                                              .login),
                                                                      label: const Text(
                                                                          '登录')),
                                                              ])),
                                                    if (video.links.isNotEmpty)
                                                      Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  top: 16),
                                                          child: Wrap(
                                                              spacing: 8,
                                                              runSpacing: 8,
                                                              children: [
                                                                for (final link
                                                                    in video
                                                                        .links)
                                                                  ActionChip(
                                                                      avatar: Icon(
                                                                          link.kind == 'actresses'
                                                                              ? Icons
                                                                                  .person_outline
                                                                              : Icons
                                                                                  .label_outline,
                                                                          size:
                                                                              18),
                                                                      label: Text(link
                                                                          .name),
                                                                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                                                                          builder: (_) => MissAvBrowsePage(
                                                                              path: link.url,
                                                                              title: link.name,
                                                                              network: _network)))),
                                                              ])),
                                                    if (video
                                                        .description.isNotEmpty)
                                                      Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  top: 16),
                                                          child: Text(video
                                                              .description)),
                                                    if (video.recommendations
                                                        .isNotEmpty)
                                                      Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  top: 24),
                                                          child: Text('相关影片',
                                                              style: Theme.of(
                                                                      context)
                                                                  .textTheme
                                                                  .titleMedium)),
                                                  ])),
                                        ])))),
                        SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                            sliver: MissAvGrid(videos: video.recommendations)),
                      ])),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';
import 'package:pica_comic/pages/accounts_page.dart';
import 'package:pica_comic/tools/translations.dart';

/// Two-tab wrapper for video sources that support network favorites and a
/// "following authors latest uploads" feed:
///   - 网络收藏: the standard [NetworkFavoritePage] for the source.
///   - 关注推送: videos from followed/subscribed authors (requires login).
class VideoFavoriteFeedPage extends StatefulWidget {
  const VideoFavoriteFeedPage({
    required this.sourceKey,
    required this.feedLoader,
    this.isLoggedIn,
    this.listenable,
    this.initialTab = 0,
    super.key,
  });

  final String sourceKey;
  final Future<Res<List<BaseComic>>> Function(int page) feedLoader;
  final bool Function()? isLoggedIn;
  final Listenable? listenable;
  final int initialTab;

  @override
  State<VideoFavoriteFeedPage> createState() => _VideoFavoriteFeedPageState();
}

class _VideoFavoriteFeedPageState extends State<VideoFavoriteFeedPage> {
  late int _tab;

  bool get _loggedIn =>
      widget.isLoggedIn?.call() ??
      ComicSource.find(widget.sourceKey)?.isLogin == true;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 1);
    widget.listenable?.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant VideoFavoriteFeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable?.removeListener(_changed);
      widget.listenable?.addListener(_changed);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.listenable?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final data = ComicSource.find(widget.sourceKey)?.favoriteData;
    return CloudflareScopeMarker.sources(
      {widget.sourceKey},
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(children: [
                  Text(data?.title.tl ?? widget.sourceKey,
                      style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  if (!_loggedIn)
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                              builder: (_) => const AccountsPage())),
                      icon: const Icon(Icons.login, size: 16),
                      label:
                          Text('去登录'.tl, style: const TextStyle(fontSize: 12)),
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: 0, label: Text('网络收藏'.tl)),
                    ButtonSegment(value: 1, label: Text('关注推送'.tl)),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (s) => setState(() => _tab = s.single),
                ),
              ),
              const SizedBox(height: 8),
              Divider(height: 1, thickness: 0.6, color: colors.outlineVariant),
              Expanded(
                child: _tab == 0
                    ? (data == null
                        ? const Center(child: Text('暂不可用'))
                        : NetworkFavoritePage.content(data))
                    : (_loggedIn
                        ? _FeedGrid(
                            loader: widget.feedLoader,
                            sourceKey: widget.sourceKey)
                        : _LoginPrompt(
                            onLogin: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                    builder: (_) => const AccountsPage())),
                          )),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LoginPrompt extends StatelessWidget {
  const _LoginPrompt({required this.onLogin});

  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.notifications_paused_outlined, size: 44),
          const SizedBox(height: 12),
          Text('登录后可查看关注作者的最新作品'.tl),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onLogin,
            icon: const Icon(Icons.login),
            label: Text('去登录'.tl),
          ),
        ]),
      );
}

class _FeedGrid extends StatefulWidget {
  const _FeedGrid({required this.loader, required this.sourceKey});

  final Future<Res<List<BaseComic>>> Function(int page) loader;
  final String sourceKey;

  @override
  State<_FeedGrid> createState() => _FeedGridState();
}

class _FeedGridState extends State<_FeedGrid> {
  final _items = <BaseComic>[];
  final _scroll = ScrollController();
  bool _loading = false;
  bool _end = false;
  String? _error;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadNext();
  }

  void _onScroll() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 300 &&
        !_loading &&
        !_end) {
      _loadNext();
    }
  }

  Future<void> _loadNext() async {
    if (_loading || _end) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await widget.loader(_page + 1);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error) {
        _error = res.errorMessage ?? 'Network Error';
        return;
      }
      final seen = _items.map((e) => e.id).toSet();
      for (final item in res.data) {
        if (seen.add(item.id)) _items.add(item);
      }
      _page++;
      if (res.data.isEmpty ||
          (res.subData is int && _page >= (res.subData as int))) {
        _end = true;
      }
    });
  }

  Future<void> _refresh() async {
    setState(() {
      _items.clear();
      _page = 0;
      _end = false;
      _error = null;
    });
    await _loadNext();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverGrid(
            gridDelegate:
                SliverGridDelegateWithComics.forSource(widget.sourceKey),
            delegate: SliverChildBuilderDelegate(
              (context, index) =>
                  buildComicTile(context, _items[index], widget.sourceKey),
              childCount: _items.length,
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: _error != null
                    ? SizedBox(
                        height: 180,
                        child: NetworkError(
                            message: sourceFailureMessage(null, _error),
                            retry: _loadNext,
                            withAppbar: false))
                    : _loading
                        ? const CircularProgressIndicator()
                        : _end
                            ? Text(
                                _items.isEmpty ? '暂无关注作者的新作品'.tl : '没有更多内容'.tl)
                            : TextButton(
                                onPressed: _loadNext, child: Text('加载更多'.tl)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

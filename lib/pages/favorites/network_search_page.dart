import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/tools/translations.dart';

import 'network_favorites_searcher.dart';
import 'random_favorite.dart';

class NetworkFavoriteSearchPage extends StatefulWidget {
  const NetworkFavoriteSearchPage(this.data, this.sourceKey, this.folderName,
      {this.folderId, super.key});

  final FavoriteData data;
  final String sourceKey;
  final String folderName;
  final String? folderId;

  @override
  State<NetworkFavoriteSearchPage> createState() =>
      _NetworkFavoriteSearchState();
}

class _NetworkFavoriteSearchState extends State<NetworkFavoriteSearchPage> {
  NetworkFavoritesSearcher? searcher;
  String keyword = '';
  bool pausedForEmptyInput = false;
  bool get siteSearch => widget.data.searchFavorites != null;

  void change(String value) {
    final trimmed = value.trim();
    if (trimmed == keyword) return;
    setState(() {
      keyword = trimmed;
      if (siteSearch) {
        searcher?.dispose();
        searcher = null;
      }
    });
    if (!siteSearch) {
      if (keyword.isEmpty) {
        pausedForEmptyInput = searcher?.isLoading == true;
        searcher?.stop();
      } else if (searcher == null) {
        submit(value);
      } else if (pausedForEmptyInput) {
        pausedForEmptyInput = false;
        searcher?.resume();
      }
    }
  }

  void submit(String value) {
    final query = value.trim();
    if (query.isEmpty || searcher != null) return;
    final loader = widget.data.searchFavorites?.call(query, widget.folderId) ??
        (page) => widget.data.loadComic(page, widget.folderId);
    searcher = NetworkFavoritesSearcher(
      loadPage: loader,
      onePageAtATime: siteSearch,
      onChange: () => setState(() {}),
    );
    searcher!.start();
  }

  Widget? progressAction(NetworkFavoritesSearcher task) {
    if (task.hasError) {
      return IconButton(
          tooltip: '重试'.tl,
          icon: const Icon(Icons.refresh),
          onPressed: task.retry);
    }
    if (task.isLoading) {
      return IconButton(
          tooltip: '停止'.tl, icon: const Icon(Icons.stop), onPressed: task.stop);
    }
    if (task.isStopped) {
      return IconButton(
          tooltip: (siteSearch ? '下一页' : '继续').tl,
          icon: Icon(siteSearch ? Icons.navigate_next : Icons.play_arrow),
          onPressed: task.resume);
    }
    return null;
  }

  @override
  void dispose() {
    searcher?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final task = searcher;
    final matches = task == null || keyword.isEmpty
        ? const <BaseComic>[]
        : siteSearch
            ? task.comics
            : task.filter(keyword);
    final visible = appdata.appSettings.fullyHideBlockedWorks
        ? matches.where((c) => isBlocked(c) == null).toList()
        : matches;
    return CloudflareScopeMarker.sources(
      {widget.sourceKey},
      child: Scaffold(
        appBar: AppBar(
          title: TextField(
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              border: InputBorder.none,
              hintText: '在 @folder 中搜索'.tlParams({'folder': widget.folderName}),
            ),
            onChanged: change,
            onSubmitted: submit,
          ),
          actions: [
            if (siteSearch && task == null)
              IconButton(
                tooltip: '搜索'.tl,
                icon: const Icon(Icons.search),
                onPressed: keyword.isEmpty ? null : () => submit(keyword),
              ),
            IconButton(
              tooltip: '从搜索结果随机打开'.tl,
              icon: const Icon(Icons.shuffle),
              onPressed: visible.isEmpty
                  ? null
                  : () => openRandomFavorite(
                      context, networkFavoritePicks(widget.sourceKey, visible)),
            ),
          ],
        ),
        body: Column(children: [
          if (task != null && keyword.isNotEmpty)
            ListTile(
              dense: true,
              title: Text('已查 @pages 页，@count 个结果'.tlParams({
                'pages': task.totalPages == null
                    ? '${task.loadedPages}'
                    : '${task.loadedPages}/${task.totalPages}',
                'count': '${visible.length}',
              })),
              subtitle: task.hasError
                  ? InlineError(task.errorMessage!)
                  : task.reachedPageLimit
                      ? Text('已达到搜索页数上限'.tl)
                      : null,
              trailing: progressAction(task),
            ),
          if (task?.isLoading == true && keyword.isNotEmpty)
            const LinearProgressIndicator(),
          Expanded(
            child: visible.isEmpty && task?.isDone == true && keyword.isNotEmpty
                ? Center(child: Text('没有找到'.tl))
                : GridView.builder(
                    key: ValueKey(siteSearch ? keyword : widget.folderId),
                    gridDelegate: SliverGridDelegateWithComics.forSource(
                        widget.sourceKey,
                        textScale:
                            MediaQuery.textScalerOf(context).scale(14) / 14),
                    itemCount: visible.length,
                    itemBuilder: (context, i) =>
                        buildComicTile(context, visible[i], widget.sourceKey),
                  ),
          ),
        ]),
      ),
    );
  }
}

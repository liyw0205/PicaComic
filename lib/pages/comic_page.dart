import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/comment.dart';
import 'package:pica_comic/components/chapter_read_editor.dart';
import 'package:pica_comic/components/chapter_download_panel.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/comment_snapshots/adapters.dart';
import 'package:pica_comic/foundation/comment_snapshots/capture.dart';
import 'package:pica_comic/foundation/comment_snapshots/models.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/stack.dart' as stack;
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/tags_translation.dart';
import 'package:pica_comic/pages/favorites/reading_mark_editor.dart';
import 'package:pica_comic/tools/translations.dart';
import 'show_image_page.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shimmer_animation/shimmer_animation.dart';
import 'dart:math' as math;

class ComicPage extends StatelessWidget {
  const ComicPage({
    super.key,
    required this.sourceKey,
    required this.id,
    this.cover,
  });

  final String sourceKey;

  final String id;

  final String? cover;

  @override
  Widget build(BuildContext context) {
    var comicSource = ComicSource.find(sourceKey);
    if (comicSource?.comicPageBuilder != null) {
      return CloudflareScopeMarker.sources(
        {sourceKey},
        child: comicSource!.comicPageBuilder!(context, id, cover),
      );
    }
    return _ComicPageImpl(
      sourceKey: sourceKey,
      id: id,
      comicCover: cover,
    );
  }
}

class _ComicPageImpl extends BaseComicPage<ComicInfoData> {
  const _ComicPageImpl(
      {required this.sourceKey, required this.id, this.comicCover});

  @override
  final String sourceKey;

  @override
  final String id;

  final String? comicCover;

  @override
  String? get cover => comicCover ?? data?.cover;

  @override
  Widget build(BuildContext context) => CloudflareScopeMarker.sources(
        {sourceKey},
        child: super.build(context),
      );

  @override
  void download() {
    unawaited(_downloadWithErrorHandling());
  }

  Future<void> _downloadWithErrorHandling() async {
    try {
      await _download();
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "UI",
          "Failed to prepare comic download: ${safeNetworkError(error)}\n$stack");
      if (App.globalContext?.mounted == true) {
        showToast(message: '无法读取下载状态，请重试'.tl);
      }
    }
  }

  Future<void> _download() async {
    final pageLogic =
        StateController.findOrNull<ComicPageLogic<ComicInfoData>>(tag: tag);
    final comic = pageLogic?.data;
    if (pageLogic == null || pageLogic.isDisposed || comic == null) return;
    final manager = DownloadManager();
    final source = ComicSource.find(sourceKey);
    if (source == null || comic.sourceKey != sourceKey || comic.comicId != id) {
      return;
    }
    final snapshot = ComicInfoData.fromJson(comic.toJson());
    final downloadId = manager.generateId(sourceKey, id);
    final eps = comic.chapters?.isNotEmpty == true
        ? comic.chapters!.values.toList()
        : null;
    for (var i in DownloadManager().downloading) {
      if (i.id == downloadId) {
        showToast(message: "下载中".tl);
        return;
      }
    }
    if (eps == null) {
      if (manager.isExists(downloadId)) {
        showToast(message: "已下载".tl);
        return;
      }
      if (manager.addCustomDownload(snapshot, [0])) {
        App.globalBack();
        showToast(message: "已加入下载队列".tl);
      }
      return;
    }
    if (pageLogic.isDisposed ||
        !identical(pageLogic.data, comic) ||
        App.globalContext?.mounted != true) {
      return;
    }
    final chapters = snapshot.chapters!;
    await showChapterDownloadPanel(
        App.globalContext!,
        ChapterDownloadPanel(
          chapters: chapters.values.toList(),
          scope: CustomReadingData(id, snapshot.title, source, chapters)
              .chapterReadScope,
          downloadId: downloadId,
          isCurrent: () =>
              !pageLogic.isDisposed &&
              identical(pageLogic.data, comic) &&
              identical(ComicSource.find(sourceKey), source) &&
              listEquals(
                  comic.chapters?.keys.toList(), chapters.keys.toList()) &&
              listEquals(
                  comic.chapters?.values.toList(), chapters.values.toList()),
          loadDownloaded: () async {
            if (!manager.isExists(downloadId)) return [];
            final stored = await manager.getComicOrNull(downloadId);
            if (stored is! CustomDownloadedItem ||
                stored.sourceKey != sourceKey ||
                stored.comicId != id) {
              throw StateError('Downloaded comic identity mismatch');
            }
            return refreshCustomDownloadedChapters(stored, chapters)
                .downloadedEps;
          },
          enqueue: (indexes) => manager.addCustomDownload(snapshot, indexes),
        ));
  }

  @override
  EpsData? get eps {
    if (data!.chapters != null && data!.chapters!.isNotEmpty) {
      return EpsData(
        data!.chapters!.values.toList(),
        (ep) => unawaited(_openEpisode(ep)),
      );
    }
    return null;
  }

  @override
  String? get introduction => data!.description;

  ComicSource? get comicSource => ComicSource.find(sourceKey);

  @override
  Future<Res<ComicInfoData>> loadData() async {
    if (comicSource == null) throw "Comic Source Not Found";
    var res = await comicSource!.loadComicInfo!(id);
    return res;
  }

  @override
  Future<bool> loadFavorite(ComicInfoData data) async {
    return data.isFavorite == true ||
        (await LocalFavoritesManager()
                .find(id, FavoriteType(sourceKey.hashCode)))
            .isNotEmpty;
  }

  @override
  int? get pages => data?.pages;

  @override
  ReadingData? get translationBook => data == null
      ? null
      : CustomReadingData(data!.target, data!.title,
          ComicSource.find(sourceKey), data!.chapters,
          sourceKeyOverride: sourceKey);

  @override
  void read(History? history) {
    unawaited(_read(history));
  }

  @override
  void onThumbnailTapped(int index) {
    final pageLogic =
        StateController.findOrNull<ComicPageLogic<ComicInfoData>>(tag: tag);
    if (pageLogic == null || pageLogic.isDisposed || pageLogic.loading) return;
    unawaited(_read(pageLogic.history, initialPage: index + 1));
  }

  Future<void> _openEpisode(int ep) async {
    final pageLogic =
        StateController.findOrNull<ComicPageLogic<ComicInfoData>>(tag: tag);
    final comic = pageLogic?.data;
    if (pageLogic == null || pageLogic.isDisposed || comic == null) return;
    final generation = pageLogic._requestGeneration;
    try {
      await History.findOrCreate(comic);
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "UI",
          "Failed to save comic reading history: ${safeNetworkError(error)}\n$stack");
      return;
    }
    if (pageLogic.isDisposed ||
        generation != pageLogic._requestGeneration ||
        !identical(pageLogic.data, comic) ||
        App.globalContext?.mounted != true) {
      return;
    }
    App.globalTo(
      () => ComicReadingPage(
        CustomReadingData(
          comic.target,
          comic.title,
          ComicSource.find(sourceKey)!,
          comic.chapters,
        ),
        0,
        ep + 1,
      ),
    );
  }

  Future<void> _read(History? history, {int? initialPage}) async {
    final pageLogic =
        StateController.findOrNull<ComicPageLogic<ComicInfoData>>(tag: tag);
    final comic = pageLogic?.data;
    if (pageLogic == null || pageLogic.isDisposed || comic == null) return;
    final generation = pageLogic._requestGeneration;
    final History currentHistory;
    try {
      currentHistory = await History.createIfNull(history, comic);
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "UI",
          "Failed to save comic reading history: ${safeNetworkError(error)}\n$stack");
      return;
    }
    if (pageLogic.isDisposed ||
        generation != pageLogic._requestGeneration ||
        !identical(pageLogic.data, comic) ||
        App.globalContext?.mounted != true) {
      return;
    }
    App.globalTo(
      () => ComicReadingPage(
        CustomReadingData(
          comic.target,
          comic.title,
          ComicSource.find(sourceKey)!,
          comic.chapters,
        ),
        initialPage ?? currentHistory.page,
        currentHistory.ep,
      ),
    );
  }

  @override
  Widget? recommendationBuilder(ComicInfoData data) {
    if (data.suggestions == null) return null;

    return SliverGridComics(comics: data.suggestions!, sourceKey: sourceKey);
  }

  @override
  String get source => comicSource!.name;

  @override
  String get tag => "$key comic page with id: $id";

  @override
  Map<String, List<String>>? get tags => data!.tags;

  @override
  void tapOnTag(String tag, String key) {
    context.to(
      () => SearchResultPage(
        keyword: tag,
        options: const [],
        sourceKey: sourceKey,
      ),
    );
  }

  @override
  ThumbnailsData? get thumbnailsCreator {
    if (data!.thumbnails == null && data!.thumbnailLoader == null) return null;

    return ThumbnailsData(
        data!.thumbnails ?? [],
        (page) =>
            data!.thumbnailLoader?.call(id, page) ??
            Future.value(const Res.error("")),
        data!.thumbnailMaxPage);
  }

  @override
  Widget thumbnailImageBuilder(int index, String imageUrl) {
    return Image(
      image: StreamImageProvider(
          () => ImageManager().getCustomThumbnail(imageUrl, sourceKey),
          imageUrl),
      fit: BoxFit.contain,
      errorBuilder: (context, s, d) => const Icon(Icons.error),
    );
  }

  @override
  String? get title => data?.title;

  @override
  String? get subTitle => data?.subTitle;

  @override
  FavoriteItem toLocalFavoriteItem() {
    var tags = <String>[];
    data!.tags.forEach((key, value) => tags.addAll(value));
    return FavoriteItem.fromBaseComic(CustomComic(data!.title,
        data!.subTitle ?? "", data!.cover, id, tags, "", sourceKey));
  }

  @override
  Card? get uploaderInfo => null;

  @override
  bool? get favoriteOnPlatformInitial => data?.isFavorite;

  ComicPageLogic<ComicInfoData> get logic =>
      StateController.find<ComicPageLogic<ComicInfoData>>(tag: tag);

  @override
  void openFavoritePanel() {
    favoriteComic(FavoriteComicWidget(
      havePlatformFavorite:
          comicSource!.favoriteData != null && comicSource!.isLogin,
      needLoadFolderData: comicSource!.favoriteData?.multiFolder ?? false,
      multiFolder: comicSource!.favoriteData?.multiFolder ?? false,
      folders: {
        if (!(comicSource!.favoriteData?.multiFolder ?? false))
          '0': comicSource!.name
      },
      foldersLoader: comicSource?.favoriteData?.loadFolders == null
          ? null
          : () => comicSource!.favoriteData!.loadFolders!(data!.comicId),
      initialFolder: comicSource!.favoriteData != null &&
              !(comicSource!.favoriteData?.multiFolder ?? false)
          ? '0'
          : null,
      localFavoriteItem: toLocalFavoriteItem(),
      setFavorite: (b) {
        if (favorite != b) {
          favorite = b;
          update();
        }
      },
      favoriteOnPlatform: logic.favoriteOnPlatform,
      selectFolderCallback: (folder, type) async {
        if (type == 1) {
          await LocalFavoritesManager().addComic(folder, toLocalFavoriteItem());
          return const Res(true);
        } else {
          var res = await comicSource!.favoriteData!.addOrDelFavorite!(
              id, folder, true);
          if (!comicSource!.favoriteData!.multiFolder && res.success) {
            logic.favoriteOnPlatform = true;
            update();
          }
          return res;
        }
      },
      cancelPlatformFavorite: () async {
        var res =
            await comicSource!.favoriteData!.addOrDelFavorite!(id, '0', false);
        if (res.success) {
          logic.favoriteOnPlatform = false;
        }
        return res;
      },
      cancelPlatformFavoriteWithFolder: (folder) {
        return comicSource!.favoriteData!.addOrDelFavorite!(id, folder, false);
      },
    ));
  }

  @override
  ActionFunc? get openComments => comicSource!.commentsLoader != null
      ? () {
          showSideBar(
              App.globalContext!,
              SourceCommentsPage(
                comicId: data!.comicId,
                subId: data!.subId,
                source: comicSource!,
              ),
              title: "评论".tl);
        }
      : null;

  @override
  String get downloadedId => downloadManager.generateId(comicSource!.key, id);
}

class SourceCommentsPage extends StatefulWidget {
  const SourceCommentsPage({
    required this.comicId,
    required this.source,
    this.subId,
    this.replyId,
    this.isCurrent,
    super.key,
  }) : chapterId = null;

  const SourceCommentsPage.chapter({
    required this.comicId,
    required this.source,
    required String chapterId,
    this.replyId,
    this.isCurrent,
    super.key,
  })  : chapterId = chapterId,
        subId = null;

  final String comicId;
  final String? subId;
  final String? chapterId;

  final ComicSource source;

  final String? replyId;
  final bool Function()? isCurrent;

  bool get _isCurrent =>
      identical(ComicSource.find(source.key), source) &&
      (isCurrent?.call() ?? true);

  static const _staleMessage = '评论来源或章节已变化，请重新打开';

  Future<Res<List<Comment>>> _load(int page) async {
    if (!_isCurrent) return const Res.error(_staleMessage);
    final chapter = chapterId;
    final result = chapter != null
        ? await source.chapterCommentsLoader!(comicId, chapter, page, replyId)
        : await source.commentsLoader!(comicId, subId, page, replyId);
    return _isCurrent ? result : const Res.error(_staleMessage);
  }

  bool get _canSend => chapterId != null
      ? source.sendChapterCommentFunc != null
      : source.sendCommentFunc != null;

  Future<Res<bool>> _send(String content) async {
    if (!_isCurrent) return const Res.error(_staleMessage);
    final chapter = chapterId;
    final result = chapter != null
        ? await source.sendChapterCommentFunc!(
            comicId, chapter, content, replyId)
        : await source.sendCommentFunc!(comicId, subId, content, replyId);
    return _isCurrent ? result : const Res.error(_staleMessage);
  }

  SourceCommentsPage _reply(String id) => chapterId != null
      ? SourceCommentsPage.chapter(
          comicId: comicId,
          chapterId: chapterId!,
          source: source,
          replyId: id,
          isCurrent: isCurrent,
        )
      : SourceCommentsPage(
          comicId: comicId,
          subId: subId,
          source: source,
          replyId: id,
          isCurrent: isCurrent,
        );

  @override
  State<SourceCommentsPage> createState() => _SourceCommentsPageState();
}

class _SourceCommentsPageState extends State<SourceCommentsPage> {
  final _snapshots = CommentSnapshotCapture();
  bool _loading = true;
  bool _loadingInitial = false;
  bool _loadingMore = false;
  int _generation = 0;
  List<Comment>? _comments;
  String? _error;
  String? _paginationError;
  int _page = 1;
  int? maxPage;
  var controller = TextEditingController();
  final _scrollController = ScrollController(keepScrollOffset: false);
  bool _emptyPage = false;
  bool sending = false;
  ModalRoute<dynamic>? _route;
  bool _routePopped = false;

  bool _accepts(int generation) =>
      mounted &&
      generation == _generation &&
      !_routePopped &&
      _route?.isActive != false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_maybeLoadMore);
    unawaited(firstLoad());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(_route, route)) return;
    _route = route;
    _routePopped = false;
    if (route != null) {
      // A covered route is still usable; an actual pop invalidates late work.
      unawaited(route.popped.then<void>((_) {
        if (mounted && identical(_route, route)) {
          _routePopped = true;
          _generation++;
          _snapshots.cancel();
        }
      }));
    }
  }

  @override
  void didUpdateWidget(covariant SourceCommentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.comicId != widget.comicId ||
        oldWidget.subId != widget.subId ||
        oldWidget.chapterId != widget.chapterId ||
        oldWidget.replyId != widget.replyId) {
      controller.clear();
      sending = false;
      unawaited(_restart());
    }
  }

  Future<void> _restart({bool keepComments = false}) {
    _snapshots.cancel();
    setState(() {
      _generation++;
      _loadingInitial = false;
      _loadingMore = false;
      _error = null;
      if (!keepComments) {
        _comments = null;
        _paginationError = null;
        _page = 1;
        maxPage = null;
        _emptyPage = false;
      }
      _loading = _comments == null;
    });
    return firstLoad();
  }

  Future<void> _refresh() async {
    if (sending || _loadingInitial) return;
    await _restart(keepComments: true);
  }

  void _maybeLoadMore() {
    if (_accepts(_generation) &&
        !_emptyPage &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 200) {
      unawaited(loadMore());
    }
  }

  void _checkPaginationAfterLayout() {
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_accepts(generation)) _maybeLoadMore();
    });
  }

  Future<void> firstLoad() async {
    if (_loadingInitial) return;
    _loadingInitial = true;
    final generation = _generation;
    final scope = widget.chapterId != null
        ? CommentSnapshotScope.chapter(
            widget.source.key, widget.comicId, widget.chapterId!,
            replyId: widget.replyId)
        : CommentSnapshotScope.comic(widget.source.key, widget.comicId,
            subId: widget.subId, replyId: widget.replyId);
    final run = _snapshots.start(scope,
        isCurrent: () => _accepts(generation) && widget._isCurrent);
    try {
      var res = await widget._load(1);
      if (!_accepts(generation)) return;
      if (res.error) {
        if (_comments != null) {
          showToast(message: res.errorMessage ?? 'Error');
        } else {
          setState(() {
            _error = res.errorMessage ?? 'Error';
            _loading = false;
          });
        }
      } else {
        unawaited(_snapshots.save(run, 1, res.data, savedCustomComment,
            maxPage: res.subData));
        setState(() {
          _comments = List<Comment>.of(res.data);
          _loading = false;
          maxPage = res.subData ?? (res.data.isEmpty ? 1 : null);
          _page = 1;
          _paginationError = null;
          _emptyPage = res.data.isEmpty;
        });
        _checkPaginationAfterLayout();
      }
    } catch (error) {
      if (!_accepts(generation)) return;
      if (_comments != null) {
        showToast(message: safeNetworkError(error));
      } else {
        setState(() {
          _error = safeNetworkError(error);
          _loading = false;
        });
      }
    } finally {
      if (_accepts(generation)) {
        setState(() => _loadingInitial = false);
      }
    }
  }

  Future<void> loadMore() async {
    if (_loading ||
        _loadingInitial ||
        _loadingMore ||
        _comments == null ||
        _paginationError != null ||
        _page >= (maxPage ?? _page + 1)) {
      return;
    }
    setState(() => _loadingMore = true);
    final generation = _generation;
    final page = _page + 1;
    try {
      var res = await widget._load(page);
      if (!_accepts(generation)) return;
      if (res.error) {
        setState(() {
          _paginationError = res.errorMessage ?? "Unknown Error";
        });
      } else {
        final run = _snapshots.run;
        if (run != null) {
          unawaited(_snapshots.save(run, page, res.data, savedCustomComment,
              maxPage: res.subData));
        }
        setState(() {
          _comments!.addAll(res.data);
          _page = page;
          _emptyPage = res.data.isEmpty;
          if (res.subData != null) maxPage = res.subData;
          if (maxPage == null && res.data.isEmpty) {
            maxPage = _page;
          }
        });
        _checkPaginationAfterLayout();
      }
    } catch (error) {
      if (_accepts(generation)) {
        setState(() {
          _paginationError = safeNetworkError(error);
        });
      }
    } finally {
      if (_accepts(generation)) {
        setState(() => _loadingMore = false);
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    _snapshots.cancel();
    controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    } else if (_error != null) {
      return NetworkError(
        message: _error!,
        retry: () {
          unawaited(_restart());
        },
        withAppbar: false,
      );
    } else {
      return Column(
        children: [
          if (widget.chapterId != null)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: '刷新'.tl,
                onPressed: sending || _loadingInitial ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView.builder(
                primary: false,
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                itemCount: _comments!.length + 1,
                itemBuilder: (context, index) {
                  if (index == _comments!.length) {
                    if (_page < (maxPage ?? _page + 1)) {
                      if (_paginationError != null) {
                        if (loginErrorHint(_paginationError!) != null) {
                          return NetworkError(
                              message: _paginationError!,
                              withAppbar: false,
                              retry: loadMore);
                        }
                        return Center(
                          child: TextButton.icon(
                            onPressed: () {
                              setState(() {
                                _paginationError = null;
                              });
                              unawaited(loadMore());
                            },
                            icon: const Icon(Icons.refresh),
                            label: Text(_paginationError!),
                          ),
                        );
                      }
                      if (_emptyPage && !_loadingMore) {
                        return Center(
                          child: TextButton.icon(
                            onPressed: loadMore,
                            icon: const Icon(Icons.expand_more),
                            label: Text('加载更多'.tl),
                          ),
                        );
                      }
                      return const ListLoadingIndicator();
                    } else {
                      return _comments!.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.all(24),
                              child: Center(child: Text('暂无评论'.tl)),
                            )
                          : const SizedBox();
                    }
                  }

                  final comment = _comments![index];
                  bool enableReply = comment.replyCount != null &&
                      comment.id?.trim().isNotEmpty == true;

                  return CommentTile(
                    leading: comment.avatar == null
                        ? null
                        : Container(
                            width: 40,
                            height: 40,
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                color: Theme.of(context)
                                    .colorScheme
                                    .secondaryContainer),
                            child: AnimatedImage(
                              image: StreamImageProvider(
                                () => ImageManager().getCustomThumbnail(
                                  comment.avatar!,
                                  widget.source.key,
                                ),
                                comment.avatar!,
                              ),
                            ),
                          ),
                    avatarUrl: null,
                    name: comment.userName,
                    time: comment.time,
                    content: comment.content,
                    comments: comment.replyCount,
                    onTap: enableReply
                        ? () {
                            showSideBar(
                              context,
                              widget._reply(comment.id!),
                              title: "回复".tl,
                            );
                          }
                        : null,
                  );
                },
              ),
            ),
          ),
          buildBottom(context)
        ],
      );
    }
  }

  Widget buildBottom(BuildContext context) {
    if (!widget._canSend) {
      return const SizedBox(
        height: 0,
      );
    }
    return Container(
      decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
        child: Material(
          child: Container(
            decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withAlpha(160),
                borderRadius: const BorderRadius.all(Radius.circular(30))),
            child: Row(
              children: [
                Expanded(
                    child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                  child: TextField(
                    controller: controller,
                    decoration: InputDecoration(
                        border: InputBorder.none,
                        isCollapsed: true,
                        hintText: "评论".tl),
                    minLines: 1,
                    maxLines: 5,
                  ),
                )),
                sending
                    ? const Padding(
                        padding: EdgeInsets.all(8.5),
                        child: SizedBox(
                          width: 23,
                          height: 23,
                          child: CircularProgressIndicator(),
                        ),
                      )
                    : IconButton(
                        onPressed: () async {
                          final content = controller.text;
                          if (sending || content.trim().isEmpty) {
                            return;
                          }
                          setState(() {
                            sending = true;
                          });
                          final generation = _generation;
                          try {
                            var b = await widget._send(content);
                            if (!_accepts(generation)) return;
                            if (!b.error && b.data) {
                              if (controller.text == content) {
                                controller.clear();
                              }
                              setState(() {
                                sending = false;
                              });
                              unawaited(_restart());
                            } else {
                              showToast(message: b.errorMessage ?? "Error");
                              setState(() {
                                sending = false;
                              });
                            }
                          } catch (error) {
                            if (!_accepts(generation)) return;
                            showToast(message: safeNetworkError(error));
                            setState(() {
                              sending = false;
                            });
                          }
                        },
                        icon: Icon(
                          Icons.send,
                          color: Theme.of(context).colorScheme.secondary,
                        ),
                      )
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class EpsData {
  /// episodes text
  final List<String> eps;

  /// callback when a episode button is tapped
  final void Function(int) onTap;

  /// comic episode data
  const EpsData(this.eps, this.onTap);
}

class ThumbnailsData {
  List<String> thumbnails;
  int current = 1;
  final int maxPage;
  final Future<Res<List<String>>> Function(int page) load;
  bool isGetting = false;

  Future<void> get(void Function() update) async {
    if (current >= maxPage || isGetting == true) {
      return;
    }
    isGetting = true;
    try {
      var res = await load(current + 1);
      if (res.success) {
        thumbnails.addAll(res.data);
        current++;
        update();
      } else {
        Log.error("Network",
            "Failed to load thumbnails: ${safeNetworkError(res.errorMessage)}");
      }
    } finally {
      // A thrown request must leave pagination retryable.
      isGetting = false;
    }
  }

  ThumbnailsData(List<String> thumbnails, this.load, this.maxPage)
      : thumbnails = List.of(thumbnails);
}

class ComicPageLogic<T extends Object> extends StateController {
  bool loading = true;
  bool _requestInFlight = false;
  bool _quickFavoriteInFlight = false;
  int _requestGeneration = 0;
  T? data;
  String? message;
  bool showAppbarTitle = false;
  ScrollController controller = ScrollController();
  ThumbnailsData? thumbnailsData;
  double? width;
  double? height;
  bool favorite = false;
  History? history;
  bool reverseEpsOrder = false;
  bool showFullEps = false;
  int colorIndex = 0;
  bool? favoriteOnPlatform;

  Future<void> loadThumbnails() async {
    final current = thumbnailsData;
    if (isDisposed || loading || current == null) return;
    try {
      await current.get(() {
        if (isDisposed || !identical(thumbnailsData, current)) return;
        update();
      });
    } catch (error, stack) {
      if (isDisposed || !identical(thumbnailsData, current)) return;
      LogManager.addLog(LogLevel.error, "Network",
          "Failed to load thumbnails: ${safeNetworkError(error)}\n$stack");
    }
  }

  Future<void> get(Future<Res<T>> Function() loadData,
      Future<bool> Function(T) loadFavorite, String Function() getId,
      {int retryAttempts = 1, Duration retryDelay = Duration.zero}) async {
    if (isDisposed || _requestInFlight) return;
    _requestInFlight = true;
    final generation = ++_requestGeneration;
    try {
      final attempts = retryAttempts < 1 ? 1 : retryAttempts;
      Res<T>? res;
      for (var attempt = 0; attempt < attempts; attempt++) {
        if (isDisposed || generation != _requestGeneration) return;
        try {
          var [loaded, _] = await Future.wait(
              [loadData(), Future.delayed(const Duration(milliseconds: 300))]);
          res = loaded as Res<T>;
          if (!res.error || attempt + 1 == attempts) break;
        } catch (_) {
          if (attempt + 1 == attempts) rethrow;
        }
        if (isDisposed || generation != _requestGeneration) return;
        if (retryDelay > Duration.zero) {
          await Future<void>.delayed(retryDelay * (attempt + 1));
        }
      }
      if (isDisposed || generation != _requestGeneration) return;
      if (res == null || res.error) {
        message = res?.errorMessage ?? "Network Error";
        loading = false;
        update();
        return;
      }
      data = res.data;
      final loadedFavorite = await loadFavorite(res.data);
      if (isDisposed || generation != _requestGeneration) return;
      final loadedHistory = await HistoryManager().find(getId());
      if (isDisposed || generation != _requestGeneration) return;
      favorite = loadedFavorite;
      history = loadedHistory;
      loading = false;
      update();
      final model = res.data;
      if (!isDisposed &&
          generation == _requestGeneration &&
          model is HistoryMixin &&
          HistoryManager().isOpen) {
        unawaited(HistoryManager()
            .addBrowsingHistory(
          History.fromModel(model: model, ep: 0, page: 0),
        )
            .catchError((Object error, StackTrace stack) {
          LogManager.addLog(LogLevel.error, 'Browsing History',
              'Failed to save visit: ${safeNetworkError(error)}\n$stack');
        }));
      }
    } catch (error) {
      if (isDisposed || generation != _requestGeneration) return;
      message = safeNetworkError(error);
      loading = false;
      update();
    } finally {
      if (generation == _requestGeneration) {
        _requestInFlight = false;
      }
    }
  }

  void refresh_() {
    _requestGeneration++;
    _requestInFlight = false;
    thumbnailsData = null;
    data = null;
    message = null;
    loading = true;
    update();
  }

  updateHistory(History? newHistory) {
    if (newHistory != null) {
      history = newHistory;
      update();
    }
  }
}

final Expando<BuildContext> _pageContextExpando =
    Expando<BuildContext>('comicPageContext');

abstract class BaseComicPage<T extends Object> extends StatelessWidget {
  /// comic info page, show comic's detailed information,
  /// and allow user to download or read comic.
  const BaseComicPage({super.key});

  ComicPageLogic<T> get _logic =>
      StateController.find<ComicPageLogic<T>>(tag: tag);

  /// title
  String? get title;

  bool get videoDetailLayout => false;

  double get videoCoverAspectRatio => 16 / 9;

  /// tags
  Map<String, List<String>>? get tags;

  /// load comic data
  Future<Res<T>> loadData();

  /// Number of attempts used for transient detail-page failures.
  int get loadRetryAttempts => 1;

  /// Delay between automatic detail-page retries.
  Duration get loadRetryDelay => Duration.zero;

  /// get comic data
  @nonVirtual
  T? get data => _logic.data;

  /// Used by StateController.
  ///
  /// This should be a unique identifier,
  /// to prevent loading same data when user open more than one comic page.
  String get tag;

  /// comic total page
  ///
  /// when not null, it will be display at the end of the title.
  int? get pages;

  /// link to comic cover.
  String? get cover;

  /// callback when user tap on a tag
  void tapOnTag(String tag, String key);

  void read(History? history);

  ReadingData? get translationBook => null;

  void download();

  void openFavoritePanel();

  ActionFunc? get openComments => null;

  String? get commentsCount => null;

  ActionFunc? get onLike => null;

  bool get isLiked => false;

  String? get likeCount => null;

  /// display uploader info
  Card? get uploaderInfo;

  /// Optional custom subtitle widget (e.g. an interactive author row).
  Widget? subTitleWidget(BuildContext context) => null;

  /// episodes information
  EpsData? get eps;

  /// comic introduction
  String? get introduction;

  /// create thumbnails data
  ThumbnailsData? get thumbnailsCreator;

  @nonVirtual
  ThumbnailsData? get thumbnails => _logic.thumbnailsData;

  Widget? recommendationBuilder(T data);

  /// update widget state
  @nonVirtual
  void update() => _logic.update();

  /// Context of this page's route when mounted (may live on the root or the
  /// nested main navigator); falls back to the main navigator context.
  BuildContext get context => _pageContextExpando[this]?.mounted == true
      ? _pageContextExpando[this]!
      : App.mainNavigatorKey!.currentContext!;

  /// Subclasses overriding `build` should call this so route-context lookup
  /// (e.g. bottom sheets opened from tag/recommendation callbacks) binds to
  /// the page's real Navigator instead of the fallback main navigator.
  @protected
  void bindPageContext(BuildContext context) {
    _pageContextExpando[this] = context;
  }

  /// interface for building more info widget
  Widget? get buildMoreInfo => null;

  /// translation tags to CN
  bool get enableTranslationToCN => false;

  String? get subTitle => null;

  Map<String, String> get headers => {};

  @nonVirtual
  bool get favorite => _logic.favorite;

  @nonVirtual
  set favorite(bool f) => _logic.favorite = f;

  Future<bool> loadFavorite(T data);

  /// used for history
  String get id;

  /// url linked to this comic
  String? get url => null;

  /// callback when a thumbnail is tapped
  void onThumbnailTapped(int index) {}

  ActionFunc? get searchSimilar => null;

  Widget thumbnailImageBuilder(int index, String imageUrl) =>
      _thumbnailImageBuilder(index);

  /// The source of this comic, displayed at the beginning of the [title],
  /// can be translated into the user's language.
  String get source;

  FavoriteItem toLocalFavoriteItem();

  bool? get favoriteOnPlatformInitial => null;

  String get downloadedId;

  String get sourceKey;

  void scrollListener() {
    try {
      var logic = _logic;
      bool temp = logic.showAppbarTitle;
      if (!logic.controller.hasClients) {
        return;
      }
      logic.showAppbarTitle = logic.controller.position.pixels > 136;
      if (temp != logic.showAppbarTitle) {
        logic.update();
      }
    } catch (e) {
      return;
    }
  }

  static stack.Stack<ComicPageLogic> tagsStack = stack.Stack<ComicPageLogic>();

  @override
  Widget build(BuildContext context) {
    _pageContextExpando[this] = context;
    return LayoutBuilder(builder: (context, constraints) {
      return Scaffold(
        body: StateBuilder<ComicPageLogic<T>>(
          tag: tag,
          init: ComicPageLogic<T>(),
          initState: (logic) {
            tagsStack.push(_logic);
          },
          dispose: (logic) {
            tagsStack.pop();
          },
          builder: (logic) {
            _logic.width = constraints.maxWidth;
            _logic.height = constraints.maxHeight;
            if (logic.loading) {
              unawaited(logic.get(loadData, (data) {
                logic.favoriteOnPlatform = favoriteOnPlatformInitial;
                return loadFavorite(data);
              }, () => id,
                  retryAttempts: loadRetryAttempts,
                  retryDelay: loadRetryDelay));
              return buildLoading(context);
            } else if (logic.message != null) {
              return NetworkError(
                message: logic.message!,
                retry: logic.refresh_,
              );
            } else {
              _logic.thumbnailsData ??= thumbnailsCreator;
              logic.controller.removeListener(scrollListener);
              logic.controller.addListener(scrollListener);
              return SmoothCustomScrollView(
                controller: logic.controller,
                slivers: [
                  buildTitle(logic, context),
                  buildComicInfo(logic, context),
                  buildTags(logic, context),
                  ...buildEpisodeInfo(context),
                  ...buildIntroduction(context),
                  ...buildThumbnails(context),
                  ...buildRecommendation(context),
                  SliverPadding(
                    padding: EdgeInsets.only(
                        bottom: MediaQuery.of(context).padding.bottom),
                  )
                ],
              );
            }
          },
        ),
      );
    });
  }

  Widget buildLoading(BuildContext context) {
    return SingleChildScrollView(
      child: Shimmer(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          colorOpacity: 0.5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 56,
                child: const BackButton().toAlign(Alignment.centerLeft),
              ).paddingLeft(8),
              SizedBox(
                width: double.infinity,
                child: buildComicInfo(_logic, context, false),
              ),
              const Divider(),
              SizedBox(
                width: 100,
                child: Row(
                  children: [
                    const SizedBox(
                      width: 18,
                    ),
                    Text(
                      "信息".tl,
                      style: const TextStyle(
                          fontWeight: FontWeight.w500, fontSize: 18),
                    )
                  ],
                ),
              ).paddingBottom(8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: List.generate(
                  8,
                  (index) => Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                    child: Container(
                      width: double.infinity,
                      height: 32,
                      constraints: const BoxConstraints(maxWidth: 400),
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withOpacity(0.4),
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              )
            ],
          )).paddingTop(MediaQuery.of(context).padding.top),
    );
  }

  Widget buildTitle(ComicPageLogic<T> logic, BuildContext context) {
    return SliverAppbar(
      title: AnimatedOpacity(
        opacity: logic.showAppbarTitle ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 200),
        child: Text(title!),
      ),
      actions: [
        IconButton(
            key: const Key('detail-appbar-download'),
            tooltip: "下载".tl,
            onPressed: () => openDownloadManager(context),
            icon: const Icon(Icons.download_outlined)),
        IconButton(
            onPressed: showMoreActions, icon: const Icon(Icons.more_horiz))
      ],
    );
  }

  void showMoreActions() {
    final width = MediaQuery.of(context).size.width;
    showMenu(
      context: context,
      position: RelativeRect.fromLTRB(width, 0, 0, 0),
      items: [
        PopupMenuItem(
          child: Text("复制标题".tl),
          onTap: () {
            var text = title!;
            if (url != null) {
              text += ":$url";
            }
            Clipboard.setData(ClipboardData(text: text));
            showToast(message: "已复制".tl, icon: const Icon(Icons.check));
          },
        ),
        if (url != null)
          PopupMenuItem(
            child: Text("复制链接".tl),
            onTap: () {
              Clipboard.setData(ClipboardData(text: url!));
              showToast(message: "已复制".tl, icon: const Icon(Icons.check));
            },
          ),
        PopupMenuItem(
          child: Text("分享".tl),
          onTap: () {
            var text = title!;
            if (url != null) {
              text += ":$url";
            }
            Share.share(text);
          },
        ),
      ],
    );
  }

  Widget buildComicInfo(ComicPageLogic<T> logic, BuildContext context,
      [bool sliver = true]) {
    var body = LayoutBuilder(builder: (context, constrains) {
      var width = constrains.maxWidth;
      if (videoDetailLayout) {
        const outerPadding = 12.0;
        const cardPadding = 4.0;
        final coverWidth = (width - (outerPadding + cardPadding) * 2)
            .clamp(0.0, double.infinity);
        final coverHeight = coverWidth / videoCoverAspectRatio;
        final scheme = Theme.of(context).colorScheme;
        final customSubTitle = subTitleWidget(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: outerPadding, vertical: 6),
              child: Material(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(cardPadding),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: buildCover(context, logic, coverHeight, coverWidth),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(title?.trim() ?? "",
                      style: const TextStyle(fontSize: 18)),
                  if (customSubTitle != null || subTitle != null) ...[
                    const SizedBox(height: 6),
                    customSubTitle ??
                        SelectableText(subTitle!,
                            style: const TextStyle(fontSize: 14)),
                  ],
                  const SizedBox(height: 6),
                  Text(source, style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
              child: buildActions(logic, context, width < 500),
            ),
          ],
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: double.infinity,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(
                  width: 8,
                ),
                buildCover(context, logic, 136, 102),
                const SizedBox(
                  width: 12,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: SelectableText(title?.trim() ?? "",
                            style: const TextStyle(fontSize: 18)),
                      ),
                      const SizedBox(
                        height: 8,
                      ),
                      if (subTitle != null)
                        SizedBox(
                          width: double.infinity,
                          child: SelectableText(subTitle!,
                              style: const TextStyle(fontSize: 14)),
                        ),
                      if (subTitle != null)
                        const SizedBox(
                          height: 8,
                        ),
                      SizedBox(
                        width: double.infinity,
                        child:
                            Text(source, style: const TextStyle(fontSize: 12)),
                      ),
                      if (pages != null)
                        const SizedBox(
                          height: 8,
                        ),
                      if (pages != null)
                        SizedBox(
                          width: double.infinity,
                          child: Text("${pages}P",
                              style: const TextStyle(fontSize: 12)),
                        ),
                      if (width >= 500)
                        buildActions(logic, context, false).paddingTop(12),
                    ],
                  ),
                )
              ],
            ),
          ).paddingHorizontal(10).paddingBottom(12),
          if (width < 500)
            buildActions(logic, context, true).paddingHorizontal(12),
        ],
      );
    });

    if (sliver == true) {
      return SliverToBoxAdapter(
        child: body,
      );
    }

    return body;
  }

  Widget buildCover(
      BuildContext context, ComicPageLogic logic, double height, double width) {
    if (cover == null) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
      );
    }

    if (headers["host"] == null && headers["Host"] == null) {
      headers["host"] = Uri.parse(cover!).host;
    }
    ImageProvider image = StreamImageProvider(
        () => ImageManager().getCustomThumbnail(cover!, sourceKey), cover!);
    return GestureDetector(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Hero(
          tag: "image$tag",
          child: Image(
            image: image,
            fit: BoxFit.cover,
          ),
        ),
      ),
      onTap: () =>
          App.globalTo(() => ShowImagePageWithHero(cover!, "image$tag")),
    );
  }

  Widget buildInfoCard(String text, BuildContext context,
      {bool title = false, String key = "key", String? displaySuffix}) {
    final colorScheme = Theme.of(context).colorScheme;

    if (text == "") {
      text = "未知".tl;
    }

    List<PopupMenuEntry<dynamic>> buildPopMenus() {
      return [
        PopupMenuItem(
          child: Text("复制".tl),
          onTap: () {
            Clipboard.setData(ClipboardData(text: (text)));
            showToast(message: "已复制".tl);
          },
        ),
        if (!title)
          PopupMenuItem(
            child: Text("屏蔽".tl),
            onTap: () {
              appdata.blockingKeyword.add(text);
              appdata.writeData();
            },
          ),
        if (!title)
          PopupMenuItem(
            child: Text("收藏".tl),
            onTap: () {
              var res = source.tlEN;
              if (source == "EHentai") {
                res += ":$key";
              }
              if (source == "Nhentai" && key == "Artists") {
                res += ":Artist";
              }
              if (text.contains(" ")) {
                res += ":\"$text\"";
              } else {
                res += ":$text";
              }
              appdata.favoriteTags.add(res);
              unawaited(appdata.writeHistory());
            },
          )
      ];
    }

    Widget label(String text) =>
        Text(text, style: const TextStyle(fontSize: 13));

    if (title) {
      _logic.colorIndex++;
    }

    return GestureDetector(
      onLongPressStart: (details) {
        showMenu(
            context: App.globalContext!,
            position: RelativeRect.fromLTRB(
                details.globalPosition.dx,
                details.globalPosition.dy,
                details.globalPosition.dx,
                details.globalPosition.dy),
            items: buildPopMenus());
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(4, 4, 4, 4),
        child: InkWell(
          borderRadius: const BorderRadius.all(Radius.circular(12)),
          onTap: title ? null : () => tapOnTag(text, key),
          onSecondaryTapDown: (details) {
            showMenu(
                context: App.globalContext!,
                position: RelativeRect.fromLTRB(
                    details.globalPosition.dx,
                    details.globalPosition.dy,
                    details.globalPosition.dx,
                    details.globalPosition.dy),
                items: buildPopMenus());
          },
          child: Card(
            margin: EdgeInsets.zero,
            color: title
                ? colors[_logic.colorIndex % colors.length]
                    .shade100
                    .withOpacity(0.6)
                : ElevationOverlay.applySurfaceTint(
                    colorScheme.surface, colorScheme.surfaceTint, 3),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              child: enableTranslationToCN
                  ? (title
                      ? label(text.translateTagsCategoryToCN)
                      : label(TagsTranslation.translationTagWithNamespace(
                              text, key) +
                          (displaySuffix ?? '')))
                  : label(text + (displaySuffix ?? '')),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _quickFavorite(ComicPageLogic logic) async {
    if (logic.isDisposed || logic.loading || logic._quickFavoriteInFlight) {
      return;
    }
    final manager = LocalFavoritesManager();
    final folder = appdata.settings[51];
    if (!manager.folderNames.contains(folder)) return;
    final generation = logic._requestGeneration;
    logic._quickFavoriteInFlight = true;
    try {
      await manager.addComic(folder, toLocalFavoriteItem());
      if (logic.isDisposed || generation != logic._requestGeneration) return;
      logic.favorite = true;
      logic.update();
      showToast(message: "已收藏".tl);
    } catch (error, stack) {
      LogManager.addLog(LogLevel.error, "Favorites",
          "Failed to save quick favorite: ${safeNetworkError(error)}\n$stack");
      if (logic.isDisposed || generation != logic._requestGeneration) return;
      showToast(message: safeNetworkError(error));
    } finally {
      logic._quickFavoriteInFlight = false;
    }
  }

  Widget buildActions(ComicPageLogic logic, BuildContext context, bool center) {
    if (logic.loading) {
      return Container(
        decoration: BoxDecoration(
          color: Theme.of(context)
              .colorScheme
              .surfaceContainerHighest
              .withOpacity(0.4),
          borderRadius: BorderRadius.circular(12),
        ),
        height: 72,
        width: double.infinity,
      );
    }

    Widget buildItem(String title, IconData icon, VoidCallback onTap,
        [VoidCallback? onLongPress]) {
      return InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        child: SizedBox(
          height: 72,
          width: 64,
          child: Column(
            children: [
              const SizedBox(
                height: 12,
              ),
              Icon(
                icon,
                size: 24,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(
                height: 8,
              ),
              Text(
                title,
                style: const TextStyle(fontSize: 12),
              )
            ],
          ),
        ),
      );
    }

    final width = MediaQuery.of(context).size.width;

    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: UiMode.m1(context)
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: center ? WrapAlignment.center : WrapAlignment.start,
            children: [
              if (logic.history != null && width >= 500)
                buildItem(
                    "继续阅读".tl, Icons.menu_book, () => read(logic.history)),
              if (width >= 500 || (width < 500 && logic.history != null))
                buildItem(
                    "从头开始".tl, Icons.not_started_outlined, () => read(null)),
              buildItem("分享".tl, Icons.share, () {
                var text = title!;
                if (url != null) {
                  text += ":$url";
                }
                Share.share(text);
              }),
              buildItem(
                  favorite ? "已收藏".tl : "收藏".tl,
                  favorite
                      ? Icons.collections_bookmark
                      : Icons.collections_bookmark_outlined,
                  openFavoritePanel, () {
                unawaited(_quickFavorite(logic));
              }),
              if (width >= 500) buildItem("下载".tl, Icons.download, download),
              ValueListenableBuilder<int>(
                valueListenable: LocalFavoritesManager().marksVersion,
                builder: (context, _, child) {
                  final key = workKey(sourceKey, id);
                  final mark = LocalFavoritesManager().readingMark(key);
                  return buildItem(
                      mark.isEmpty ? '阅读标记'.tl : mark.state.label.tl,
                      Icons.label_outline,
                      () => showReadingMarkEditor(context, [key]));
                },
              ),
              if (ReaderTranslationTasks.available)
                buildItem('预翻译'.tl, Icons.translate, () {
                  final book = translationBook;
                  if (book != null)
                    unawaited(
                        ReaderTranslationTasks.chooseChapters(context, book));
                }),
              if (onLike != null)
                buildItem(likeCount ?? "喜欢".tl,
                    isLiked ? Icons.favorite : Icons.favorite_border, onLike!),
              if (openComments != null)
                buildItem(commentsCount ?? "评论".tl, Icons.comment_outlined,
                    openComments!),
              if (searchSimilar != null)
                buildItem("相似".tl, Icons.search, searchSimilar!),
              if (downloadManager.isExists(downloadedId))
                Flyout(
                  enableTap: true,
                  navigator: App.navigatorKey.currentState!,
                  withInkWell: true,
                  borderRadius: 8,
                  flyoutBuilder: (context) => FlyoutContent(
                    title: "从本地下载中删除?".tl,
                    actions: [
                      TextButton(
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await downloadManager.delete([downloadedId]);
                          showToast(message: "已删除".tl);
                          logic.update();
                        },
                        child: Text("删除".tl),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).pop();
                        },
                        child: Text("取消".tl),
                      ),
                    ],
                  ),
                  child: SizedBox(
                    height: 72,
                    width: 64,
                    child: Column(
                      children: [
                        const SizedBox(
                          height: 12,
                        ),
                        Icon(
                          Icons.delete_outline,
                          size: 24,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(
                          height: 8,
                        ),
                        Text(
                          "删除下载".tl,
                          style: const TextStyle(fontSize: 12),
                        )
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (width < 500)
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: download,
                      child: Text("下载".tl),
                    ),
                  ),
                  const SizedBox(
                    width: 16,
                  ),
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: () => read(_logic.history),
                      child: Text("阅读".tl),
                    ),
                  ),
                ],
              ),
            ).paddingHorizontal(8)
        ],
      ),
    );
  }

  Widget buildTags(ComicPageLogic logic, BuildContext context) {
    return SliverToBoxAdapter(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          SizedBox(
              width: 100,
              child: Row(
                children: [
                  const SizedBox(
                    width: 18,
                  ),
                  Text(
                    "信息".tl,
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, fontSize: 18),
                  )
                ],
              )),
          const SizedBox(
            height: 12,
          ),
          ...buildInfoCards(logic, context)
        ],
      ),
    );
  }

  Iterable<Widget> buildInfoCards(
      ComicPageLogic logic, BuildContext context) sync* {
    if (buildMoreInfo != null) {
      yield Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 30, 8),
        child: buildMoreInfo!,
      );
    }

    _logic.colorIndex = 0;

    for (var key in tags!.keys) {
      yield Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
        child: Wrap(
          children: [
            buildInfoCard(key, context, title: true),
            for (var tag in tags![key]!)
              buildInfoCard(tag, context,
                  key: key, displaySuffix: tagDisplaySuffix(tag, key))
          ],
        ),
      );
    }

    if (uploaderInfo != null) {
      yield Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 420,
            ),
            child: uploaderInfo,
          ),
        ),
      );
    }
  }

  String? tagDisplaySuffix(String text, String key) => null;

  Iterable<Widget> buildEpisodeInfo(BuildContext context) sync* {
    final colorScheme = Theme.of(context).colorScheme;
    if (eps == null) return;
    final pageLogic = _logic;
    final snapshot = pageLogic.data;
    final chapterScope = translationBook?.chapterReadScope;
    final chapterNames = List<String>.of(eps!.eps);
    final store = LocalFavoritesManager();

    yield const SliverToBoxAdapter(
      child: Divider(),
    );

    yield SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(mainAxisAlignment: MainAxisAlignment.start, children: [
          Text(
            "章节".tl,
            style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 18),
          ),
          const Spacer(),
          if (chapterScope != null &&
              chapterScope.length == chapterNames.length &&
              store.chapterReadStatesAvailable)
            IconButton(
              tooltip: '章节状态'.tl,
              icon: const Icon(Icons.fact_check_outlined),
              onPressed: () => showChapterReadEditor(
                  context, chapterScope, chapterNames,
                  isCurrent: () =>
                      !pageLogic.isDisposed &&
                      identical(pageLogic.data, snapshot) &&
                      chapterScope.matches(translationBook?.chapterReadScope)),
            ),
          Tooltip(
            message: "排序".tl,
            child: IconButton(
              icon: const Icon(Icons.swap_vert),
              onPressed: () {
                _logic.reverseEpsOrder = !_logic.reverseEpsOrder;
                _logic.update();
              },
            ),
          )
        ]),
      ),
    );

    yield const SliverPadding(padding: EdgeInsets.all(6));

    int length = eps!.eps.length;

    if (!_logic.showFullEps) {
      length = math.min(length, 20);
    }

    yield SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      sliver: ValueListenableBuilder<int>(
        valueListenable: store.chapterReadStatesVersion,
        builder: (context, _, __) {
          final overrides = chapterScope == null
              ? const <int, bool>{}
              : store.chapterReadOverrides(chapterScope);
          return SliverGrid(
            delegate:
                SliverChildBuilderDelegate(childCount: length, (context, i) {
              if (_logic.reverseEpsOrder) {
                i = eps!.eps.length - i - 1;
              }
              final visited = overrides[i] ??
                  (_logic.history?.readEpisode ?? const {}).contains(i + 1);
              return Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                child: InkWell(
                  borderRadius: const BorderRadius.all(Radius.circular(16)),
                  child: Material(
                    elevation: 5,
                    color: colorScheme.surface,
                    surfaceTintColor: colorScheme.surfaceTint,
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    shadowColor: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Center(
                        child: Text(
                          eps!.eps[i],
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: visited ? colorScheme.outline : null),
                        ),
                      ),
                    ),
                  ),
                  onTap: () => eps!.onTap(i),
                ),
              );
            }),
            gridDelegate: const SliverGridDelegateWithFixedHeight(
                maxCrossAxisExtent: 200, itemHeight: 48),
          );
        },
      ),
    );

    if (eps!.eps.length > 20 && !_logic.showFullEps) {
      yield SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.center,
          child: FilledButton.tonal(
            style: ButtonStyle(
              shape: WidgetStateProperty.all(const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(Radius.circular(8)))),
            ),
            onPressed: () {
              _logic.showFullEps = true;
              _logic.update();
            },
            child: Text("${"显示全部".tl} (${eps!.eps.length})"),
          ).paddingTop(12),
        ),
      );
    }
  }

  List<Widget> buildIntroduction(BuildContext context) {
    if (introduction == null) return [];

    return [
      const SliverPadding(padding: EdgeInsets.all(5)),
      const SliverToBoxAdapter(
        child: Divider(),
      ),
      SliverToBoxAdapter(
        child: SizedBox(
          width: 100,
          child: Row(
            children: [
              const SizedBox(
                width: 18,
              ),
              Text(
                "简介".tl,
                style:
                    const TextStyle(fontWeight: FontWeight.w500, fontSize: 18),
              )
            ],
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
          child: SelectableText(introduction!),
        ),
      ),
      const SliverPadding(padding: EdgeInsets.all(5)),
    ];
  }

  Widget _thumbnailImageBuilder(int index) {
    return Image(
      image:
          CachedImageProvider(thumbnails!.thumbnails[index], headers: headers),
      fit: BoxFit.contain,
      errorBuilder: (context, s, d) => const Icon(Icons.error),
    );
  }

  List<Widget> buildThumbnails(BuildContext context) {
    if (thumbnails == null ||
        (thumbnails!.thumbnails.isEmpty &&
            !tag.contains("Hitomi") &&
            !tag.contains("Eh"))) return [];
    if (thumbnails!.thumbnails.isEmpty) {
      unawaited(_logic.loadThumbnails());
    }
    return [
      const SliverPadding(padding: EdgeInsets.all(5)),
      const SliverToBoxAdapter(
        child: Divider(),
      ),
      SliverToBoxAdapter(
        child: SizedBox(
          width: 100,
          child: Row(
            children: [
              const SizedBox(
                width: 18,
              ),
              Text(
                "预览".tl,
                style:
                    const TextStyle(fontWeight: FontWeight.w500, fontSize: 18),
              )
            ],
          ),
        ),
      ),
      const SliverPadding(padding: EdgeInsets.all(5)),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        sliver: SliverGrid(
          delegate: SliverChildBuilderDelegate(
              childCount: thumbnails!.thumbnails.length, (context, index) {
            if (index == thumbnails!.thumbnails.length - 1) {
              unawaited(_logic.loadThumbnails());
            }
            return Padding(
              padding: UiMode.m1(context)
                  ? const EdgeInsets.all(4)
                  : const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Expanded(
                      child: InkWell(
                    onTap: () => onThumbnailTapped(index),
                    borderRadius: const BorderRadius.all(Radius.circular(16)),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ),
                      width: double.infinity,
                      height: double.infinity,
                      child: ClipRRect(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                        child: thumbnailImageBuilder(
                            index, thumbnails!.thumbnails[index]),
                      ),
                    ),
                  )),
                  const SizedBox(
                    height: 4,
                  ),
                  Text((index + 1).toString()),
                ],
              ),
            );
          }),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200,
            childAspectRatio: 0.65,
          ),
        ),
      ),
      if (thumbnails!.current < thumbnails!.maxPage)
        const SliverToBoxAdapter(
          child: ListLoadingIndicator(),
        ),
    ];
  }

  List<Widget> buildRecommendation(BuildContext context) {
    var recommendation = recommendationBuilder(_logic.data!);
    if (recommendation == null) return [];
    return [
      const SliverToBoxAdapter(
        child: Divider(),
      ),
      SliverToBoxAdapter(
        child: SizedBox(
            width: 100,
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                ),
                Text(
                  "相关推荐".tl,
                  style: const TextStyle(
                      fontWeight: FontWeight.w500, fontSize: 18),
                )
              ],
            )),
      ),
      const SliverPadding(padding: EdgeInsets.all(5)),
      recommendation,
    ];
  }

  void favoriteComic(FavoriteComicWidget widget) {
    showFavoriteComicPanel(context, widget);
  }
}

/// Key attached to the open favorite panel, if any.
GlobalKey? _favoriteComicPanelKey;

/// Whether a favorite comic/video panel is currently mounted.
@visibleForTesting
bool get videoFavoritePanelOpen =>
    _favoriteComicPanelKey?.currentContext != null;

/// Shared favorite panel entry for both comics and videos.
///
/// Uses the same bottom sheet (m1) / side bar layout everywhere and ignores
/// repeated taps while the panel is still mounted. Opening the panel never
/// awaits network requests; platform folders are loaded lazily by the widget.
void showFavoriteComicPanel(BuildContext context, FavoriteComicWidget widget) {
  final isPhoneLayout = UiMode.m1(context);
  final size = MediaQuery.sizeOf(context);
  if (videoFavoritePanelOpen) {
    Log.info('Favorite',
        'Panel ignored (already open) route=${isPhoneLayout ? "bottomSheet" : "sideBar"}');
    return;
  }
  Log.info(
      'Favorite',
      'Panel route=${isPhoneLayout ? "bottomSheet" : "sideBar"} '
          'size=${size.width.round()}x${size.height.round()} '
          'canPop=${Navigator.maybeOf(context)?.canPop() == true}');
  final key = _favoriteComicPanelKey = GlobalKey();
  final panel = KeyedSubtree(key: key, child: widget);
  if (isPhoneLayout) {
    unawaited(showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        builder: (_) => FractionallySizedBox(
            heightFactor: size.height < 400 ? 1 : 0.75,
            child: SafeArea(top: false, child: panel))));
  } else {
    unawaited(showSideBar(App.globalContext ?? context, panel,
        title: '收藏漫画'.tl, useSurfaceTintColor: true));
  }
}

class FavoriteComicWidget extends StatefulWidget {
  const FavoriteComicWidget(
      {required this.havePlatformFavorite,
      required this.needLoadFolderData,
      required this.localFavoriteItem,
      this.folders = const {},
      this.foldersLoader,
      this.selectFolderCallback,
      this.initialFolder,
      this.favoriteOnPlatform = false,
      this.favoriteOnPlatformLoader,
      this.cancelPlatformFavorite,
      this.cancelPlatformFavoriteWithFolder,
      this.multiFolder = false,
      required this.setFavorite,
      super.key});

  /// whether this platform has favorites feather
  final bool havePlatformFavorite;

  /// need load folder data before show folders
  final bool needLoadFolderData;

  /// whether several platform folders can be selected at once
  final bool multiFolder;

  /// initial folders, default is empty
  ///
  /// key - folder's name, value - folders id(used by callback)
  final Map<String, String> folders;

  /// load folders method
  final Future<Res<Map<String, String>>> Function()? foldersLoader;

  /// callback when user choose a folder
  ///
  /// type=0: platform, type=1:local
  final FutureOr<Res<bool>> Function(String id, int type)? selectFolderCallback;

  /// initial selected folder id
  final String? initialFolder;

  /// whether this comic have been added to platform's favorite folder
  /// if this is null, it is required to send a request to check it
  final bool? favoriteOnPlatform;

  /// Loads the platform favorite state without delaying the panel opening.
  final Future<Res<bool>> Function()? favoriteOnPlatformLoader;

  /// identifier for the comic
  final FavoriteItem localFavoriteItem;

  final Future<Res<bool>> Function()? cancelPlatformFavorite;

  final Future<Res<bool>> Function(String folder)?
      cancelPlatformFavoriteWithFolder;

  final void Function(bool favorite) setFavorite;

  @override
  State<FavoriteComicWidget> createState() => _FavoriteComicWidgetState();
}

/// Shared local/remote favorite sheet used by video detail pages.
/// Sources without platform favorites pass [havePlatformFavorite] as false.
FavoriteComicWidget videoFavoriteWidget({
  required FavoriteItem localFavoriteItem,
  required bool havePlatformFavorite,
  required bool? favoriteOnPlatform,
  required String platformName,
  required void Function(bool favorite) setFavorite,
  Future<Res<bool>> Function()? addPlatformFavorite,
  Future<Res<bool>> Function()? cancelPlatformFavorite,
}) {
  return FavoriteComicWidget(
    havePlatformFavorite: havePlatformFavorite,
    needLoadFolderData: false,
    folders: havePlatformFavorite ? {'0': platformName} : const {},
    initialFolder: havePlatformFavorite ? '0' : null,
    favoriteOnPlatform: favoriteOnPlatform,
    localFavoriteItem: localFavoriteItem,
    setFavorite: setFavorite,
    cancelPlatformFavorite: cancelPlatformFavorite,
    selectFolderCallback: (folder, type) async {
      if (type == 0) {
        final add = addPlatformFavorite;
        return add == null ? const Res.error('网络收藏不可用') : await add();
      }
      await LocalFavoritesManager().addComic(folder, localFavoriteItem);
      setFavorite(true);
      return const Res(true);
    },
  );
}

/// Last successfully read local folder names, shared across panel openings so
/// the first frame can show folders without waiting for the post-frame read.
List<String>? _cachedLocalFolderNames;

@visibleForTesting
void debugResetLocalFolderNameCache() => _cachedLocalFolderNames = null;

class _FavoriteComicWidgetState extends State<FavoriteComicWidget>
    with SingleTickerProviderStateMixin {
  late List<String> selected;
  late int page = 0;
  late final TabController _tabController;

  /// network folders
  late Map<String, String> folders;

  /// network folders that have been added to favorite
  var favoritedFolders = <String>[];
  bool loadedData = false;
  List<String> addedFolders = [];
  bool isAdding = false;
  bool _loadingFolders = false;
  String? _folderError;
  late List<String> _localFolderNames =
      List<String>.unmodifiable(_cachedLocalFolderNames ?? const []);
  bool? platformFavorite;

  @override
  void initState() {
    super.initState();
    if (widget.havePlatformFavorite) {
      page = 0;
      selected = widget.initialFolder != null ? [widget.initialFolder!] : [];
    } else {
      page = 1;
      selected = [];
    }
    folders = widget.folders;
    platformFavorite = widget.favoriteOnPlatform;
    _tabController = TabController(
        length: widget.havePlatformFavorite ? 2 : 1,
        initialIndex: 0,
        vsync: this)
      ..addListener(_onTabChanged);
    // Defer synchronous sqlite reads (and optional network lookups) until after
    // the first frame so opening the favorite sheet is never blocked by them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refreshLocalFolderNames();
      unawaited(_loadAddedFolders());
      if (widget.havePlatformFavorite && widget.needLoadFolderData) {
        unawaited(_loadFolders());
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_pageIndexForTab(_tabController.index) == page) return;
    setState(() {
      page = _pageIndexForTab(_tabController.index);
      selected.clear();
      if (page == 0 && widget.initialFolder != null) {
        selected.add(widget.initialFolder!);
      }
    });
  }

  int _pageIndexForTab(int index) => widget.havePlatformFavorite ? index : 1;

  void _refreshLocalFolderNames() {
    if (!mounted) return;
    try {
      final names =
          List<String>.unmodifiable(LocalFavoritesManager().folderNames);
      _cachedLocalFolderNames = names;
      setState(() => _localFolderNames = names);
    } catch (_) {
      // Local favorites database may not be initialized in lightweight hosts.
    }
  }

  Future<void> _loadAddedFolders() async {
    try {
      final added = await LocalFavoritesManager()
          .find(widget.localFavoriteItem.target, widget.localFavoriteItem.type);
      if (mounted) {
        setState(() {
          addedFolders = added;
          try {
            final names =
                List<String>.unmodifiable(LocalFavoritesManager().folderNames);
            _cachedLocalFolderNames = names;
            _localFolderNames = names;
          } catch (_) {}
        });
      }
    } catch (error, stack) {
      log(
          'Failed to load local favorite folders: '
              '${safeNetworkError(error)}\n$stack',
          'Favorites',
          LogLevel.error);
    }
  }

  Future<void> _loadFolders() async {
    if (!mounted || _loadingFolders) return;
    setState(() {
      _loadingFolders = true;
      _folderError = null;
    });
    try {
      final res = await widget.foldersLoader!.call();
      if (!mounted) return;
      setState(() {
        if (res.error) {
          _folderError = res.errorMessageWithoutNull;
        } else {
          folders = res.data;
          favoritedFolders = List<String>.from(res.subData ?? []);
          loadedData = true;
          selected.retainWhere(folders.containsKey);
          if (selected.isEmpty &&
              widget.initialFolder != null &&
              folders.containsKey(widget.initialFolder)) {
            selected.add(widget.initialFolder!);
          }
        }
      });
    } catch (error) {
      if (mounted) setState(() => _folderError = safeNetworkError(error));
    } finally {
      if (mounted) setState(() => _loadingFolders = false);
    }
  }

  Future<void> _runFavoriteAction(
    FutureOr<Res<bool>> Function() action, {
    required String successMessage,
    VoidCallback? onSuccess,
    bool closeOnSuccess = true,
  }) async {
    if (!mounted || isAdding) return;
    setState(() => isAdding = true);
    try {
      final res = await action();
      if (!mounted) return;
      if (res.error) {
        showToast(message: res.errorMessageWithoutNull);
        return;
      }
      onSuccess?.call();
      if (!mounted) return;
      if (closeOnSuccess) context.pop();
      showToast(message: successMessage);
    } catch (error, stack) {
      log('Failed to update favorite: ${safeNetworkError(error)}\n$stack',
          'Favorites', LogLevel.error);
      if (mounted) showToast(message: safeNetworkError(error));
    } finally {
      if (mounted) setState(() => isAdding = false);
    }
  }

  Future<void> _addToSelectedFolders() async {
    if (selected.isEmpty ||
        widget.selectFolderCallback == null ||
        (page == 0 && widget.needLoadFolderData && !loadedData)) {
      return;
    }
    // The active tab and selection can change while an earlier request waits.
    final type = page;
    final ids = List<String>.of(selected);
    await _runFavoriteAction(() async {
      for (final id in ids) {
        if (type == 1 && addedFolders.contains(id)) continue;
        final res = await widget.selectFolderCallback!(id, type);
        if (!mounted || res.error) return res;
        if (type == 1) setState(() => addedFolders.add(id));
        widget.setFavorite(true);
      }
      return const Res(true);
    }, successMessage: "添加收藏成功".tl);
  }

  Future<void> _removeLocalFavorites(List<String> ids,
      {bool closeOnSuccess = true}) {
    return _runFavoriteAction(() async {
      for (final id in ids) {
        await LocalFavoritesManager().deleteComic(id, widget.localFavoriteItem);
        if (!mounted) return const Res(true);
        setState(() {
          addedFolders.remove(id);
          if (page == 1) selected.remove(id);
        });
        if (addedFolders.isEmpty &&
            platformFavorite != true &&
            favoritedFolders.isEmpty) {
          widget.setFavorite(false);
        }
      }
      return const Res(true);
    }, successMessage: "取消收藏成功".tl, closeOnSuccess: closeOnSuccess);
  }

  Future<void> _cancelPlatformFavorite([String? folder]) {
    return _runFavoriteAction(
      () => folder == null
          ? widget.cancelPlatformFavorite!()
          : widget.cancelPlatformFavoriteWithFolder!(folder),
      successMessage: "取消收藏成功".tl,
      onSuccess: () {
        if (folder != null) favoritedFolders.remove(folder);
        if (addedFolders.isEmpty &&
            (folder == null || favoritedFolders.isEmpty)) {
          widget.setFavorite(false);
        }
        if (folder == null) platformFavorite = false;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.havePlatformFavorite || page != 0);

    Widget buildFolder(String name, String id, int p) {
      bool isSelected = page == p && selected.contains(id);
      return InkWell(
        onTap: () => setState(() {
          if (page != p) selected.clear();
          page = p;
          if (isSelected) {
            selected.remove(id);
            return;
          }
          if (p == 0 && !widget.multiFolder) {
            selected.clear();
            selected.add(id);
          } else {
            selected.add(id);
          }
        }),
        child: SizedBox(
          height: App.isDesktop ? 42 : 48,
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Icon(
                  isSelected ? Icons.folder : Icons.folder_outlined,
                  size: App.isDesktop ? 24 : 28,
                  color: Theme.of(context).colorScheme.secondary,
                ),
                const SizedBox(
                  width: 12,
                ),
                Text(name),
                if ((addedFolders.contains(name) && p == 1) ||
                    (favoritedFolders.contains(id) && p == 0))
                  const SizedBox(
                    width: 12,
                  ),
                if ((addedFolders.contains(name) && p == 1) ||
                    (favoritedFolders.contains(id) && p == 0))
                  Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.tertiaryContainer,
                      borderRadius: const BorderRadius.all(Radius.circular(16)),
                    ),
                    child: Center(
                      child: Text("已收藏".tl),
                    ),
                  ),
                const Spacer(),
                if (p == 1 && addedFolders.contains(name))
                  GestureDetector(
                    onTap: () => unawaited(
                        _removeLocalFavorites([id], closeOnSuccess: false)),
                    child: Container(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.errorContainer,
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                      ),
                      child: Center(
                        child: Text(
                          "取消收藏".tl,
                          style: TextStyle(
                            fontSize: 12,
                            color:
                                Theme.of(context).colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (isSelected) ...[
                  const SizedBox(width: 8),
                  const AnimatedCheckIcon(),
                ]
              ],
            ),
          ),
        ),
      );
    }

    Widget button = Button.filled(
      isLoading: isAdding,
      disabled: selected.isEmpty ||
          widget.selectFolderCallback == null ||
          (page == 0 && widget.needLoadFolderData && !loadedData),
      onPressed: _addToSelectedFolders,
      child: Text("收藏".tl),
    );

    Widget platform = SingleChildScrollView(
      child: Column(
        children: List.generate(
            folders.length,
            (index) => buildFolder(folders.values.elementAt(index),
                folders.keys.elementAt(index), 0)),
      ),
    );

    if (platformFavorite == true && !widget.multiFolder) {
      platform = Center(
        child: Text("已收藏".tl),
      );
      if (page == 0) {
        button = Button.filled(
          isLoading: isAdding,
          disabled: widget.cancelPlatformFavorite == null,
          onPressed: _cancelPlatformFavorite,
          child: Text("取消收藏".tl),
        );
      }
    }

    if (page == 1 &&
        selected.isNotEmpty &&
        selected.every((e) => addedFolders.contains(e))) {
      button = Button.filled(
        isLoading: isAdding,
        onPressed: () async => _removeLocalFavorites(List.of(selected)),
        child: Text("取消收藏".tl),
      );
    } else if (page == 0 &&
        widget.multiFolder &&
        selected.isEmpty &&
        platformFavorite == true &&
        widget.cancelPlatformFavorite != null) {
      button = Button.filled(
        isLoading: isAdding,
        onPressed: () async => _cancelPlatformFavorite(),
        child: Text("取消收藏".tl),
      );
    } else if (page == 0 &&
        selected.length == 1 &&
        favoritedFolders.contains(selected[0]) &&
        (!widget.multiFolder ||
            widget.cancelPlatformFavoriteWithFolder != null)) {
      button = Button.filled(
        isLoading: isAdding,
        disabled: widget.cancelPlatformFavoriteWithFolder == null,
        onPressed: () async => _cancelPlatformFavorite(selected.single),
        child: Text("取消收藏".tl),
      );
    }

    if (widget.havePlatformFavorite &&
        widget.needLoadFolderData &&
        !loadedData) {
      platform = _folderError != null
          ? NetworkError(
              message: _folderError!,
              retry: () => unawaited(_loadFolders()),
              withAppbar: false,
            )
          : const Center(child: CircularProgressIndicator());
    }

    Widget local;

    final localFolders = _localFolderNames;

    var children = List.generate(localFolders.length,
        (index) => buildFolder(localFolders[index], localFolders[index], 1));
    children.add(SizedBox(
      height: 56,
      width: double.infinity,
      child: Center(
        child: TextButton(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text("新建".tl),
              const SizedBox(
                width: 4,
              ),
              const Icon(Icons.add),
            ],
          ),
          onPressed: () => showDialog(
              context: App.globalContext!,
              builder: (_) => const CreateFolderDialog()).then((value) {
            _refreshLocalFolderNames();
          }),
        ),
      ),
    ));
    local = SingleChildScrollView(
      child: Column(
        children: children,
      ),
    );

    return Column(
      children: [
        TabBar(
          controller: _tabController,
          tabs: [
            if (widget.havePlatformFavorite)
              Tab(
                text: "网络".tl,
              ),
            Tab(
              text: "本地".tl,
            ),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              if (widget.havePlatformFavorite) platform,
              local,
            ],
          ),
        ),
        SizedBox(
          height: 60,
          child: Center(
            child: button,
          ),
        ),
        SizedBox(
          height: MediaQuery.of(context).padding.bottom,
        )
      ],
    );
  }
}

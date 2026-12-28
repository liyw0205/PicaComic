import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/comment.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/picacg/comments_page.dart' show showReply;
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/foundation/widget_utils.dart';

typedef PicacgUserCommentsLoader = Future<Res<PicacgUserComments>> Function(
    int page);
typedef PicacgSessionReader = String Function();

String _readPicacgSession() {
  final current = network;
  return sha256
      .convert(utf8.encode('${current.token}\u0000${current.user?.id ?? ''}'))
      .toString();
}

class PicacgMyCommentsLogic extends StateController {
  PicacgMyCommentsLogic({
    PicacgUserCommentsLoader? loader,
    PicacgSessionReader? sessionReader,
    bool monitorSession = true,
  })  : _loader = loader ?? network.getMyComments,
        _sessionReader = sessionReader ?? _readPicacgSession,
        _session = (sessionReader ?? _readPicacgSession)() {
    if (monitorSession) {
      _sessionTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => checkSession(),
      );
    }
  }

  final PicacgUserCommentsLoader _loader;
  final PicacgSessionReader _sessionReader;
  Timer? _sessionTimer;
  String _session;
  int _requestGeneration = 0;
  int? _retryPage;
  bool _retryAppend = false;

  bool isLoading = true;
  bool loading = false;
  bool hasLoaded = false;
  int page = 1;
  int pages = 0;
  List<PicacgUserComment> items = const [];
  String? errorMessage;

  void checkSession() {
    if (isDisposed) return;
    final session = _sessionReader();
    if (session == _session) return;
    _session = session;
    ++_requestGeneration;
    page = 1;
    pages = 0;
    items = const [];
    isLoading = true;
    loading = false;
    hasLoaded = false;
    errorMessage = null;
    _retryPage = null;
    _retryAppend = false;
    update();
    unawaited(loadPage(1));
  }

  Future<void> loadInitial() => loadPage(1);

  Future<void> refreshPage() => loadPage(1);

  Future<void> loadNextPage() {
    if (page >= pages) return Future.value();
    return _loadPage(page + 1, append: true);
  }

  Future<void> retry() =>
      _loadPage(_retryPage ?? (hasLoaded ? page + 1 : 1), append: _retryAppend);

  Future<void> loadPage(int targetPage) => _loadPage(targetPage);

  Future<void> _loadPage(int targetPage, {bool append = false}) async {
    if (isDisposed || loading) return;
    checkSession();
    if (isDisposed || loading) return;
    if (_sessionReader() != _session) return;
    final target = targetPage.clamp(1, pages > 0 ? pages : targetPage).toInt();
    final session = _session;
    final generation = ++_requestGeneration;
    loading = true;
    isLoading = !hasLoaded;
    errorMessage = null;
    update();
    try {
      var result = await _loader(target);
      if (!_isCurrent(generation, session)) return;
      if (!result.success) {
        _recordFailure(target, append, result.errorMessageWithoutNull);
        return;
      }

      var data = result.data;
      if (data.pages > 0 && target > data.pages) {
        final fallbackPage = data.pages;
        result = await _loader(fallbackPage);
        if (!_isCurrent(generation, session)) return;
        if (!result.success) {
          _recordFailure(fallbackPage, append, result.errorMessageWithoutNull);
          return;
        }
        data = result.data;
      }

      page = data.page;
      pages = data.pages;
      if (append) {
        final seen = items.map((item) => item.id).toSet();
        items = List.unmodifiable([
          ...items,
          ...data.items.where((item) => seen.add(item.id)),
        ]);
      } else {
        items = data.items;
      }
      hasLoaded = true;
      _retryPage = null;
      _retryAppend = false;
      errorMessage = null;
    } catch (_) {
      if (!_isCurrent(generation, session)) return;
      _recordFailure(target, append, '网络错误'.tl);
    } finally {
      if (!isDisposed && generation == _requestGeneration) {
        loading = false;
        isLoading = false;
        update();
      }
    }
  }

  bool _isCurrent(int generation, String session) {
    if (isDisposed || generation != _requestGeneration) return false;
    if (_sessionReader() == session && _session == session) return true;
    checkSession();
    return false;
  }

  void _recordFailure(int target, bool append, String message) {
    _retryPage = target;
    _retryAppend = append;
    errorMessage = message;
  }

  @override
  void dispose() {
    ++_requestGeneration;
    _sessionTimer?.cancel();
    super.dispose();
  }
}

class PicacgMyCommentsPage extends StatelessWidget {
  const PicacgMyCommentsPage({
    super.key,
    this.loader,
    this.sessionReader,
    this.monitorSession = true,
  });

  final PicacgUserCommentsLoader? loader;
  final PicacgSessionReader? sessionReader;
  final bool monitorSession;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('我的评论'.tl),
        actions: [
          IconButton(
            tooltip: '刷新'.tl,
            onPressed: () {
              final logic =
                  StateController.find<PicacgMyCommentsLogic>(tag: this);
              unawaited(logic.refreshPage());
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: StateBuilder<PicacgMyCommentsLogic>(
        tag: this,
        init: PicacgMyCommentsLogic(
          loader: loader,
          sessionReader: sessionReader,
          monitorSession: monitorSession,
        ),
        initState: (logic) => unawaited(logic.loadInitial()),
        builder: (logic) {
          if (logic.isLoading && !logic.hasLoaded) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!logic.hasLoaded) {
            return NetworkError(
              message: logic.errorMessage ?? '网络错误'.tl,
              retry: () => unawaited(logic.retry()),
              withAppbar: false,
            );
          }
          return Column(
            children: [
              if (logic.loading) const LinearProgressIndicator(),
              if (logic.errorMessage != null)
                MaterialBanner(
                  content: InlineError(logic.errorMessage!),
                  actions: [
                    TextButton(
                      onPressed:
                          logic.loading ? null : () => unawaited(logic.retry()),
                      child: Text('重试'.tl),
                    ),
                  ],
                ),
              Expanded(
                child: logic.items.isEmpty
                    ? Center(child: Text('暂无评论'.tl))
                    : NotificationListener<ScrollNotification>(
                        onNotification: (notification) {
                          if (notification.metrics.extentAfter < 320 &&
                              !logic.loading &&
                              logic.page < logic.pages) {
                            unawaited(logic.loadNextPage());
                          }
                          return false;
                        },
                        child: RefreshIndicator(
                          onRefresh: logic.refreshPage,
                          child: ListView.builder(
                            physics: const AlwaysScrollableScrollPhysics(),
                            itemCount: logic.items.length +
                                (logic.page < logic.pages ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index == logic.items.length) {
                                return const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Center(
                                      child: CircularProgressIndicator()),
                                );
                              }
                              return _PicacgUserCommentTile(
                                item: logic.items[index],
                              );
                            },
                          ),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PicacgUserCommentTile extends StatelessWidget {
  const _PicacgUserCommentTile({required this.item});

  final PicacgUserComment item;

  @override
  Widget build(BuildContext context) {
    final profile = network.user;
    return Column(
      children: [
        CommentTile(
          avatarUrl: profile?.avatarUrl,
          frameUrl: profile?.frameUrl,
          name: profile?.name ?? 'Unknown',
          content: item.content,
          slogan: profile?.slogan,
          level: profile?.level,
          time: _formatTime(item.time),
          likes: item.likes,
          liked: item.isLiked,
          comments: item.replies,
          onTap: () => showReply(context, item.id, item.toComment(profile)),
        ),
        ListTile(
          contentPadding: const EdgeInsetsDirectional.only(start: 72, end: 12),
          dense: true,
          leading: const Icon(Icons.menu_book_outlined),
          title: Text(item.comicTitle,
              maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text('打开作品'.tl),
          onTap: () => context.to(() => ComicPage(
                sourceKey: 'picacg',
                id: item.comicId,
              )),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

String _formatTime(String value) {
  final date = DateTime.tryParse(value);
  if (date == null) return value;
  final local = date.isUtc ? date.toLocal() : date;
  String two(int number) => number.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}  '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

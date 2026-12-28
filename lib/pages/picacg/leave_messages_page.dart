import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pica_comic/components/comment.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/picacg/comments_page.dart' show showReply;
import 'package:pica_comic/tools/translations.dart';

typedef PicacgLeaveMessagesLoader = Future<Res<LeaveMessages>> Function(
    int page);
typedef PicacgLeaveMessageSender = Future<bool> Function(String content);
typedef PicacgLeaveMessageLiker = Future<bool> Function(String commentId);

class PicacgLeaveMessagesLogic extends StateController {
  PicacgLeaveMessagesLogic({
    PicacgLeaveMessagesLoader? loader,
    PicacgLeaveMessageSender? sender,
    PicacgLeaveMessageLiker? liker,
  })  : _loader = loader ?? network.getLeaveMessages,
        _sender = sender ?? network.sendLeaveMessage,
        _liker = liker ?? network.likeOrUnlikeComment;

  final PicacgLeaveMessagesLoader _loader;
  final PicacgLeaveMessageSender _sender;
  final PicacgLeaveMessageLiker _liker;
  final controller = TextEditingController();

  bool isLoading = true;
  bool loading = false;
  bool hasLoaded = false;
  bool sending = false;
  int page = 1;
  int pages = 1;
  List<LeaveMessageItem> items = const [];
  String? errorMessage;
  int? _retryPage;
  int _requestGeneration = 0;

  Future<void> loadPage(int targetPage) async {
    if (isDisposed || loading || sending) return;
    final target = targetPage.clamp(1, math.max(1, pages)).toInt();
    final generation = ++_requestGeneration;
    loading = true;
    isLoading = !hasLoaded;
    errorMessage = null;
    update();
    try {
      var result = await _loader(target);
      if (isDisposed || generation != _requestGeneration) return;
      if (!result.success) {
        _recordLoadFailure(target, result.errorMessageWithoutNull);
        return;
      }

      var data = result.data;
      if (data.pages > 0 && target > data.pages) {
        result = await _loader(data.pages);
        if (isDisposed || generation != _requestGeneration) return;
        if (!result.success) {
          _recordLoadFailure(data.pages, result.errorMessageWithoutNull);
          return;
        }
        data = result.data;
      }
      page = math.max(1, data.page).toInt();
      pages = math.max(1, data.pages).toInt();
      items = data.items;
      hasLoaded = true;
      _retryPage = null;
      errorMessage = null;
    } catch (_) {
      if (isDisposed || generation != _requestGeneration) return;
      _recordLoadFailure(target, '网络错误'.tl);
    } finally {
      if (!isDisposed && generation == _requestGeneration) {
        loading = false;
        isLoading = false;
        update();
      }
    }
  }

  void _recordLoadFailure(int target, String message) {
    _retryPage = target;
    errorMessage = message;
  }

  Future<void> retry() => loadPage(_retryPage ?? page);

  Future<void> refreshPage() => loadPage(1);

  Future<void> send() async {
    if (isDisposed || sending || loading) return;
    final content = controller.text.trim();
    if (content.length < 2) {
      showToast(message: '评论至少需要2个字'.tl);
      return;
    }
    sending = true;
    update();
    try {
      final sent = await _sender(content);
      if (isDisposed) return;
      if (!sent) {
        showToast(message: '网络错误'.tl);
        return;
      }
      controller.clear();
      sending = false;
      await loadPage(1);
    } catch (_) {
      if (!isDisposed) showToast(message: '网络错误'.tl);
    } finally {
      if (!isDisposed) {
        sending = false;
        update();
      }
    }
  }

  Future<void> like(LeaveMessageItem item) async {
    if (isDisposed) return;
    try {
      if (!await _liker(item.comment.id) || isDisposed) {
        showToast(message: '网络错误'.tl);
        return;
      }
      item.comment.isLiked = !item.comment.isLiked;
      item.comment.likes += item.comment.isLiked ? 1 : -1;
      update();
    } catch (_) {
      if (!isDisposed) showToast(message: '网络错误'.tl);
    }
  }

  @override
  void dispose() {
    _requestGeneration++;
    controller.dispose();
    super.dispose();
  }
}

class PicacgLeaveMessagesPage extends StatelessWidget {
  const PicacgLeaveMessagesPage({
    super.key,
    this.loader,
    this.sender,
    this.liker,
  });

  final PicacgLeaveMessagesLoader? loader;
  final PicacgLeaveMessageSender? sender;
  final PicacgLeaveMessageLiker? liker;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('留言板'.tl)),
      body: StateBuilder<PicacgLeaveMessagesLogic>(
        tag: this,
        init: PicacgLeaveMessagesLogic(
          loader: loader,
          sender: sender,
          liker: liker,
        ),
        initState: (logic) => unawaited(logic.loadPage(1)),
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
              _LeaveMessagePagination(logic: logic),
              if (logic.errorMessage != null)
                MaterialBanner(
                  content: InlineError(logic.errorMessage!),
                  actions: [
                    TextButton(
                      onPressed: logic.loading || logic.sending
                          ? null
                          : () => unawaited(logic.retry()),
                      child: Text('重试'.tl),
                    ),
                  ],
                ),
              Expanded(
                child: logic.items.isEmpty
                    ? Center(child: Text('暂无留言'.tl))
                    : ListView.builder(
                        itemCount: logic.items.length,
                        itemBuilder: (context, index) {
                          final item = logic.items[index];
                          final comment = item.comment;
                          final floor = item.floor == null
                              ? '置顶'.tl
                              : '${item.floor}${'楼'.tl}';
                          return CommentTile(
                            avatarUrl: comment.avatarUrl,
                            frameUrl: comment.frame,
                            name: comment.name,
                            content: comment.text,
                            slogan: comment.slogan,
                            level: comment.level,
                            time: '$floor  ${_formatTime(comment.time)}',
                            like: () => unawaited(logic.like(item)),
                            likes: comment.likes,
                            liked: comment.isLiked,
                            comments: comment.reply,
                            onTap: () =>
                                showReply(context, comment.id, comment),
                          );
                        },
                      ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: logic.controller,
                          enabled: !logic.sending,
                          minLines: 1,
                          maxLines: 4,
                          decoration: InputDecoration(
                            hintText: '留言'.tl,
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: '发送'.tl,
                        onPressed: logic.loading || logic.sending
                            ? null
                            : () => unawaited(logic.send()),
                        icon: logic.sending
                            ? const SizedBox.square(
                                dimension: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.send),
                      ),
                    ],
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

class _LeaveMessagePagination extends StatelessWidget {
  const _LeaveMessagePagination({required this.logic});

  final PicacgLeaveMessagesLogic logic;

  Future<void> _choosePage(BuildContext context) async {
    final selected = await showDialog<int>(
      context: context,
      builder: (_) => _LeaveMessagePageDialog(
        initialPage: logic.page,
        pages: logic.pages,
      ),
    );
    if (selected != null) await logic.loadPage(selected);
  }

  @override
  Widget build(BuildContext context) {
    final disabled = logic.loading || logic.sending;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '上一页'.tl,
            onPressed: disabled || logic.page <= 1
                ? null
                : () => unawaited(logic.loadPage(logic.page - 1)),
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: TextButton.icon(
              onPressed: disabled ? null : () => _choosePage(context),
              icon: const Icon(Icons.edit_outlined),
              label: Text('${logic.page} / ${logic.pages}'),
            ),
          ),
          IconButton(
            tooltip: '下一页'.tl,
            onPressed: disabled || logic.page >= logic.pages
                ? null
                : () => unawaited(logic.loadPage(logic.page + 1)),
            icon: const Icon(Icons.chevron_right),
          ),
          IconButton(
            tooltip: '刷新'.tl,
            onPressed: disabled ? null : () => unawaited(logic.refreshPage()),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }
}

class _LeaveMessagePageDialog extends StatefulWidget {
  const _LeaveMessagePageDialog({
    required this.initialPage,
    required this.pages,
  });

  final int initialPage;
  final int pages;

  @override
  State<_LeaveMessagePageDialog> createState() =>
      _LeaveMessagePageDialogState();
}

class _LeaveMessagePageDialogState extends State<_LeaveMessagePageDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialPage.toString());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('跳转页码'.tl),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: '页码'.tl,
          hintText: '1-${widget.pages}',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('取消'.tl),
        ),
        FilledButton(
          onPressed: () {
            final value = int.tryParse(_controller.text);
            if (value == null || value < 1 || value > widget.pages) {
              showToast(message: '页码无效'.tl);
              return;
            }
            Navigator.pop(context, value);
          },
          child: Text('确认'.tl),
        ),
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

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;

import '../foundation/comment_snapshots/capture.dart';
import '../foundation/comment_snapshots/online.dart';
import '../foundation/comment_snapshots/store.dart';
import '../foundation/log.dart';
import '../network/network_logging.dart';
import '../tools/translations.dart';

String _scopeTitle(CommentSnapshotScope scope, String? chapterTitle) {
  final parts = <String>[
    if (scope.kind == CommentSnapshotKind.chapter)
      chapterTitle ?? '${'章节'.tl} ${scope.chapterId}'
    else
      '作品评论'.tl,
    if (scope.subId != null) '${'范围'.tl}: ${scope.subId}',
    if (scope.replyId != null) '${'回复'.tl}: ${scope.replyId}',
  ];
  return parts.join(' / ');
}

String _savedStatus(CommentSnapshot snapshot) =>
    '${'已保存'.tl} ${snapshot.savedPageCount} ${'页'.tl} · '
    '${snapshot.isComplete ? '完整'.tl : '部分'.tl}';

class SavedCommentsPage extends StatefulWidget {
  const SavedCommentsPage(
      {required this.source,
      required this.comicId,
      required this.title,
      this.chapterId,
      this.store,
      super.key});
  final String source, comicId, title;
  final String? chapterId;
  final CommentSnapshotStore? store;

  @override
  State<SavedCommentsPage> createState() => _SavedCommentsPageState();
}

class _SavedCommentsPageState extends State<SavedCommentsPage> {
  late final _store = widget.store ?? CommentSnapshotStore.instance;
  List<CommentSnapshot> _items = [];
  bool _more = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _load();
  }

  void _changed() {
    if (mounted) setState(() => _load());
  }

  void _load({bool more = false}) {
    if (!_store.isOpen) return;
    try {
      final items = _store.forBook(widget.source, widget.comicId,
          afterKey: more && _items.isNotEmpty ? _items.last.scope.key : null);
      _items = more ? [..._items, ...items] : items;
      _more = items.length == 60;
      _error = null;
    } catch (error) {
      _error = safeNetworkError(error);
    }
  }

  void _open(CommentSnapshotScope scope) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => SavedCommentThreadPage(scope: scope, store: _store)));
  }

  @override
  void didUpdateWidget(covariant SavedCommentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.comicId != widget.comicId) {
      _items = [];
      _more = false;
      _error = null;
      _load();
    }
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('已保存评论'.tl)),
        body: SafeArea(
            top: false,
            child: Column(children: [
              ListTile(
                  title: Text(widget.title), subtitle: Text(widget.source)),
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.all(16), child: Text(_error!)),
              Expanded(
                  child: _items.isEmpty
                      ? Center(child: Text('尚未保存评论'.tl))
                      : ListView.builder(
                          itemCount: _items.length + (_more ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index == _items.length) {
                              return Center(
                                  child: TextButton.icon(
                                      icon: const Icon(Icons.expand_more),
                                      label: Text('加载更多'.tl),
                                      onPressed: () =>
                                          setState(() => _load(more: true))));
                            }
                            final item = _items[index];
                            return ListTile(
                                selected: widget.chapterId != null &&
                                    item.scope.chapterId == widget.chapterId,
                                leading: Icon(item.locked
                                    ? Icons.lock_outline
                                    : Icons.comment_outlined),
                                title: Text(
                                    _scopeTitle(item.scope, item.chapterTitle)),
                                subtitle: Text(
                                    '${_savedStatus(item)}\n${item.savedAt.toLocal()}'),
                                isThreeLine: true,
                                onTap: () => _open(item.scope));
                          })),
              if (_items.isEmpty &&
                  commentSnapshotRefresher(CommentSnapshotScope.comic(
                          widget.source, widget.comicId)) !=
                      null)
                TextButton.icon(
                    icon: const Icon(Icons.comment_outlined),
                    label: Text('作品评论'.tl),
                    onPressed: () => _open(CommentSnapshotScope.comic(
                        widget.source, widget.comicId))),
            ])),
      );
}

class SavedCommentThreadPage extends StatefulWidget {
  const SavedCommentThreadPage({required this.scope, this.store, super.key});
  final CommentSnapshotScope scope;
  final CommentSnapshotStore? store;

  @override
  State<SavedCommentThreadPage> createState() => _SavedCommentThreadPageState();
}

class _SavedCommentThreadPageState extends State<SavedCommentThreadPage> {
  late final _store = widget.store ?? CommentSnapshotStore.instance;
  late final _capture = CommentSnapshotCapture(store: _store);
  CommentSnapshot? _saved;
  CommentSnapshotPage? _page, _online;
  int _number = 1;
  bool _busy = false;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _capture.bindRoute(ModalRoute.of(context));
  }

  @override
  void didUpdateWidget(covariant SavedCommentThreadPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) {
      _generation++;
      _capture.cancel();
      _online = null;
      _busy = false;
      _number = 1;
      _saved = null;
      _page = null;
      _error = null;
      _load();
    }
  }

  void _changed() {
    if (mounted) setState(_load);
  }

  void _load() {
    if (!_store.isOpen) return;
    try {
      final saved = _store.snapshot(widget.scope);
      if (saved?.version != _saved?.version) {
        _number = saved?.firstSavedPage ?? 1;
        _online = null;
      }
      _saved = saved;
      _page = saved == null ? null : _store.readPage(widget.scope, _number);
      _error = null;
    } catch (error) {
      _error = safeNetworkError(error);
    }
  }

  Future<void> _refresh() async {
    final loader = commentSnapshotRefresher(widget.scope);
    if (_busy || loader == null || !_store.isOpen) return;
    final generation = ++_generation;
    final run = _capture.start(widget.scope,
        automatic: false,
        title: _saved?.title,
        chapterTitle: _saved?.chapterTitle,
        isCurrent: () => mounted && generation == _generation);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await loader();
      if (!_capture.accepts(run)) return;
      if (result.error) {
        setState(() => _error = '评论刷新失败，已保留旧版本'.tl);
        return;
      }
      final page = result.data;
      final saved = await _capture.save(
          run, page.page, page.comments, (comment) => comment,
          maxPage: page.maxPage, endReached: page.endReached);
      if (!mounted || generation != _generation) return;
      if (saved == CommentSnapshotSaveResult.saved) {
        setState(() {
          _online = null;
          _number = 1;
          _load();
        });
      } else if (saved == CommentSnapshotSaveResult.locked) {
        setState(() => _online = page);
      } else if (saved == null) {
        setState(() => _error = '评论保存失败，已保留旧版本'.tl);
      }
    } catch (error) {
      Log.warning('CommentSnapshots', safeNetworkError(error));
      if (mounted && _capture.accepts(run)) {
        setState(() => _error = '评论刷新失败，已保留旧版本'.tl);
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _lock(bool value) async {
    if (_busy) return;
    final version = _saved?.version;
    setState(() => _busy = true);
    try {
      await _store.setLocked(widget.scope, value, expectedVersion: version);
    } catch (error) {
      if (mounted) setState(() => _error = safeNetworkError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    if (_busy) return;
    final scope = widget.scope;
    final version = _saved?.version;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: Text('删除已保存评论'.tl),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text('取消'.tl)),
                TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text('删除'.tl))
              ],
            ));
    if (confirmed != true || !mounted || _busy || widget.scope != scope) return;
    setState(() => _busy = true);
    try {
      final deleted = await _store.delete(scope, expectedVersion: version);
      if (!deleted && mounted && _saved != null) {
        setState(() => _error = '已保存版本已变化，请重新确认'.tl);
      }
    } catch (error) {
      if (mounted) setState(() => _error = safeNetworkError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _generation++;
    _capture.cancel();
    _store.removeListener(_changed);
    super.dispose();
  }

  void _go(int number) => setState(() {
        _number = number;
        _load();
      });

  @override
  Widget build(BuildContext context) {
    final page = _online ?? _page;
    final saved = _saved;
    final previous = _online == null && _store.isOpen
        ? _store.adjacentPage(widget.scope, _number, previous: true)
        : null;
    final next = _online == null && _store.isOpen
        ? _store.adjacentPage(widget.scope, _number)
        : null;
    return Scaffold(
      appBar: AppBar(title: Text('已保存评论'.tl), actions: [
        IconButton(
            tooltip: '在线刷新'.tl,
            onPressed: _busy ||
                    !_store.isOpen ||
                    commentSnapshotRefresher(widget.scope) == null
                ? null
                : _refresh,
            icon: _busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh)),
        if (saved != null)
          IconButton(
              tooltip: '删除'.tl,
              onPressed: _busy || !_store.isOpen ? null : _delete,
              icon: const Icon(Icons.delete_outline)),
      ]),
      body: SafeArea(
          top: false,
          child: Column(children: [
            ListTile(
                title: Text(_scopeTitle(widget.scope, saved?.chapterTitle)),
                subtitle: Text(saved == null
                    ? widget.scope.comicId
                    : '${_savedStatus(saved)}\n${saved.savedAt.toLocal()}')),
            if (saved != null)
              SwitchListTile(
                  title: Text('保留已保存版本'.tl),
                  value: saved.locked,
                  secondary: const Icon(Icons.lock_outline),
                  onChanged: _busy || !_store.isOpen ? null : _lock),
            if (_online != null)
              ListTile(
                  title: Text('在线结果，已保存版本未变'.tl),
                  trailing: TextButton(
                      onPressed: () => setState(() => _online = null),
                      child: Text('查看已保存'.tl))),
            if (_error != null)
              Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
            Expanded(
                child: page == null
                    ? Center(child: Text('尚未保存评论'.tl))
                    : page.comments.isEmpty
                        ? Center(child: Text('暂无评论'.tl))
                        : ListView.builder(
                            key: ValueKey((_saved?.version, _number, _online)),
                            itemCount: page.comments.length,
                            itemBuilder: (context, index) => _SavedCommentView(
                                comment: page.comments[index],
                                scope: widget.scope,
                                store: _store))),
            SizedBox(
                height: 56,
                child: Row(children: [
                  IconButton(
                      tooltip: '上一页'.tl,
                      onPressed: previous == null ? null : () => _go(previous),
                      icon: const Icon(Icons.chevron_left)),
                  Expanded(
                      child: Text(
                          '${'第'.tl} ${_online == null ? _number : 1} ${'页'.tl}',
                          textAlign: TextAlign.center)),
                  IconButton(
                      tooltip: '下一页'.tl,
                      onPressed: next == null ? null : () => _go(next),
                      icon: const Icon(Icons.chevron_right)),
                ])),
          ])),
    );
  }
}

class _SavedCommentView extends StatelessWidget {
  const _SavedCommentView(
      {required this.comment, required this.scope, required this.store});
  final SavedComment comment;
  final CommentSnapshotScope scope;
  final CommentSnapshotStore store;

  @override
  Widget build(BuildContext context) {
    final reply =
        comment.id?.trim().isNotEmpty == true ? scope.reply(comment.id!) : null;
    final savedReply =
        reply == null || !store.isOpen ? null : store.snapshot(reply);
    var content = comment.content;
    if (scope.source == 'ehentai') {
      final fragment = html.parseFragment(content);
      for (final element in fragment.querySelectorAll('script,style')) {
        element.remove();
      }
      for (final element in fragment.querySelectorAll('br')) {
        element.replaceWith(dom.Text('\n'));
      }
      for (final element in fragment.querySelectorAll('p,div,li,blockquote')) {
        element.append(dom.Text('\n'));
      }
      content = (fragment.text ?? '').trimRight();
    }
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(comment.userName,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            SelectableText(content),
            const SizedBox(height: 8),
            Wrap(spacing: 12, runSpacing: 4, children: [
              if (comment.time != null)
                Text(comment.time!,
                    style: Theme.of(context).textTheme.bodySmall),
              if (comment.score != null) Text('${'评分'.tl}: ${comment.score}'),
              if (comment.likes != null) Text('${'点赞'.tl}: ${comment.likes}'),
              if (comment.replyCount != null)
                Text('${'回复'.tl}: ${comment.replyCount}'),
            ]),
            if (savedReply != null)
              TextButton.icon(
                  icon: const Icon(Icons.reply),
                  label: Text('已保存回复'.tl),
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => SavedCommentThreadPage(
                              scope: reply!, store: store)))),
            if (comment.replies.isNotEmpty)
              ExpansionTile(
                  title: Text('${'已保存回复'.tl} (${comment.replies.length})'),
                  children: [
                    for (final child in comment.replies)
                      _SavedCommentView(
                          comment: child, scope: scope, store: store)
                  ]),
          ],
        ));
  }
}

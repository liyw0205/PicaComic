import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../comic_source/comic_source.dart';
import '../foundation/app.dart';
import '../foundation/follow_updates/checker.dart';
import '../foundation/follow_updates/snapshot.dart';
import '../foundation/local_favorites.dart';
import '../tools/time.dart';
import 'comic_page.dart';
import 'reader/comic_reading_page.dart';
import 'reader/follow_update_reader.dart';
import '../network/network_logging.dart';

enum _Filter { all, reminders, errors }

class FollowUpdatesTile extends StatefulWidget {
  const FollowUpdatesTile({super.key, this.store, this.onTap});

  final LocalFavoritesManager? store;
  final VoidCallback? onTap;

  @override
  State<FollowUpdatesTile> createState() => _FollowUpdatesTileState();
}

class _FollowUpdatesTileState extends State<FollowUpdatesTile> {
  late final store = widget.store ?? LocalFavoritesManager();
  String? folder;
  int reminders = 0;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _read();
    store.followUpdatesVersion.addListener(_refresh);
  }

  void _read() {
    try {
      folder = store.followUpdatePreferences.folder;
      reminders =
          folder == null ? 0 : store.followUpdateFolder(folder!).reminders;
      failed = false;
    } catch (_) {
      reminders = 0;
      failed = true;
    }
  }

  void _refresh() => setState(_read);

  @override
  void dispose() {
    store.followUpdatesVersion.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
      leading: const Icon(Icons.notifications_outlined),
      title: Text(failed ? '收藏追更' : '收藏追更 ($reminders)'),
      subtitle: Text(failed ? '无法读取追更记录' : folder ?? '未选择收藏夹',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right),
      onTap: widget.onTap ??
          () => App.to(context, () => FollowUpdatesPage(store: store)));
}

class FollowUpdatesPage extends StatefulWidget {
  const FollowUpdatesPage(
      {super.key,
      this.store,
      this.checker,
      this.openDetail,
      this.reader,
      this.openReader});

  final LocalFavoritesManager? store;
  final FollowUpdateChecker? checker;
  final void Function(WorkKey, FavoriteItem)? openDetail;
  final FollowUpdateReader? reader;
  final Future<void> Function(FollowUpdateReadSession)? openReader;

  @override
  State<FollowUpdatesPage> createState() => _FollowUpdatesPageState();
}

class _FollowUpdatesPageState extends State<FollowUpdatesPage> {
  late final store = widget.store ?? LocalFavoritesManager();
  late final checker = widget.checker ?? FollowUpdateChecker.instance;
  var preferences = const FollowUpdatePreferences();
  List<String> folders = [];
  FollowUpdateFolder? data;
  String? dataError;
  _Filter filter = _Filter.all;
  bool saving = false;
  bool starting = false;
  bool opening = false;

  @override
  void initState() {
    super.initState();
    _read();
    store.followUpdatesVersion.addListener(_refreshData);
    checker.addListener(_refreshProgress);
  }

  void _read() {
    try {
      preferences = store.followUpdatePreferences;
      folders = store.folderNames;
      final folder = preferences.folder;
      data = folder == null || !folders.contains(folder)
          ? null
          : store.followUpdateFolder(folder);
      dataError = null;
    } catch (_) {
      data = null;
      dataError = '无法读取追更记录，请重试';
    }
  }

  void _refreshData() => setState(_read);
  void _refreshProgress() => setState(() {});

  @override
  void dispose() {
    store.followUpdatesVersion.removeListener(_refreshData);
    checker.removeListener(_refreshProgress);
    super.dispose();
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _configure(
      {required String? folder,
      required bool automatic,
      required int hours}) async {
    if (saving || checker.pausedForRestore) return;
    final previousFolder = preferences.folder;
    setState(() => saving = true);
    try {
      await store.configureFollowUpdates(
          folder: folder, automatic: automatic, intervalHours: hours);
      if (previousFolder != folder) checker.cancel();
    } catch (_) {
      _message('追更设置保存失败，已保留原设置');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _check({Iterable<WorkKey>? only}) async {
    final folder = data?.scope.folder;
    if (folder == null || saving || starting || checker.pausedForRestore) {
      return;
    }
    setState(() => starting = true);
    try {
      await checker.checkFolder(folder, only: only);
    } catch (_) {
      _message('无法开始检查，请重新选择收藏夹后重试');
    } finally {
      if (mounted) setState(() => starting = false);
    }
  }

  Map<WorkKey, String> get problems => {
        for (final record in data?.records.values ?? <FollowUpdateRecord>[])
          if (record.problem != null) record.key: record.problem!,
        if (checker.folder == data?.scope.folder) ...checker.errors,
      };

  Future<void> _confirm(
      WorkKey key, FollowUpdateRecord record, FollowUpdateScope scope) async {
    if (saving || checker.pausedForRestore) return;
    final token = record.notificationToken!;
    final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('确认更新提醒'),
                content: Text(record.pendingChapterIds.isEmpty
                    ? '确认这次信息变化？'
                    : '确认本次全部 ${record.pendingChapterIds.length} 个待读章节的提醒？'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('确认')),
                ]));
    if (accepted != true || !mounted) return;
    try {
      if (!await store.confirmFollowUpdate(key, token, scope: scope)) {
        _message('提醒已变化，请查看当前记录');
      }
    } catch (_) {
      _message('确认保存失败，原提醒已保留');
    }
  }

  Future<void> _interval() async {
    final hours = await showDialog<int>(
        context: context,
        builder: (_) => _IntervalDialog(preferences.intervalHours));
    if (hours == null || !mounted) return;
    await _configure(
        folder: preferences.folder,
        automatic: preferences.automatic,
        hours: hours);
  }

  Future<void> _readUpdates(
      WorkKey key, FollowUpdateRecord record, FollowUpdateScope scope) async {
    if (opening || saving || checker.pausedForRestore) return;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted && !checker.pausedForRestore && route?.isCurrent != false;
    final token = record.notificationToken!;
    final chapters = record.baseline!.chapters!
        .where((chapter) => record.pendingChapterIds.contains(chapter.id))
        .toList();
    final chapterId = await showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('新增章节'),
                content: SizedBox(
                    width: double.maxFinite,
                    child: ConstrainedBox(
                        constraints: BoxConstraints(
                            maxHeight: MediaQuery.sizeOf(dialog).height * 0.6),
                        child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: chapters.length,
                            itemBuilder: (_, index) {
                              final chapter = chapters[index];
                              return ListTile(
                                  key: ValueKey(('follow-chapter', chapter.id)),
                                  title: Text(
                                      chapter.title.isEmpty
                                          ? chapter.id
                                          : chapter.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () =>
                                      Navigator.pop(dialog, chapter.id));
                            }))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('取消'))
                ]));
    if (chapterId == null || !current()) return;
    setState(() => opening = true);
    try {
      final result = await (widget.reader ?? FollowUpdateReader()).prepare(
          store: store,
          scope: scope,
          key: key,
          token: token,
          chapterId: chapterId,
          isCurrent: current);
      if (!current()) return;
      if (result.error) {
        _message(result.errorMessageWithoutNull);
        return;
      }
      final session = result.data;
      bool ready() =>
          current() && session.data.followUpdateIntent!.isPending(chapterId);
      if (!await session.prepareHistory(isCurrent: ready) ||
          !mounted ||
          !ready()) {
        return;
      }
      if (widget.openReader != null) {
        await widget.openReader!(session);
      } else {
        await App.to(
            context, () => ComicReadingPage(session.data, 1, session.episode));
      }
    } catch (error) {
      if (current()) {
        _message('无法进入新增章节，原提醒已保留：${safeNetworkError(error)}');
      }
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  void _open(WorkKey key, FavoriteItem item) {
    if (opening) return;
    if (widget.openDetail != null) {
      widget.openDetail!(key, item);
    } else {
      App.to(
          context,
          () => ComicPage(
              sourceKey: key.source, id: key.id, cover: item.coverPath));
    }
  }

  @override
  Widget build(BuildContext context) {
    final errors = problems;
    final works = data?.scope.works ?? <WorkKey, FavoriteItem>{};
    final keys = works.keys.where((key) {
      return switch (filter) {
        _Filter.all => true,
        _Filter.reminders => data?.records[key]?.hasReminder == true,
        _Filter.errors => errors.containsKey(key),
      };
    }).toList();
    final blocked = saving || opening || checker.pausedForRestore;
    final checking = starting || checker.running;
    final selected = preferences.folder;
    final selectedFolder = folders.contains(selected) ? selected : null;
    return Scaffold(
      appBar: AppBar(
          title:
              const Text('收藏追更', maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
                tooltip: '重试失败项',
                onPressed: blocked || checking || errors.isEmpty || data == null
                    ? null
                    : () => _check(only: errors.keys),
                icon: const Icon(Icons.refresh)),
            IconButton(
                tooltip: checking ? '停止检查' : '检查更新',
                onPressed: checking
                    ? checker.cancel
                    : blocked || works.isEmpty
                        ? null
                        : _check,
                icon: Icon(checking ? Icons.stop : Icons.sync)),
          ]),
      body: SafeArea(
        child: CustomScrollView(slivers: [
          if (opening)
            const SliverToBoxAdapter(child: LinearProgressIndicator()),
          SliverToBoxAdapter(
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: DropdownButton<String>(
                      key: const ValueKey('follow-folder'),
                      isExpanded: true,
                      value: selectedFolder,
                      hint: const Text('选择收藏夹'),
                      items: [
                        const DropdownMenuItem<String>(
                            value: null, child: Text('选择收藏夹')),
                        for (final folder in folders)
                          DropdownMenuItem(
                              value: folder,
                              child: Text(folder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: blocked
                          ? null
                          : (folder) => _configure(
                              folder: folder,
                              automatic:
                                  folder != null && preferences.automatic,
                              hours: preferences.intervalHours)))),
          SliverToBoxAdapter(
              child: SwitchListTile(
                  title: const Text('自动检查'),
                  value: preferences.automatic,
                  onChanged: blocked || selectedFolder == null
                      ? null
                      : (value) => _configure(
                          folder: selectedFolder,
                          automatic: value,
                          hours: preferences.intervalHours))),
          SliverToBoxAdapter(
              child: ListTile(
                  title: const Text('检查间隔'),
                  subtitle: Text('${preferences.intervalHours} 小时'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: blocked ? null : _interval)),
          if (checking || checker.total > 0 || checker.pausedForRestore)
            SliverToBoxAdapter(
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(checker.pausedForRestore
                              ? '数据恢复中，检查已暂停'
                              : '${checker.running ? '正在检查' : checker.cancelled ? '已停止' : '检查完成'}：${checker.folder ?? selectedFolder ?? ''} (${checker.completed}/${checker.total})'),
                          if (checking) ...[
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                                value: checker.total == 0
                                    ? null
                                    : checker.completed / checker.total),
                          ],
                        ]))),
          SliverToBoxAdapter(
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DropdownButton<_Filter>(
                      key: const ValueKey('follow-filter'),
                      isExpanded: true,
                      value: filter,
                      items: [
                        DropdownMenuItem(
                            value: _Filter.all,
                            child: Text('全部 (${works.length})')),
                        DropdownMenuItem(
                            value: _Filter.reminders,
                            child: Text('提醒 (${data?.reminders ?? 0})')),
                        DropdownMenuItem(
                            value: _Filter.errors,
                            child: Text(
                                '错误 (${works.keys.where(errors.containsKey).length})')),
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => filter = value);
                      }))),
          if (dataError != null)
            SliverToBoxAdapter(
                child: ListTile(
                    title: Text(dataError!),
                    trailing: IconButton(
                        tooltip: '重新读取',
                        onPressed: _refreshData,
                        icon: const Icon(Icons.refresh))))
          else if (keys.isEmpty)
            SliverToBoxAdapter(
                child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(data == null
                        ? folders.isEmpty
                            ? '暂无本地收藏夹'
                            : '请选择收藏夹'
                        : works.isEmpty
                            ? '收藏夹暂无作品'
                            : '暂无匹配的记录')))
          else
            SliverList.builder(
                itemCount: keys.length,
                itemBuilder: (context, index) {
                  final key = keys[index];
                  final item = works[key]!;
                  final scope = data!.scope;
                  final record = data!.records[key];
                  final pending =
                      record?.pendingChapterIds.toSet() ?? <String>{};
                  return ListTile(
                      key: ValueKey(key),
                      title: Text(item.name.isEmpty ? key.id : item.name,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(ComicSource.find(key.source)?.name ??
                                key.source),
                            if (record?.hasReminder == true)
                              Text(record!.change ==
                                      FollowUpdateChange.chaptersAdded
                                  ? '新增章节：${pending.length}'
                                  : '信息有变化'),
                            if (pending.isNotEmpty)
                              Text(
                                  record!.baseline!.chapters!
                                      .where((chapter) =>
                                          pending.contains(chapter.id))
                                      .map((chapter) => chapter.title.isEmpty
                                          ? chapter.id
                                          : chapter.title)
                                      .join('、'),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis),
                            Text(record?.checkedAt == null
                                ? '尚未成功检查'
                                : '最近成功：${timeToString(record!.checkedAt!.toLocal())}'),
                            if (errors.containsKey(key))
                              Text(
                                  '${record?.unavailable == true ? '无法判断' : '检查失败'}：${errors[key]}'),
                          ]),
                      onTap: () => _open(key, item),
                      trailing: PopupMenuButton<String>(
                          tooltip: '作品操作',
                          onSelected: (value) {
                            if (value == 'read') {
                              _readUpdates(key, record!, scope);
                            }
                            if (value == 'confirm') {
                              _confirm(key, record!, scope);
                            }
                            if (value == 'retry' &&
                                store.isFollowUpdateScopeCurrent(scope)) {
                              _check(only: [key]);
                            }
                          },
                          itemBuilder: (_) => [
                                if (pending.isNotEmpty)
                                  PopupMenuItem(
                                      value: 'read',
                                      enabled: !blocked,
                                      child: const Text('阅读新增章节')),
                                if (record?.hasReminder == true)
                                  PopupMenuItem(
                                      value: 'confirm',
                                      enabled: !blocked,
                                      child: const Text('确认提醒')),
                                PopupMenuItem(
                                    value: 'retry',
                                    enabled: !blocked && !checking,
                                    child: const Text('重新检查')),
                              ]));
                }),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ]),
      ),
    );
  }
}

class _IntervalDialog extends StatefulWidget {
  const _IntervalDialog(this.hours);
  final int hours;

  @override
  State<_IntervalDialog> createState() => _IntervalDialogState();
}

class _IntervalDialogState extends State<_IntervalDialog> {
  late final input = TextEditingController(text: '${widget.hours}');
  String? error;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void _save() {
    final hours = int.tryParse(input.text);
    if (hours == null || hours < 1 || hours > 168) {
      setState(() => error = '请输入 1 至 168 小时');
      return;
    }
    Navigator.pop(context, hours);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: const Text('检查间隔'),
          content: TextField(
              controller: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: '小时', errorText: error),
              onSubmitted: (_) => _save()),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            FilledButton(onPressed: _save, child: const Text('保存')),
          ]);
}

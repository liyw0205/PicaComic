import 'dart:async';

import 'package:flutter/material.dart';

import '../components/chapter_read_editor.dart';

import '../foundation/app.dart';
import '../foundation/history.dart';
import '../foundation/local_favorites.dart';
import '../tools/translations.dart';
import '../foundation/image_loader/stream_image_provider.dart';
import '../foundation/local_library/index.dart' hide LocalLibraryPage;
import '../foundation/local_library/library.dart';
import '../foundation/local_library/scan.dart';
import '../foundation/local_library/scan_task.dart';
import 'reader/comic_reading_page.dart';

class LocalLibraryTile extends StatelessWidget {
  const LocalLibraryTile({super.key});
  @override
  Widget build(BuildContext context) => ListTile(
      leading: const Icon(Icons.folder_outlined),
      title: const Text('本地漫画库'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => App.to(context, () => const LocalLibraryPage()));
}

class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({super.key, this.library, this.openBook});
  final LocalLibrary? library;
  final Future<void> Function(LocalLibraryBook)? openBook;
  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage> {
  LocalLibrary? library;
  String keyword = '';
  bool busy = false, failed = false;
  final search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  void _initialize() {
    try {
      library = widget.library ?? LocalLibrary.instance;
      library!.index.addListener(_refresh);
      failed = false;
    } catch (_) {
      failed = true;
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    library?.index.removeListener(_refresh);
    search.dispose();
    super.dispose();
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _scan(
      [LocalLibraryRoot? root,
      bool authorize = false,
      bool reattach = false]) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (root?.needsReattach == true) {
        authorize = true;
        reattach = true;
      }
      final location =
          root == null || authorize ? await library!.pick() : root.location;
      if (location == null || !mounted) return;
      if (root != null && !reattach && root.location.key != location.key) {
        message('请选择原目录；其他目录请通过添加入口登记');
        return;
      }
      if (root != null && reattach) {
        final accepted = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
                    title: const Text('重新关联目录'),
                    content: Text(
                        '将“${root.location.root.name}”关联到“${location.root.name}”？'
                        '同一相对位置的作品、章节和页保留身份及进度，请确认选中了原漫画目录。'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialog, false),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(dialog, true),
                          child: const Text('关联并扫描')),
                    ]));
        if (accepted != true || !mounted) return;
      }
      final mode = root?.mode ??
          await showDialog<LocalScanMode>(
              context: context,
              builder: (dialog) =>
                  SimpleDialog(title: Text(location.root.name), children: [
                    for (final mode in LocalScanMode.values)
                      SimpleDialogOption(
                          onPressed: () => Navigator.pop(dialog, mode),
                          child: Text(mode == LocalScanMode.book
                              ? '单部漫画（子目录为章节）'
                              : '多部漫画（子目录为漫画）')),
                  ]));
      if (mode == null || !mounted) return;
      final task = library!
          .scan(location, mode, reattachRootId: reattach ? root?.id : null);
      await showDialog<void>(
          context: context,
          builder: (_) => _ScanPreview(task: task, name: location.root.name));
    } catch (_) {
      message('无法读取目录，请重试或重新授权');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _remove(LocalLibraryRoot root) async {
    final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('移除目录'),
                content: Text('移除“${root.location.root.name}”的登记？原图片文件会保留。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('移除')),
                ]));
    if (accepted != true || !mounted || busy) return;
    setState(() => busy = true);
    try {
      await library!.index.remove(root.id);
    } catch (_) {
      message('移除失败，已保留原登记');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _open(LocalLibraryBook book) async {
    if (busy) return;
    if (widget.openBook != null) {
      await widget.openBook!(book);
    } else {
      await App.to(context, () => LocalBookPage(book.id, library: library));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('本地漫画库'), actions: [
        IconButton(
            tooltip: '添加目录',
            onPressed: busy || failed ? null : () => unawaited(_scan()),
            icon: const Icon(Icons.create_new_folder_outlined)),
      ]),
      body: failed
          ? Center(
              child: TextButton.icon(
                  onPressed: () => setState(_initialize),
                  icon: const Icon(Icons.refresh),
                  label: const Text('无法打开本地库，重试')))
          : Column(children: [
              Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                      controller: search,
                      decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search), labelText: '搜索本地漫画'),
                      onChanged: (value) => setState(
                          () => keyword = value.trim().toLowerCase()))),
              Expanded(child: _contents()),
            ]));

  Widget _contents() {
    final roots = library!.index.roots;
    if (roots.isEmpty) return const Center(child: Text('暂无本地漫画'));
    final entries = <Widget>[];
    for (final root in roots) {
      final books = library!.index.books(root.id);
      final matches = books
          .where((book) => book.title.toLowerCase().contains(keyword))
          .toList();
      if (keyword.isNotEmpty && matches.isEmpty) continue;
      entries.add(ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(root.location.root.name,
              maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(root.needsReattach
              ? '${books.length} 部漫画 · 待重新关联'
              : '${books.length} 部漫画'),
          trailing: PopupMenuButton<String>(
              tooltip: '目录操作',
              enabled: !busy,
              onSelected: (action) => unawaited(action == 'remove'
                  ? _remove(root)
                  : _scan(root, action == 'authorize' || action == 'reattach',
                      action == 'reattach')),
              itemBuilder: (_) => const [
                    PopupMenuItem(value: 'scan', child: Text('重新扫描')),
                    PopupMenuItem(value: 'authorize', child: Text('重新授权')),
                    PopupMenuItem(value: 'reattach', child: Text('重新关联目录')),
                    PopupMenuItem(value: 'remove', child: Text('移除登记')),
                  ])));
      for (final book in matches) {
        entries.add(ListTile(
            key: ValueKey(book.id),
            leading: SizedBox(
                width: 44,
                height: 56,
                child: LocalBookCover(book, library: library!)),
            title:
                Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text('${book.chapters.length} 章 · ${book.pageCount} 页'),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy ? null : () => unawaited(_open(book))));
      }
      entries.add(const Divider());
    }
    if (entries.isEmpty) return const Center(child: Text('没有找到漫画'));
    return ListView.builder(
        itemCount: entries.length, itemBuilder: (_, index) => entries[index]);
  }
}

class _ScanPreview extends StatefulWidget {
  const _ScanPreview({required this.task, required this.name});
  final LocalLibraryScanTask task;
  final String name;
  @override
  State<_ScanPreview> createState() => _ScanPreviewState();
}

class _ScanPreviewState extends State<_ScanPreview> {
  List<LocalScanBook>? books;
  String? error;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    try {
      final result = await widget.task.scan();
      if (mounted) setState(() => books = result);
    } catch (_) {
      if (mounted) setState(() => error = '扫描失败，原索引已保留，请重试或重新授权');
    }
  }

  Future<void> _commit() async {
    if (saving || books == null) return;
    setState(() => saving = true);
    try {
      if (!await widget.task.commit()) throw const LocalScanCancelled();
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error = '索引保存失败或扫描已失效，原记录已保留，请重新扫描';
        });
      }
    }
  }

  @override
  void dispose() {
    unawaited(widget.task.cancel().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !saving,
      child: AlertDialog(
          title:
              Text(widget.name, maxLines: 2, overflow: TextOverflow.ellipsis),
          content: SizedBox(
              width: 480,
              height: 320,
              child: error != null
                  ? Center(child: Text(error!))
                  : books == null
                      ? const Center(child: CircularProgressIndicator())
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              Text('扫描到 ${books!.length} 部漫画'),
                              const SizedBox(height: 8),
                              Expanded(
                                  child: books!.isEmpty
                                      ? const Center(child: Text('目录中没有支持的图片'))
                                      : ListView.builder(
                                          itemCount: books!.length,
                                          itemBuilder: (_, index) {
                                            final book = books![index];
                                            return ExpansionTile(
                                                title: Text(book.title,
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis),
                                                subtitle: Text(
                                                    '${book.chapters.length} 章 · ${book.pageCount} 页'),
                                                children: [
                                                  for (final chapter
                                                      in book.chapters)
                                                    ListTile(
                                                        title:
                                                            Text(chapter.title),
                                                        trailing: Text(
                                                            '${chapter.pages.length} 页')),
                                                ]);
                                          })),
                            ])),
          actions: [
            TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: const Text('取消')),
            FilledButton(
                onPressed: saving || books == null || error != null
                    ? null
                    : () => unawaited(_commit()),
                child: Text(saving ? '保存中' : '确认登记')),
          ]));
}

class LocalBookCover extends StatelessWidget {
  const LocalBookCover(this.book, {super.key, required this.library});
  final LocalLibraryBook book;
  final LocalLibrary library;
  @override
  Widget build(BuildContext context) => Image(
      image: StreamImageProvider(
          () => library.loadCover(library.cover(book)),
          library.cover(book) +
              '${library.index.root(book.rootId)?.scannedAt.millisecondsSinceEpoch}'),
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => const Icon(Icons.menu_book_outlined));
}

class LocalBookPage extends StatefulWidget {
  const LocalBookPage(this.id, {super.key, this.library, this.openReader});
  final String id;
  final LocalLibrary? library;
  final Future<void> Function(LocalFolderReadingData, int, int)? openReader;
  @override
  State<LocalBookPage> createState() => _LocalBookPageState();
}

class _LocalBookPageState extends State<LocalBookPage> {
  late final library = widget.library ?? LocalLibrary.instance;
  bool opening = false;
  LocalLibraryBook? get book => library.index.book(widget.id);

  @override
  void initState() {
    super.initState();
    library.index.addListener(_refresh);
    unawaited(_visit());
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _visit() async {
    final selected = book;
    if (selected == null) return;
    try {
      await HistoryManager().addBrowsingHistory(_history(selected));
    } catch (_) {
      _message('浏览记录保存失败');
    }
  }

  History _history(LocalLibraryBook book) => History(
      HistoryType.localFolder,
      DateTime.now(),
      book.title,
      '本地漫画',
      library.cover(book),
      0,
      0,
      book.id, {});

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _read([int? chapter]) async {
    final selected = book;
    final root = selected == null ? null : library.index.root(selected.rootId);
    if (opening || selected == null || root == null) return;
    if (root.needsReattach) {
      _message('请先在本地漫画库重新关联目录');
      return;
    }
    setState(() => opening = true);
    try {
      final data =
          LocalFolderReadingData(selected, root, library.index, library.images);
      final position = chapter == null ? data.resume() : (ep: chapter, page: 1);
      if (position == null) {
        _message('原阅读位置已缺失，请选择章节；原进度已保留');
        return;
      }
      final history = HistoryManager().findSync(selected.id);
      await HistoryManager().addHistory(history ?? _history(selected));
      if (!mounted || library.index.book(selected.id) == null) return;
      if (widget.openReader != null) {
        await widget.openReader!(data, position.page, position.ep);
      } else {
        await App.to(
            context, () => ComicReadingPage(data, position.page, position.ep));
      }
    } catch (_) {
      _message('无法打开本地漫画，请重新扫描或授权目录');
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  @override
  void dispose() {
    library.index.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = book;
    final store = LocalFavoritesManager();
    final scope = selected == null
        ? null
        : ChapterReadScope.stable(workKey('local-folder', selected.id),
            selected.chapters.map((c) => c.id));
    return Scaffold(
        appBar: AppBar(title: Text(selected?.title ?? '本地漫画')),
        body: selected == null
            ? const Center(child: Text('本地目录已移除，请重新登记或关联'))
            : ListView(children: [
                Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                              width: 96,
                              height: 128,
                              child:
                                  LocalBookCover(selected, library: library)),
                          const SizedBox(width: 16),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(selected.title,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium),
                                const SizedBox(height: 8),
                                Text(
                                    '${selected.chapters.length} 章 · ${selected.pageCount} 页'),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                    onPressed: opening
                                        ? null
                                        : () => unawaited(_read()),
                                    icon: const Icon(Icons.play_arrow),
                                    label: Text(
                                        library.index.position(selected.id) ==
                                                null
                                            ? '开始阅读'
                                            : '继续阅读')),
                              ])),
                        ])),
                const Divider(),
                ValueListenableBuilder<int>(
                  valueListenable: store.chapterReadStatesVersion,
                  builder: (context, _, __) {
                    final states = store.chapterReadOverrides(scope!);
                    return Column(children: [
                      ListTile(
                        title: Text('章节'.tl),
                        trailing: !store.chapterReadStatesAvailable
                            ? null
                            : IconButton(
                                tooltip: '章节状态'.tl,
                                icon: const Icon(Icons.fact_check_outlined),
                                onPressed: () => showChapterReadEditor(
                                    context,
                                    scope,
                                    selected.chapters
                                        .map((c) => c.title)
                                        .toList(), isCurrent: () {
                                  final current = book;
                                  return mounted &&
                                      current != null &&
                                      scope.matches(ChapterReadScope.stable(
                                          workKey('local-folder', current.id),
                                          current.chapters.map((c) => c.id)));
                                }),
                              ),
                      ),
                      for (final (index, chapter) in selected.chapters.indexed)
                        ListTile(
                            title: Text(chapter.title,
                                style: TextStyle(
                                    color: states[index] == true
                                        ? Theme.of(context).colorScheme.outline
                                        : null)),
                            subtitle: Text('${chapter.pages.length} 页'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: opening
                                ? null
                                : () => unawaited(_read(index + 1))),
                    ]);
                  },
                ),
              ]));
  }
}

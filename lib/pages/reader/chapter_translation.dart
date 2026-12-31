part of pica_reader;

extension TranslationReadingData on ReadingData {
  PageIdentity translationPage(int order, int index) {
    if (this is LocalFolderReadingData) {
      final local = this as LocalFolderReadingData;
      final chapter = local.book.chapters[order - 1];
      return (
        source: sourceKey,
        book: id,
        chapter: '${chapter.id}:${chapter.pages[index].id}',
        index: 0
      );
    }
    return (
      source: sourceKey,
      book: id,
      chapter: (order > 0 ? eps?.keys.elementAtOrNull(order - 1) : null) ??
          order.toString(),
      index: index
    );
  }

  Future<Uint8List> translationBytes(int order, int index, String url) async {
    final scope = TranslationScope.current;
    scope?.check();
    final images = ImageTaskScope(
        priority: TranslationPreparation.instance
                .isForeground(translationPage(order, index))
            ? 2
            : 1);
    void stop() => unawaited(images.cancel());
    scope?.addListener(stop);
    try {
      await for (final event
          in images.bind(() => loadImage(order, index, url))) {
        scope?.check();
        if (event.finished) {
          return event.data ?? await event.getFile().readAsBytes();
        }
      }
      scope?.check();
      throw const TranslationError('原图加载失败');
    } finally {
      scope?.removeListener(stop);
      await images.cancel();
    }
  }

  Map<String, dynamic> translationContext() {
    final book = this;
    return {
      'source': sourceKey,
      'id': id,
      'title': title,
      'eps': eps,
      if (!useDownloadedChapters) 'useDownloadedChapters': false,
      if (book is PicacgReadingData && book.stableChapterIds)
        'stableChapterIds': true,
      if (book is PicacgReadingData && book.chapterIds != null)
        'chapterIds': book.chapterIds,
      if (book is CustomReadingData) 'customDownloadId': downloadId,
      if (book is LocalFolderReadingData) 'localBook': book.book.toJson(),
      if (book is HitomiReadingData) ...{
        'files': book.images.map((e) => e.toMap()).toList(),
        'link': book.link,
      },
      if (book is EhReadingData)
        'gallery': {
          ...book.gallery.toJson()..remove('auth'),
          'pageSize': book.gallery.pageSize,
          'ext': book.gallery.ext,
          'width': book.gallery.width,
        }
    };
  }
}

class ReaderTranslationTasks {
  static final path = '${App.dataPath}/chapter_translation.db';
  static final queue =
      ChapterTasks(path, _prepare, priorityPages: _priorityPages);
  static Iterable<int> _priorityPages(ChapterTask task) sync* {
    final book = _book(task.context['book'], task.context['order']);
    if (book is LocalFolderReadingData) {
      final order = task.context['order'] as int;
      final visible = TranslationPreparation.instance.foregroundPages.toSet();
      for (var i = 0; i < task.total; i++) {
        if (visible.contains(book.translationPage(order, i))) yield i;
      }
      return;
    }
    final page = book.translationPage(task.context['order'], 0);
    for (final visible in TranslationPreparation.instance.foregroundPages
        .whereType<PageIdentity>()) {
      if (visible.source == page.source &&
          visible.book == page.book &&
          visible.chapter == page.chapter) yield visible.index;
    }
  }

  static bool get available => OrtRuntime.supportsTranslation(Abi.current());
  static void restore() {
    if (available && File(path).existsSync()) {
      queue.start();
    }
  }

  static ReadingData _book(Map<String, dynamic> saved, int order) {
    final String id = saved['id'],
        title = saved['title'],
        source = saved['source'];
    final eps =
        saved['eps'] == null ? null : Map<String, String>.from(saved['eps']);
    if (source == 'local-folder') {
      final library = LocalLibrary.instance;
      final snapshot = LocalLibraryBook.fromJson(saved['localBook']);
      final current = library.index.book(id);
      final root = current == null ? null : library.index.root(current.rootId);
      if (current == null ||
          root == null ||
          root.needsReattach ||
          snapshot.id != id) {
        throw const TranslationError('本地目录不可用，请重新关联后继续');
      }
      final chapter = snapshot.chapters.elementAtOrNull(order - 1);
      final actual = current.chapters
          .where((value) => value.id == chapter?.id)
          .firstOrNull;
      if (chapter == null ||
          actual == null ||
          actual.pages.length != chapter.pages.length ||
          actual.pages.indexed
              .any((entry) => entry.$2.id != chapter.pages[entry.$1].id)) {
        throw const TranslationError('本地章节已变化，请重新选择预翻译');
      }
      final chapters = List<LocalLibraryChapter>.of(snapshot.chapters);
      chapters[order - 1] = actual;
      return LocalFolderReadingData(
          LocalLibraryBook(current.id, current.rootId, current.reference,
              current.title, current.coverPageId, chapters),
          root,
          library.index,
          library.images);
    }
    if (saved.containsKey('customDownloadId')) {
      return CustomReadingData(id, title, ComicSource.find(source), eps,
          sourceKeyOverride: source,
          downloadIdOverride: saved['customDownloadId'])
        ..useDownloadedChapters = saved['useDownloadedChapters'] != false;
    }
    final book = switch (source) {
      'picacg' => saved['stableChapterIds'] == true
          ? PicacgReadingData.fromChapters(title, id, eps!)
          : PicacgReadingData(title, id, eps!.values.toList(),
              chapterIds: saved['chapterIds'] == null
                  ? null
                  : List<String>.from(saved['chapterIds'])),
      'jm' => JmReadingData(title, id, eps!.keys.toList(), eps.values.toList()),
      'ehentai' => EhReadingData(Gallery.fromJson(saved['gallery'])..auth = {}),
      'nhentai' => NhentaiReadingData(title, id),
      'htManga' => HtReadingData(title, id, eps),
      'hitomi' => HitomiReadingData(
          title,
          id,
          [for (final file in saved['files']) HitomiFile.fromMap(file)],
          saved['link']),
      _ => throw StateError('Unknown source'),
    };
    book.useDownloadedChapters = saved['useDownloadedChapters'] != false;
    return book;
  }

  static Future<ProcessTranslationPage> _prepare(ChapterTask task) async {
    final c = task.context;
    final config = (await TranslationProfiles.load())?.forTask(c);
    if (config == null) {
      throw StateError('Provider changed');
    }
    final book = _book(c['book'], c['order']);
    final glossary = TranslationGlossary.fromJson(c['glossary']);
    final int order = c['order'];
    final res = await book.loadEp(order);
    if (res.error || res.data.length != task.total) {
      throw StateError('Chapter changed');
    }
    final urls = res.data;
    return (index, beforeSend) async {
      await PageTranslation.instance.translate(
          book.translationPage(order, index),
          c['target'],
          () => book.translationBytes(order, index, urls[index]),
          (lines) async {
        return config.translate(lines, glossary: glossary,
            beforeSend: () async {
          final current = (await TranslationProfiles.load())?.forTask(c);
          if (current == null || current.key != config.key) {
            queue.pause(task.id);
            TranslationScope.current?.check();
            throw const TranslationError('翻译配置暂不可用');
          }
          PageTranslation.markSending();
        });
      },
          beforeSend: beforeSend,
          manualSendBoundary: true,
          scriptDigest: config.scriptDigest,
          bookTitle: book.title);
    };
  }

  static void enqueue(
      ReadingData book, int order, int count, TranslationConfig config) {
    final page = book.translationPage(order, 0);
    final glossary = PageTranslation.instance
        .glossary(page.source, page.book, config.target);
    final id = jsonEncode([
      page.source,
      page.book,
      page.chapter,
      config.target,
      config.base,
      config.model,
      if (config.service != TranslationService.openai) config.service.name,
      if (config.profileId != null) {'profile': config.profileId},
      if (config.prompt.isNotEmpty) {'prompt': config.prompt},
      if (config.scriptDigest case final digest?) {'script': digest},
      if (glossary.terms.isNotEmpty) glossary.revision
    ]);
    queue.enqueue(
        id,
        '${book.title} · ${book.eps?.values.elementAtOrNull(order - 1) ?? order}',
        {
          'book': book.translationContext(),
          'order': order,
          'base': config.base,
          'model': config.model,
          'service': config.service.name,
          if (config.profileId != null) 'profile': config.profileId,
          'prompt': config.prompt,
          if (config.scriptDefinition case final definition?)
            'script': definition.toJson(),
          'target': config.target,
          'glossary': glossary.terms
        },
        count);
  }

  static Future<void> chooseChapters(
      BuildContext context, ReadingData book) async {
    try {
      final names = book.eps?.values.toList() ?? [book.title];
      final selected = await showModalBottomSheet<List<int>>(
          context: context,
          useRootNavigator: true,
          builder: (sheet) => SelectDownloadChapter(
              names, (orders) => Navigator.pop(sheet, orders), const [],
              title: '预翻译章节', allLabel: '翻译全部', selectedLabel: '翻译所选'));
      if (selected == null || !context.mounted) return;
      var config = await TranslationConfig.load();
      if (!context.mounted) return;
      if (config == null) {
        config = await showDialog<TranslationConfig>(
            context: context,
            builder: (_) => const TranslationSettingsDialog(null));
        if (config == null) return;
      }
      var failed = 0;
      for (final i in selected) {
        try {
          final pages = await book.loadEp(i + 1);
          if (pages.error || pages.data.isEmpty) {
            failed++;
            continue;
          }
          enqueue(book, i + 1, pages.data.length, config);
        } catch (_) {
          failed++;
        }
      }
      if (failed != 0) showToast(message: '${'未能读取章节'.tl} · $failed');
      if (context.mounted)
        App.to(context, () => const ChapterTranslationTasksPage());
    } catch (_) {
      if (context.mounted) showToast(message: '无法创建翻译任务'.tl);
    }
  }
}

class ChapterTranslationTasksPage extends StatefulWidget {
  const ChapterTranslationTasksPage({super.key});
  @override
  State<ChapterTranslationTasksPage> createState() => _ChapterTasksState();
}

class _ChapterTasksState extends State<ChapterTranslationTasksPage> {
  String filter = '全部';
  static const filters = ['全部', '进行中', '已完成', '需处理'];
  @override
  Widget build(BuildContext context) {
    final queue = ReaderTranslationTasks.queue;
    return Scaffold(
        appBar: AppBar(title: Text('翻译任务'.tl), actions: [
          PopupMenuButton<String>(
              initialValue: filter,
              tooltip: '筛选'.tl,
              icon: const Icon(Icons.filter_list),
              onSelected: (s) => setState(() => filter = s),
              itemBuilder: (_) => [
                    for (final f in filters)
                      CheckedPopupMenuItem(
                          value: f, checked: filter == f, child: Text(f.tl))
                  ]),
        ]),
        body: ListenableBuilder(
            listenable: queue,
            builder: (_, __) {
              final tasks = queue
                  .list()
                  .where((t) => switch (filter) {
                        '进行中' => t.state == ChapterState.running ||
                            t.state == ChapterState.queued,
                        '已完成' => t.state == ChapterState.finished,
                        '需处理' => t.state == ChapterState.paused,
                        _ => true,
                      })
                  .toList();
              if (tasks.isEmpty) return Center(child: Text('没有翻译任务'.tl));
              return ListView.builder(
                  itemCount: tasks.length,
                  itemBuilder: (_, index) {
                    final t = tasks[index];
                    final status = switch (t.state) {
                      ChapterState.running => '进行中',
                      ChapterState.queued => '等待中',
                      ChapterState.finished => '已完成',
                      ChapterState.paused => '已暂停',
                      ChapterState.cancelled => '已取消',
                    };
                    return ListTile(
                        title: Text(t.title),
                        subtitle: Text([
                          '${status.tl}  ${t.done}/${t.total}',
                          if (t.reason.isNotEmpty) t.reason.tl,
                          if (t.uncertain > 0)
                            '${'请求结果未知'.tl} · ${t.uncertain}',
                        ].join('\n')),
                        trailing: t.state == ChapterState.finished
                            ? const Icon(Icons.done)
                            : PopupMenuButton<String>(
                                onSelected: (action) async {
                                  switch (action) {
                                    case 'pause':
                                      queue.pause(t.id);
                                    case 'cancel':
                                      queue.cancel(t.id);
                                    case 'resume':
                                      queue.resume(t.id);
                                    case 'retry':
                                      queue.resume(t.id, retryFailures: true);
                                    case 'single':
                                      final pages = queue.failedPages(t.id);
                                      final page = await showDialog<int>(
                                          context: context,
                                          builder: (context) => SimpleDialog(
                                                  title: Text('选择重试页'.tl),
                                                  children: [
                                                    for (final i in pages)
                                                      SimpleDialogOption(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                  context, i),
                                                          child:
                                                              Text('P${i + 1}'))
                                                  ]));
                                      if (page != null)
                                        queue.retryPage(t.id, page);
                                  }
                                },
                                itemBuilder: (_) => [
                                      if (t.state == ChapterState.running ||
                                          t.state == ChapterState.queued)
                                        PopupMenuItem(
                                            value: 'pause',
                                            child: Text('暂停'.tl))
                                      else ...[
                                        PopupMenuItem(
                                            value: 'resume',
                                            child: Text('继续未处理页'.tl)),
                                        if (t.failed + t.uncertain > 0)
                                          PopupMenuItem(
                                              value: 'single',
                                              child: Text('选择重试页'.tl)),
                                        if (t.failed + t.uncertain > 0)
                                          PopupMenuItem(
                                              value: 'retry',
                                              child: Text('重试失败和结果未知的页面'.tl)),
                                      ],
                                      if (t.state != ChapterState.cancelled)
                                        PopupMenuItem(
                                            value: 'cancel',
                                            child: Text('取消'.tl)),
                                    ]));
                  });
            }));
  }
}

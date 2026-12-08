import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../foundation/app_files.dart';
import '../../foundation/app_files_browser.dart';
import '../../tools/io_tools.dart';
import '../../tools/translations.dart';

class AppFilesManagerPage extends StatefulWidget {
  const AppFilesManagerPage(
      {required this.roots, this.onManage, this.browser, super.key});

  final List<AppFileRoot> roots;
  final void Function(AppFileOwner owner)? onManage;
  final AppFilesBrowser? browser;

  @override
  State<AppFilesManagerPage> createState() => _AppFilesManagerPageState();
}

class _AppFilesManagerPageState extends State<AppFilesManagerPage> {
  late final browser = widget.browser ?? AppFilesBrowser();
  final search = TextEditingController();
  Timer? debounce;

  @override
  void initState() {
    super.initState();
    browser.addListener(_changed);
    if (widget.roots.isNotEmpty) {
      unawaited(browser.open(AppFileLocation(widget.roots.first)));
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    debounce?.cancel();
    browser.removeListener(_changed);
    browser.dispose();
    search.dispose();
    super.dispose();
  }

  void _open(AppFileLocation location) {
    debounce?.cancel();
    search.clear();
    unawaited(browser.open(location));
  }

  void _search(String value) {
    debounce?.cancel();
    browser.pause();
    final target = browser.requestedLocation ?? browser.location;
    if (target == null) return;
    debounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(browser.open(target, query: value));
    });
  }

  Future<void> _copy(String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('路径已复制'.tl)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法复制路径'.tl)));
      }
    }
  }

  String _area(AppFileArea area) => switch (area) {
        AppFileArea.data => '应用数据'.tl,
        AppFileArea.cache => '缓存'.tl,
        AppFileArea.downloads => '下载目录'.tl,
      };

  String _kind(AppFileKind kind) => switch (kind) {
        AppFileKind.file => '文件'.tl,
        AppFileKind.directory => '目录'.tl,
        AppFileKind.link => '符号链接'.tl,
        AppFileKind.unavailable => '不可用'.tl,
        AppFileKind.other => '其他'.tl,
      };

  String _manageLabel(AppFileOwner owner) => switch (owner) {
        AppFileOwner.settings => '打开应用设置'.tl,
        AppFileOwner.network => '打开网络设置'.tl,
        AppFileOwner.history => '打开历史记录'.tl,
        AppFileOwner.favorites => '打开本地收藏设置'.tl,
        AppFileOwner.localLibrary => '打开本地书库'.tl,
        AppFileOwner.translations => '打开翻译管理'.tl,
        AppFileOwner.translationTasks => '打开整章翻译任务'.tl,
        AppFileOwner.comments => '打开评论保存设置'.tl,
        AppFileOwner.fonts => '打开字体管理'.tl,
        AppFileOwner.sources => '打开漫画源设置'.tl,
        AppFileOwner.logs => '打开日志'.tl,
        AppFileOwner.images => '打开图片收藏'.tl,
        AppFileOwner.cache => '打开缓存设置'.tl,
        AppFileOwner.downloads => '打开下载管理'.tl,
      };

  Future<void> _info(AppFileEntry entry) async {
    final owner = entry.owner;
    final result = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(entry.displayName,
                  maxLines: 3, overflow: TextOverflow.ellipsis),
              content: SingleChildScrollView(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${'类型'.tl}: ${_kind(entry.kind)}'),
                      if (entry.sizeBytes != null)
                        Text(
                            '${'文件长度'.tl}: ${bytesLengthToReadableSize(entry.sizeBytes!)} (${entry.sizeBytes} B)'),
                      if (entry.modified != null)
                        Text('${'修改时间'.tl}: ${entry.modified!.toLocal()}'),
                      const SizedBox(height: 12),
                      Text(entry.path),
                    ]),
              ),
              actions: [
                TextButton.icon(
                    icon: const Icon(Icons.copy),
                    onPressed: () => unawaited(_copy(entry.path)),
                    label: Text('复制路径'.tl)),
                if (owner != null && widget.onManage != null)
                  TextButton.icon(
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => Navigator.pop(dialog, true),
                      label: Text(_manageLabel(owner))),
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text('关闭'.tl)),
              ],
            ));
    if (result == true && mounted && owner != null) {
      browser.pause();
      widget.onManage?.call(owner);
    }
  }

  Widget _usage() {
    final value = browser.usage;
    final status = browser.measuring
        ? '正在统计'.tl
        : value == null
            ? '文件长度合计'.tl
            : switch (value.stop) {
                AppFileUsageStop.complete => '统计完成'.tl,
                AppFileUsageStop.cancelled => '已停止（部分统计）'.tl,
                AppFileUsageStop.entryLimit => '达到扫描上限（部分统计）'.tl,
                AppFileUsageStop.timeLimit => '达到时间上限（部分统计）'.tl,
                AppFileUsageStop.excluded => '部分统计'.tl,
              };
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          Expanded(
              child: Text(
                  browser.usageFailed
                      ? '无法统计当前目录'.tl
                      : value == null
                          ? status
                          : '$status · ${bytesLengthToReadableSize(value.bytes)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis)),
          if (value != null)
            IconButton(
                tooltip: '统计详情'.tl,
                icon: const Icon(Icons.info_outline),
                onPressed: () => showDialog<void>(
                    context: context,
                    builder: (dialog) => AlertDialog(
                            title: Text(status),
                            content: SingleChildScrollView(
                                child: Text('${'文件长度合计'.tl}: ${value.bytes} B\n'
                                    '${'文件'.tl}: ${value.files}\n'
                                    '${'目录'.tl}: ${value.directories}\n'
                                    '${'已扫描'.tl}: ${value.scanned}\n'
                                    '${'已排除'.tl}: ${value.excluded}')),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(dialog),
                                  child: Text('关闭'.tl)),
                            ]))),
          IconButton(
              tooltip: browser.measuring ? '停止统计'.tl : '统计当前目录'.tl,
              onPressed: browser.location == null || browser.loading
                  ? null
                  : browser.measuring
                      ? browser.stopMeasuring
                      : () => unawaited(browser.measure()),
              icon: Icon(
                  browser.measuring ? Icons.stop : Icons.calculate_outlined)),
        ]));
  }

  @override
  Widget build(BuildContext context) {
    final current = browser.location;
    final requested = browser.requestedLocation;
    final page = browser.page;
    return Scaffold(
        appBar: AppBar(title: Text('应用文件'.tl), actions: [
          IconButton(
              tooltip: browser.paused ? '继续读取'.tl : '暂停读取'.tl,
              onPressed: requested == null
                  ? null
                  : () {
                      debounce?.cancel();
                      if (browser.paused) {
                        unawaited(browser.open(requested, query: search.text));
                      } else {
                        browser.pause();
                      }
                    },
              icon: Icon(browser.paused ? Icons.play_arrow : Icons.pause)),
          IconButton(
              tooltip: '刷新'.tl,
              onPressed: requested == null
                  ? null
                  : () {
                      debounce?.cancel();
                      unawaited(browser.open(requested, query: search.text));
                    },
              icon: const Icon(Icons.refresh)),
        ]),
        body: SafeArea(
          top: false,
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: DropdownButtonFormField<AppFileArea>(
                    key: ValueKey(requested?.root.area),
                    initialValue: requested?.root.area,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: '位置'.tl),
                    items: [
                      for (final area in AppFileArea.values)
                        DropdownMenuItem(
                            value: area,
                            enabled:
                                widget.roots.any((root) => root.area == area),
                            child: Text(_area(area))),
                    ],
                    onChanged: (area) {
                      for (final root in widget.roots) {
                        if (root.area == area) _open(AppFileLocation(root));
                      }
                    })),
            Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: TextField(
                    controller: search,
                    inputFormatters: [LengthLimitingTextInputFormatter(100)],
                    decoration: InputDecoration(
                        labelText: '当前目录搜索'.tl,
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                            tooltip: '清除搜索'.tl,
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              search.clear();
                              _search('');
                            })),
                    onChanged: _search)),
            Row(children: [
              IconButton(
                  tooltip: '上级目录'.tl,
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: current?.parent == null
                      ? null
                      : () => _open(current!.parent!)),
              Expanded(
                  child: Text(
                      current == null
                          ? '未加载目录'.tl
                          : '${_area(current.root.area)} / ${current.segments.join(' / ')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis)),
              IconButton(
                  tooltip: '复制路径'.tl,
                  icon: const Icon(Icons.copy),
                  onPressed: current == null
                      ? null
                      : () => unawaited(_copy(current.path))),
            ]),
            if (browser.failure != null)
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text('无法读取所选目录，保留上次结果'.tl,
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
            if (browser.paused)
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text('已暂停'.tl)),
            SizedBox(
                height: 4,
                child:
                    browser.loading ? const LinearProgressIndicator() : null),
            Expanded(
              child: page == null || page.entries.isEmpty
                  ? Center(
                      child: Text(browser.loading
                          ? '加载中'.tl
                          : page?.hasMore == true
                              ? '本批次无匹配项'.tl
                              : '没有匹配项'.tl))
                  : ListView.builder(
                      key: ValueKey(
                          '${current?.path}:${browser.query}:${browser.pageNumber}'),
                      itemCount: page.entries.length,
                      itemBuilder: (context, index) {
                        final entry = page.entries[index];
                        return ListTile(
                            leading: Icon(switch (entry.kind) {
                              AppFileKind.directory => Icons.folder_outlined,
                              AppFileKind.link => Icons.link,
                              AppFileKind.file =>
                                Icons.insert_drive_file_outlined,
                              _ => Icons.help_outline,
                            }),
                            title: Text(entry.displayName,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(entry.sizeBytes == null
                                ? _kind(entry.kind)
                                : bytesLengthToReadableSize(entry.sizeBytes!)),
                            onTap: () {
                              if (entry.canBrowse) {
                                _open(current!.child(entry.name));
                              } else {
                                unawaited(_info(entry));
                              }
                            },
                            trailing: IconButton(
                                tooltip: '文件信息'.tl,
                                icon: const Icon(Icons.info_outline),
                                onPressed: () => unawaited(_info(entry))));
                      }),
            ),
            _usage(),
            Row(children: [
              IconButton(
                  tooltip: '返回第一页'.tl,
                  icon: const Icon(Icons.first_page),
                  onPressed: current == null
                      ? null
                      : () {
                          debounce?.cancel();
                          search.text = browser.query;
                          unawaited(
                              browser.open(current, query: browser.query));
                        }),
              IconButton(
                  tooltip: '上一页'.tl,
                  icon: const Icon(Icons.chevron_left),
                  onPressed: browser.canPrevious ? browser.previous : null),
              Expanded(
                  child: Text('${'页'.tl} ${browser.pageNumber}',
                      textAlign: TextAlign.center)),
              IconButton(
                  tooltip: '下一页'.tl,
                  icon: const Icon(Icons.chevron_right),
                  onPressed:
                      browser.canNext ? () => unawaited(browser.next()) : null),
            ]),
          ]),
        ));
  }
}

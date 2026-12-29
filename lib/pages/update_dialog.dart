import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/network/app_update_downloads.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:url_launcher/url_launcher_string.dart';

const _installer = MethodChannel('pica_comic/update');
bool _showing = false;

class _ReleaseNotes extends StatelessWidget {
  const _ReleaseNotes(this.release, {super.key});
  final AppRelease release;

  @override
  Widget build(BuildContext context) => SelectionArea(
        child: MarkdownBody(
          data: release.notes.trim().isEmpty ? '暂无更新说明'.tl : release.notes,
          fitContent: false,
          softLineBreak: true,
          // Do not fetch external images or read local files from release bodies.
          imageBuilder: (_, title, alt) => Text(alt ?? title ?? '图片'.tl),
          onTapLink: (_, href, __) {
            if (href == null || href.isEmpty) return;
            final uri = Uri.tryParse(href);
            if (uri == null) return;
            final link = Uri.parse(release.page).resolveUri(uri);
            if (link.host.isNotEmpty &&
                (link.scheme == 'https' || link.scheme == 'http')) {
              unawaited(_openPage(context, link.toString()));
            }
          },
        ),
      );
}

Future<void> cleanupOldUpdates() async {
  if (App.isAndroid) await _installer.invokeMethod<void>('cleanup');
}

Future<void> showReleaseUpdate(BuildContext context, AppRelease release,
    {required VoidCallback onBackup,
    VoidCallback? disableCheck,
    bool barrierDismissible = true,
    UpdateDownloaderFactory? downloaderFactory}) async {
  if (_showing) return;
  _showing = true;
  try {
    await showDialog<void>(
        context: context,
        barrierDismissible: barrierDismissible,
        builder: (_) =>
            _UpdateDialog(release, disableCheck, onBackup, downloaderFactory));
  } finally {
    _showing = false;
  }
}

Future<void> _openPage(BuildContext context, String url) async {
  try {
    if (await launchUrlString(url, mode: LaunchMode.externalApplication))
      return;
  } catch (_) {}
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: SelectableText(url)));
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(
      this.release, this.disableCheck, this.onBackup, this.downloaderFactory);
  final AppRelease release;
  final VoidCallback? disableCheck;
  final VoidCallback onBackup;
  final UpdateDownloaderFactory? downloaderFactory;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  String? abi, device, message;
  bool installing = false, permission = false, incompatible = false;

  AppUpdateTask? get _myTask {
    final selected = abi;
    if (selected == null) return null;
    final center = AppUpdateDownloadCenter.instance;
    center.downloaderFactory =
        widget.downloaderFactory ?? center.downloaderFactory;
    return center.find(widget.release, selected);
  }

  @override
  void initState() {
    super.initState();
    AppUpdateDownloadCenter.instance.addListener(_onCenter);
    if (widget.downloaderFactory != null) {
      AppUpdateDownloadCenter.instance.downloaderFactory =
          widget.downloaderFactory;
    }
    if (App.isAndroid) _detect();
  }

  @override
  void dispose() {
    AppUpdateDownloadCenter.instance.removeListener(_onCenter);
    super.dispose();
  }

  void _onCenter() {
    if (mounted) setState(() {});
  }

  Future<void> _detect() async {
    String? detected;
    try {
      detected =
          await const MethodChannel('com.github.pacalini.pica_comic/device')
              .invokeMethod<String>('device');
    } on PlatformException {
      // Manual selection and the universal package are available.
    } on MissingPluginException {}
    if (mounted) {
      setState(() {
        device = detected;
        abi ??= widget.release.recommend(detected);
      });
    }
  }

  Future<void> _download() async {
    final selected = abi;
    if (selected == null || installing) return;
    setState(() {
      message = null;
      incompatible = false;
    });
    final center = AppUpdateDownloadCenter.instance;
    if (widget.downloaderFactory != null) {
      center.downloaderFactory = widget.downloaderFactory;
    }
    await center.start(widget.release, selected);
    if (!mounted) return;
    final task = _myTask;
    if (task?.verified != null) {
      setState(() {
        message = '安装包已下载并校验通过';
      });
    } else if (task?.error != null) {
      setState(() => message = task!.error);
    }
  }

  Future<void> _install() async {
    final task = _myTask;
    final apk = task?.verified;
    if (apk == null || installing) return;
    setState(() => installing = true);
    try {
      final result = await installVerifiedUpdateFile(
          path: apk.file.path,
          signer: apk.signer,
          version: widget.release.version);
      if (result == 'opened') {
        if (task != null) {
          AppUpdateDownloadCenter.instance.tasks.remove(task.id);
          task.verified = null;
          task.verifiedFile = false;
        }
        if (mounted) Navigator.pop(context);
        return;
      }
      if (!mounted) return;
      setState(() {
        permission = result == 'permission';
        incompatible = result == 'signature';
        message = switch (result) {
          'permission' => '请在系统设置中允许安装此来源的应用，返回后点安装。',
          'signature' => '签名与已安装的应用不兼容，无法覆盖安装。可以先备份数据。',
          'downgrade' => '已安装的构建号更高，系统无法覆盖安装。',
          final r when r.startsWith('error:') => '无法打开系统安装器（$r）',
          _ => '安装包的包名、版本或签名与发布记录不符。'
        };
      });
    } finally {
      if (mounted) setState(() => installing = false);
    }
  }

  Future<void> _permission() async {
    await openInstallUnknownAppPermission();
  }

  void _openDownloadManager() {
    final navigator = Navigator.of(context, rootNavigator: true);
    Navigator.pop(context);
    navigator
        .push(MaterialPageRoute<void>(builder: (_) => const DownloadingPage()));
  }

  Widget _messageBanner(BuildContext context) {
    final task = _myTask;
    final text = task?.error ?? message;
    if (text == null || text.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final isError =
        task?.error != null || (!text.contains('通过') && !text.contains('已加入'));
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isError
            ? colors.errorContainer.withOpacity(0.65)
            : colors.primaryContainer.withOpacity(0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(text,
          key: const Key('update-dialog-message'),
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: isError ? colors.onErrorContainer : colors.onSurface)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.release;
    final recommended = release.recommend(device);
    final task = _myTask;
    final downloading = task?.running == true;
    final verified = task?.verified;
    final hasVerified = verified != null;
    final busy = downloading || installing;
    return PopScope(
        canPop: !installing,
        child: AlertDialog(
          scrollable: true,
          title: Text('${"有可用更新".tl} ${release.version}'),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _messageBanner(context),
                SizedBox(width: 480, child: _ReleaseNotes(release)),
                if (App.isAndroid && release.packages.isNotEmpty)
                  DropdownButton<String>(
                      isExpanded: true,
                      value: abi,
                      hint: const Text('选择安装包'),
                      items: [
                        for (final item in release.packages.entries)
                          DropdownMenuItem(
                              value: item.key,
                              child: Text(
                                  '${item.key == "universal" ? "通用包" : item.key} · '
                                  '${(item.value.size / 1048576).toStringAsFixed(1)} MiB'
                                  '${item.key == recommended ? "（推荐）" : ""}'))
                      ],
                      onChanged: busy || hasVerified
                          ? null
                          : (value) => setState(() {
                                abi = value;
                                incompatible = false;
                                message = null;
                              })),
                if (downloading) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: task?.progress),
                  const SizedBox(height: 4),
                  Text(task?.progress != null
                      ? '下载中 ${(task!.progress! * 100).toStringAsFixed(0)}%（可后台下载，不会中断）'
                      : '正在准备下载…'),
                ],
              ]),
          actions: [
            if (widget.disableCheck != null && !busy && !hasVerified)
              TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    widget.disableCheck!();
                  },
                  child: Text('关闭更新检查'.tl)),
            TextButton(
                onPressed: () => _openPage(context, release.page),
                child: const Text('发行页')),
            if (incompatible)
              TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onBackup();
                  },
                  child: const Text('备份数据')),
            if (permission)
              TextButton(
                  onPressed: installing ? null : _permission,
                  child: const Text('安装权限')),
            if (downloading) ...[
              TextButton(
                  onPressed: () =>
                      AppUpdateDownloadCenter.instance.cancel(task!.id),
                  child: Text('取消下载'.tl)),
              FilledButton.tonal(
                  onPressed: _openDownloadManager,
                  child: const Text('后台下载 / 下载管理')),
            ] else
              TextButton(
                  onPressed: installing ? null : () => Navigator.pop(context),
                  child: Text('关闭'.tl)),
            if (App.isAndroid && abi != null && !incompatible)
              FilledButton(
                  onPressed: busy
                      ? null
                      : hasVerified
                          ? _install
                          : _download,
                  child: Text(hasVerified
                      ? '安装'
                      : downloading
                          ? '下载中'
                          : '下载'.tl)),
          ],
        ));
  }
}

class ReleaseHistoryPage extends StatefulWidget {
  const ReleaseHistoryPage({super.key, this.loadPage = releaseHistory});

  final Future<({List<AppRelease> releases, bool more})> Function(int page)
      loadPage;

  @override
  State<ReleaseHistoryPage> createState() => _ReleaseHistoryPageState();
}

class _ReleaseHistoryPageState extends State<ReleaseHistoryPage> {
  final items = <AppRelease>[];
  int page = 1;
  bool busy = false, more = true, failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final result = await widget.loadPage(page);
      if (!mounted) return;
      setState(() {
        final tags = items.map((r) => r.tag).toSet();
        items.addAll(result.releases.where((r) => tags.add(r.tag)));
        page++;
        more = result.more;
      });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('版本历史'), actions: [
        IconButton(
            tooltip: '发行页',
            icon: const Icon(Icons.open_in_new),
            onPressed: () => _openPage(context, releasesPage))
      ]),
      body: ListView.builder(
          itemCount: items.length + 1,
          itemBuilder: (_, i) {
            if (i == items.length) {
              if (busy) return const Center(child: CircularProgressIndicator());
              if (more)
                return TextButton(
                    onPressed: _load, child: Text(failed ? '加载失败，重试' : '加载更多'));
              return items.isEmpty
                  ? const Center(child: Text('暂无发行记录'))
                  : const SizedBox.shrink();
            }
            final item = items[i];
            return ExpansionTile(
                key: PageStorageKey(item.tag),
                title: Row(children: [
                  Expanded(child: Text(item.tag)),
                  IconButton(
                      tooltip: '发行页'.tl,
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => _openPage(context, item.page))
                ]),
                childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  _ReleaseNotes(item,
                      key: PageStorageKey('release-notes-${item.tag}')),
                  if (item.packages.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            key: ValueKey('release-download-${item.tag}'),
                            onPressed: () => showReleaseUpdate(
                              context,
                              item,
                              onBackup: () {},
                            ),
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: Text(item.version == appVersion
                                ? '下载 / 重新安装'
                                : '下载 / 安装'),
                          ),
                          OutlinedButton(
                            onPressed: () => _openPage(context, item.page),
                            child: const Text('发行页'),
                          ),
                        ],
                      ),
                    ),
                ]);
          }));
}

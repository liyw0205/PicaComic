import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/http_client.dart';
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
    {required VoidCallback onBackup, VoidCallback? disableCheck}) async {
  if (_showing) return;
  _showing = true;
  try {
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(release, disableCheck, onBackup));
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
  const _UpdateDialog(this.release, this.disableCheck, this.onBackup);
  final AppRelease release;
  final VoidCallback? disableCheck;
  final VoidCallback onBackup;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  String? abi, device, message;
  CancelToken? download;
  VerifiedUpdate? verified;
  bool installing = false, permission = false, incompatible = false;
  double? progress;

  @override
  void initState() {
    super.initState();
    if (App.isAndroid) _detect();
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
    if (mounted)
      setState(() {
        device = detected;
        abi ??= widget.release.recommend(detected);
      });
  }

  Future<void> _download() async {
    final selected = abi;
    if (selected == null || download != null) return;
    final token = CancelToken();
    setState(() {
      download = token;
      message = null;
      progress = null;
    });
    final client = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 60)));
    try {
      await setNetworkProxy();
      final result = await ReleaseDownloader(
              client, Directory('${App.cachePath}/release-updates'))
          .download(widget.release, selected, token, (received, total) {
        if (mounted) setState(() => progress = received / total);
      });
      if (!mounted || token.isCancelled) {
        await result.discard();
      } else {
        setState(() {
          verified = result;
          message = '安装包校验通过';
        });
      }
    } catch (e) {
      if (mounted)
        setState(() {
          message = e is FormatException
              ? e.message
              : token.isCancelled
                  ? '已取消下载'
                  : '下载失败，可重试或打开发行页';
        });
    } finally {
      client.close(force: true);
      if (mounted) setState(() => download = null);
    }
  }

  Future<void> _install() async {
    final apk = verified;
    if (apk == null || installing) return;
    setState(() => installing = true);
    try {
      final result = await _installer.invokeMethod<String>('install', {
        'path': apk.file.path,
        'signer': apk.signer,
        'version': widget.release.version
      });
      if (result == 'opened') {
        verified =
            null; // The installer owns the file until its activity returns.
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
          _ => '安装包的包名、版本或签名与发布记录不符。'
        };
      });
      if (!permission) {
        verified = null;
        await apk.discard();
      }
    } catch (_) {
      if (mounted) setState(() => message = '无法打开系统安装器，可重试或打开发行页');
    } finally {
      if (mounted) setState(() => installing = false);
    }
  }

  Future<void> _permission() async {
    try {
      await _installer.invokeMethod<void>('permission');
    } catch (_) {
      if (mounted) setState(() => message = '请在系统设置中为本应用开启安装权限');
    }
  }

  @override
  void dispose() {
    download?.cancel();
    final apk = verified;
    if (apk != null && !installing) {
      unawaited(apk.discard().catchError((Object e) {
        Log.warning('Update', 'APK cleanup failed: ${e.runtimeType}');
      }));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.release;
    final recommended = release.recommend(device);
    final busy = download != null || installing;
    return PopScope(
        canPop: !installing,
        child: AlertDialog(
          scrollable: true,
          title: Text('${"有可用更新".tl} ${release.version}'),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                      onChanged: busy || verified != null
                          ? null
                          : (value) => setState(() {
                                abi = value;
                                incompatible = false;
                                message = null;
                              })),
                if (download != null) ...[
                  LinearProgressIndicator(value: progress),
                  if (progress != null)
                    Text('已下载 ${(progress! * 100).toStringAsFixed(0)}%'),
                ],
                if (message != null) Text(message!),
              ]),
          actions: [
            if (widget.disableCheck != null && !busy && verified == null)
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
                  onPressed: busy ? null : _permission,
                  child: const Text('安装权限')),
            TextButton(
                onPressed: installing
                    ? null
                    : () {
                        if (download != null) {
                          download!.cancel();
                        } else {
                          Navigator.pop(context);
                        }
                      },
                child: Text(download != null ? '取消下载' : '关闭'.tl)),
            if (App.isAndroid && abi != null && !incompatible)
              FilledButton(
                  onPressed: busy
                      ? null
                      : verified == null
                          ? _download
                          : _install,
                  child: Text(verified == null ? '下载'.tl : '安装')),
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
                ]);
          }));
}

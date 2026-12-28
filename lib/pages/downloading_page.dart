import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/pages/settings/settings_page.dart'
    show DownloadQueuePanel;
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/components/components.dart';

/// 打开下载管理器，显示正在下载的任务与进度。
void openDownloadManager([BuildContext? context]) {
  final root = App.globalContext;
  final target = root != null && root.mounted ? root : context;
  if (target == null) return;
  unawaited(showPopUpWidget(target, const DownloadingPage()));
}

class DownloadingPage extends StatefulWidget {
  const DownloadingPage({Key? key}) : super(key: key);

  @override
  State<DownloadingPage> createState() => _DownloadingPageState();
}

class _DownloadingPageState extends State<DownloadingPage> {
  var comics = <DownloadingItem>[];

  @override
  void dispose() {
    downloadManager.removeListener(onChange);
    super.dispose();
  }

  @override
  void initState() {
    downloadManager.addListener(onChange);
    comics = List.from(downloadManager.downloading);
    super.initState();
  }

  void onChange() {
    if (downloadManager.error) {
      setState(() {});
    } else if (downloadManager.downloading.length != comics.length) {
      rebuild();
    } else if (key.currentState != null) {
      key.currentState!.updateUi();
    }
  }

  void rebuild() {
    key = GlobalKey<_DownloadingTileState>();
    setState(() {
      comics = List.from(downloadManager.downloading);
    });
  }

  var key = GlobalKey<_DownloadingTileState>();

  @override
  Widget build(BuildContext context) {
    var widgets = <Widget>[];
    for (var i in comics) {
      var key = Key(i.id);
      if (i == comics.first) {
        key = this.key;
      }

      widgets.add(_DownloadingTile(
        comic: i,
        cancel: () {
          showConfirmDialog(context, "取消".tl, "取消下载任务?".tl, () {
            unawaited(downloadManager.cancel(i.id));
          });
        },
        onComicPositionChange: rebuild,
        key: key,
      ));
    }

    final body = ListView.builder(
        itemCount: downloadManager.downloading.length + 1,
        padding: EdgeInsets.zero,
        itemBuilder: (context, index) {
          if (index == 0) {
            String downloadStatus;
            if (downloadManager.isDownloading) {
              downloadStatus = " 下载中".tl;
            } else if (downloadManager.downloading.isNotEmpty) {
              downloadStatus = " 已暂停".tl;
            } else {
              downloadStatus = "";
            }

            String downloadTaskText = "@length 项下载任务".tlParams(
                {"length": downloadManager.downloading.length.toString()});

            String displayText = downloadManager.error
                ? "下载出错".tl
                : downloadTaskText + downloadStatus;
            return Container(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
                height: 48,
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                    ),
                    downloadManager.isDownloading
                        ? const Icon(
                            Icons.downloading,
                            color: Colors.blue,
                          )
                        : const Icon(
                            Icons.pause_circle_outline_outlined,
                            color: Colors.red,
                          ),
                    const SizedBox(
                      width: 12,
                    ),
                    Text(displayText),
                    const Spacer(),
                    if (downloadManager.downloading.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          downloadManager.isDownloading
                              ? unawaited(downloadManager.pause())
                              : downloadManager.start();
                          setState(() {});
                        },
                        child: downloadManager.isDownloading
                            ? Text("暂停".tl)
                            : (downloadManager.error
                                ? Text("重试".tl)
                                : Text("继续".tl)),
                      ),
                    const SizedBox(
                      width: 16,
                    ),
                  ],
                ));
          } else {
            return widgets[index - 1];
          }
        });

    return PopUpWidgetScaffold(
      title: "下载管理器".tl,
      tailing: [
        IconButton(
          key: const ValueKey('download-queue-entry'),
          tooltip: '下载与队列'.tl,
          icon: const Icon(Icons.download_outlined),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            useSafeArea: true,
            isScrollControlled: true,
            builder: (_) => const SafeArea(
                child: SingleChildScrollView(child: DownloadQueuePanel())),
          ),
        ),
      ],
      body: body,
    );
  }
}

class _DownloadingTile extends StatefulWidget {
  const _DownloadingTile({
    required this.comic,
    required this.cancel,
    required this.onComicPositionChange,
    super.key,
  });

  final DownloadingItem comic;

  final void Function() cancel;

  final void Function() onComicPositionChange;

  @override
  State<_DownloadingTile> createState() => _DownloadingTileState();
}

/// 将剩余秒数格式化为天:时:分:秒，省略前导的零单位，最少保留分:秒。
String formatDownloadRemaining(int seconds) {
  if (seconds < 0) seconds = 0;
  final days = seconds ~/ Duration.secondsPerDay;
  final hours = (seconds % Duration.secondsPerDay) ~/ Duration.secondsPerHour;
  final minutes =
      (seconds % Duration.secondsPerHour) ~/ Duration.secondsPerMinute;
  final secs = seconds % Duration.secondsPerMinute;
  final ss = secs.toString().padLeft(2, '0');
  if (days > 0) {
    return '$days:${hours.toString().padLeft(2, '0')}:'
        '${minutes.toString().padLeft(2, '0')}:$ss';
  }
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
  return '$minutes:$ss';
}

class _DownloadingTileState extends State<_DownloadingTile> {
  bool _expanded = false;

  void updateUi() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final comic = widget.comic;
    final manager = DownloadManager();
    final total = comic.totalPages;
    final done = comic.downloadedPages;
    final known = total > 0;
    final value = known ? (done / total).clamp(0.0, 1.0) : null;
    final percent = value == null ? null : '${(value * 100).round()}%';
    final isFirst = identical(manager.downloading.firstOrNull, comic);
    final active = isFirst && manager.isDownloading;
    final String leftText;
    if (!known) {
      if (isFirst && manager.error) {
        final reason = comic.failureReason;
        leftText = reason != null && reason.isNotEmpty
            ? reason
            : (comic.type.isVideo ? "获取视频信息失败" : "获取图片信息失败").tl;
      } else {
        leftText = isFirst
            ? (comic.type.isVideo ? "获取视频信息..." : "获取图片信息...").tl
            : '--';
      }
    } else if (active) {
      leftText = '${_bytesToSize(comic.currentSpeed)}/s';
    } else {
      leftText = '--';
    }
    final eta = active ? comic.estimatedRemainingSeconds : null;
    final rightText = eta == null ? '--' : formatDownloadRemaining(eta);

    final isPaused = manager.isItemPaused(comic);
    final failed =
        comic.failureReason != null && comic.failureReason!.isNotEmpty;
    final canRetry = failed || (!active && manager.error && isFirst);
    final summaryText = known
        ? (comic.countsBytes
            ? '${_bytesToSize(comic.downloadedBytes)} / ${_bytesToSize(total)}'
            : '$done/$total 项 · ${_bytesToSize(comic.downloadedBytes)}')
        : '已下载 ${_bytesToSize(comic.downloadedBytes)}';

    final cover =
        CachedImageProvider(comic.cover, headers: {"User-Agent": webUA});
    final cardContent = SizedBox(
      height: 114,
      width: double.infinity,
      child: Row(
        children: [
          Container(
            width: 84,
            height: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: context.colorScheme.secondaryContainer,
            ),
            clipBehavior: Clip.antiAlias,
            child: comic.type.isVideo
                ? (comic.cover.isEmpty
                    ? const Icon(Icons.movie_outlined)
                    : VideoCover(image: cover, shrinkToFit: false))
                : AnimatedImage(
                    image: cover,
                    width: 84,
                    height: double.infinity,
                    fit: BoxFit.cover,
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comic.title,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w500),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        leftText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      rightText,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                _DownloadProgressBar(value: value, label: percent),
              ],
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: 46,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  key: Key('download-item-toggle-${comic.id}'),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  tooltip: manager.isItemPaused(comic) ? '继续' : '暂停',
                  icon: Icon(
                      manager.isItemPaused(comic)
                          ? Icons.play_arrow
                          : Icons.pause,
                      size: 24),
                  onPressed: () {
                    unawaited(manager
                        .toggleItemPause(comic)
                        .then((_) => setState(() {})));
                    setState(() {});
                  },
                ),
                IconButton(
                  key: Key('download-item-cancel-${comic.id}'),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  tooltip: '取消下载',
                  icon: const Icon(Icons.close, size: 22),
                  onPressed: widget.cancel,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _expanded = !_expanded),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cardContent,
            if (_expanded)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: context.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('已下载：$summaryText',
                        style: const TextStyle(fontSize: 12)),
                    if (known)
                      Text(
                          '进度：${comic.countsBytes ? '${(value! * 100).toStringAsFixed(1)}%' : '$done / $total 分片或页'}',
                          style: const TextStyle(fontSize: 12)),
                    if (comic.failureReason?.isNotEmpty == true)
                      Text('失败原因：${comic.failureReason}',
                          style: TextStyle(
                              fontSize: 12, color: context.colorScheme.error)),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (failed || isPaused || canRetry)
                          TextButton.icon(
                            key: Key('download-item-retry-${comic.id}'),
                            onPressed: () =>
                                unawaited(manager.retrySingleItem(comic)),
                            icon: const Icon(Icons.refresh, size: 16),
                            label: Text(failed || canRetry ? '重试' : '立即下载'),
                          ),
                        TextButton(
                          onPressed: () async {
                            await manager.moveToFirst(comic);
                            widget.onComicPositionChange();
                          },
                          child: const Text('优先下载'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _bytesToSize(int bytes) {
    if (bytes < 1024) {
      return "$bytes B";
    } else if (bytes < 1024 * 1024) {
      return "${(bytes / 1024).toStringAsFixed(2)} KB";
    } else if (bytes < 1024 * 1024 * 1024) {
      return "${(bytes / 1024 / 1024).toStringAsFixed(2)} MB";
    } else {
      return "${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
    }
  }
}

class _DownloadProgressBar extends StatelessWidget {
  const _DownloadProgressBar({required this.value, this.label});

  final double? value;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final progress = value?.clamp(0.0, 1.0);
    return LayoutBuilder(builder: (context, constraints) {
      const labelWidth = 48.0;
      final maxLeft = constraints.maxWidth > labelWidth
          ? constraints.maxWidth - labelWidth
          : 0.0;
      final left = progress == null
          ? 0.0
          : (progress * constraints.maxWidth - labelWidth / 2)
              .clamp(0.0, maxLeft);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 14,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (label != null)
                  Positioned(
                    left: left,
                    top: 0,
                    width: labelWidth,
                    child: Text(
                      label!,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 10, height: 1.2),
                    ),
                  ),
              ],
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: progress, minHeight: 6),
          ),
        ],
      );
    });
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/network/app_update_downloads.dart';
import 'package:pica_comic/tools/translations.dart';

/// Compact card showing active/completed/failed app update APK downloads in
/// the download manager pages ("下载中" and "已下载").
class AppUpdateTasksSection extends StatelessWidget {
  const AppUpdateTasksSection({super.key, this.showWhenEmpty = false});

  final bool showWhenEmpty;

  String _resultMessage(String result) => switch (result) {
        'permission' => '请在系统设置中允许安装此来源的应用，返回后再次点击「安装」。',
        'signature' => '签名与已安装的应用不兼容，无法覆盖安装。',
        'downgrade' => '已安装的构建号更高，系统无法覆盖安装。',
        'invalid' => '安装包状态已变化，请重新下载后再安装。',
        final r when r.startsWith('error:') => '无法打开系统安装器（$r）',
        _ => '安装包的包名、版本或签名与发布记录不符。',
      };

  Future<void> _install(BuildContext context, AppUpdateTask task) async {
    final result = await AppUpdateDownloadCenter.instance.install(task);
    if (result == 'opened' || !context.mounted) return;
    final message = _resultMessage(result);
    if (result == 'permission') {
      await openInstallUnknownAppPermission();
    }
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppUpdateDownloadCenter.instance,
      builder: (context, _) {
        final center = AppUpdateDownloadCenter.instance;
        final items = center.visibleTasks;
        if (items.isEmpty && !showWhenEmpty) return const SizedBox.shrink();
        final colors = Theme.of(context).colorScheme;
        return Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.outlineVariant)),
          ),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.android, size: 18, color: colors.primary),
                const SizedBox(width: 6),
                Text('应用安装包'.tl,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.primary)),
              ]),
              for (final task in items) ...[
                const SizedBox(height: 6),
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: colors.surfaceContainerHighest.withOpacity(0.5),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(
                            child: Text('${task.displayName}（${task.abi}）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w500)),
                          ),
                          if (task.running)
                            TextButton(
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                              onPressed: () => center.cancel(task.id),
                              child: Text('取消'.tl),
                            )
                          else if (task.verified != null)
                            FilledButton.tonal(
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                              onPressed: task.handingOff
                                  ? null
                                  : () => unawaited(_install(context, task)),
                              child: const Text('安装'),
                            )
                          else
                            TextButton(
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                              onPressed: () => unawaited(
                                  center.start(task.release, task.abi)),
                              child: Text('重试'.tl),
                            ),
                        ]),
                        if (task.running) ...[
                          const SizedBox(height: 4),
                          LinearProgressIndicator(value: task.progress),
                          const SizedBox(height: 2),
                          Text(
                            task.progress == null
                                ? '正在下载更新安装包…'
                                : '正在下载 ${(task.progress! * 100).toStringAsFixed(0)}%',
                            style: TextStyle(
                                fontSize: 11, color: colors.onSurfaceVariant),
                          ),
                        ] else if (task.verified != null)
                          Text('安装包已下载并校验通过，点击「安装」继续',
                              style: TextStyle(
                                  fontSize: 11, color: colors.primary)),
                        if (task.error != null) ...[
                          const SizedBox(height: 4),
                          Text(task.error!,
                              style:
                                  TextStyle(fontSize: 11, color: colors.error)),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

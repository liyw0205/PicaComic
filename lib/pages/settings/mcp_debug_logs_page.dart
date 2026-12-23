import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/tools/translations.dart';

class McpDebugLogsPage extends StatelessWidget {
  const McpDebugLogsPage({super.key});

  String _two(int value) => value.toString().padLeft(2, '0');

  String _time(DateTime value) {
    final local = value.toLocal();
    return '${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}';
  }

  Future<void> _copyLog(BuildContext context, McpDebugLogEntry entry) async {
    final text = const JsonEncoder.withIndent('  ').convert(entry.toJson());
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showToast(message: 'MCP 日志已复制');
  }

  @override
  Widget build(BuildContext context) {
    final server = McpDebugServer.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('MCP 请求日志'),
        actions: [
          ListenableBuilder(
            listenable: server,
            builder: (context, _) => IconButton(
              tooltip: '清空日志',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: server.logs.isEmpty
                  ? null
                  : () => showDialog<void>(
                        context: context,
                        builder: (dialogContext) => AlertDialog(
                          title: const Text('清空 MCP 日志'),
                          content: const Text('确定清空当前会话的 MCP 请求日志？'),
                          actions: [
                            TextButton(
                                onPressed: () =>
                                    Navigator.of(dialogContext).pop(),
                                child: const Text('取消')),
                            TextButton(
                                onPressed: () {
                                  server.clearLogs();
                                  Navigator.of(dialogContext).pop();
                                },
                                child: const Text('清空')),
                          ],
                        ),
                      ),
            ),
          )
        ],
      ),
      body: ListenableBuilder(
        listenable: server,
        builder: (context, _) {
          final logs = server.logs.reversed.toList(growable: false);
          if (logs.isEmpty) {
            return Center(child: Text('暂无 MCP 请求日志'.tl));
          }
          return ListView.separated(
            itemCount: logs.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final entry = logs[index];
              final name = entry.tool ?? entry.rpcMethod ?? entry.httpMethod;
              final error = entry.error;
              final isProblem = entry.status >= 400 || error != null;
              return ListTile(
                key: ValueKey(
                    'mcp-log-${entry.time.microsecondsSinceEpoch}-$index'),
                leading: Icon(
                  isProblem ? Icons.error_outline : Icons.check_circle_outline,
                  color: isProblem
                      ? Theme.of(context).colorScheme.error
                      : Colors.green,
                ),
                title: Text(name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_time(entry.time)} · ${entry.client.isEmpty ? 'local' : entry.client} · '
                      '${entry.status} · ${entry.durationMs}ms',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (error != null)
                      Text(error,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                              fontSize: 12)),
                  ],
                ),
                onLongPress: () => _copyLog(context, entry),
              );
            },
          );
        },
      ),
    );
  }
}

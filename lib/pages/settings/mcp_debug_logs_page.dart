import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/debug/mcp_debug_server.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';

/// Pure filter helper kept top-level for straightforward behavior tests.
List<McpDebugLogEntry> filterMcpDebugLogs({
  required Iterable<McpDebugLogEntry> logs,
  String query = '',
  bool? onlyFailed,
}) {
  final needle = query.trim().toLowerCase();
  final result = <McpDebugLogEntry>[];
  for (final entry in logs.toList().reversed) {
    final problem = entry.status >= 400 || entry.error != null;
    if (onlyFailed == true && !problem) continue;
    if (onlyFailed == false && problem) continue;
    if (needle.isEmpty) {
      result.add(entry);
      continue;
    }
    final haystack = [
      entry.actionLabel,
      entry.rpcMethod ?? '',
      entry.httpMethod,
      entry.client,
      '${entry.status}',
      entry.error ?? '',
      entry.paramsSummary ?? '',
      entry.resultSummary ?? '',
    ].join('\n').toLowerCase();
    if (haystack.contains(needle)) result.add(entry);
  }
  return result;
}

class McpDebugLogsPage extends StatefulWidget {
  const McpDebugLogsPage({super.key});

  @override
  State<McpDebugLogsPage> createState() => _McpDebugLogsPageState();
}

class _McpDebugLogsPageState extends State<McpDebugLogsPage> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  bool? _onlyFailed;
  bool _exporting = false;

  String _two(int value) => value.toString().padLeft(2, '0');

  String _time(DateTime value) {
    final local = value.toLocal();
    return '${local.month}-${local.day} ${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}';
  }

  Future<void> _copyText(String text, String toast) async {
    await Clipboard.setData(ClipboardData(text: redactLogText(text)));
    if (mounted) showToast(message: toast.tl);
  }

  Future<void> _exportVisible(List<McpDebugLogEntry> visible) async {
    if (_exporting) return;
    if (visible.isEmpty) {
      showToast(message: '暂无日志');
      return;
    }
    setState(() => _exporting = true);
    try {
      // saveLog already applies redaction and falls back to Download folder
      // when the system save dialog is unavailable.
      final saved = await saveLog(formatMcpLogsForExport(visible));
      if (mounted) {
        showToast(message: saved != null ? '日志已保存：$saved' : '已取消导出');
      }
    } catch (_) {
      if (mounted) showToast(message: '导出失败');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _showDetail(McpDebugLogEntry entry) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(entry.actionLabel),
        content: SingleChildScrollView(
          child: SelectableText(entry.formattedLine),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: () {
              unawaited(_copyText(entry.formattedLine, 'MCP 日志已复制'));
              Navigator.of(dialogContext).pop();
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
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
            builder: (context, _) {
              final visible = filterMcpDebugLogs(
                  logs: server.logs, query: _query, onlyFailed: _onlyFailed);
              return Row(children: [
                IconButton(
                  tooltip: '导出日志',
                  icon: _exporting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_alt_outlined),
                  onPressed: _exporting || visible.isEmpty
                      ? null
                      : () => unawaited(_exportVisible(visible)),
                ),
                PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'copy') {
                      if (visible.isEmpty) {
                        showToast(message: '暂无日志');
                      } else {
                        unawaited(
                            _copyText(formatMcpLogsForExport(visible), '已复制'));
                      }
                    } else if (value == 'clear') {
                      showDialog<void>(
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
                      );
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'copy', child: Text('复制当前筛选结果')),
                    PopupMenuItem(value: 'clear', child: Text('清空日志')),
                  ],
                ),
              ]);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              key: const Key('mcp-log-search-field'),
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: '搜索工具名、参数或错误'.tl,
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              ChoiceChip(
                label: const Text('全部'),
                selected: _onlyFailed == null,
                onSelected: (_) => setState(() => _onlyFailed = null),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('成功'),
                selected: _onlyFailed == false,
                onSelected: (_) => setState(() => _onlyFailed = false),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('失败'),
                selected: _onlyFailed == true,
                onSelected: (_) => setState(() => _onlyFailed = true),
              ),
            ]),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListenableBuilder(
              listenable: server,
              builder: (context, _) {
                final logs = filterMcpDebugLogs(
                    logs: server.logs, query: _query, onlyFailed: _onlyFailed);
                if (logs.isEmpty) {
                  return Center(child: Text('暂无 MCP 请求日志'.tl));
                }
                return ListView.separated(
                  itemCount: logs.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final entry = logs[index];
                    final error = entry.error;
                    final isProblem = entry.status >= 400 || error != null;
                    final isLifecycle = entry.httpMethod == 'LIFECYCLE';
                    return ListTile(
                      key: ValueKey(
                          'mcp-log-${entry.time.microsecondsSinceEpoch}-$index'),
                      isThreeLine: true,
                      leading: Icon(
                        isLifecycle
                            ? Icons.power_settings_new
                            : isProblem
                                ? Icons.error_outline
                                : Icons.check_circle_outline,
                        color: isProblem
                            ? Theme.of(context).colorScheme.error
                            : isLifecycle
                                ? Theme.of(context).colorScheme.primary
                                : Colors.green,
                      ),
                      title: Text(entry.actionLabel,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        [
                          '${_time(entry.time)} · ${entry.status} · ${entry.durationMs}ms',
                          if (entry.paramsSummary != null)
                            '参数: ${entry.paramsSummary}',
                          if (error != null)
                            '错误: $error'
                          else if (entry.resultSummary != null)
                            entry.resultSummary!,
                        ].join('\n'),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: error != null
                                ? Theme.of(context).colorScheme.error
                                : Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                            fontSize: 12),
                      ),
                      onTap: () => _showDetail(entry),
                      onLongPress: () => unawaited(_copyText(
                          const JsonEncoder.withIndent('  ')
                              .convert(entry.toJson()),
                          'MCP 日志已复制')),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

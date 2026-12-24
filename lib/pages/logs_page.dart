import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';

List<Log> filterLogEntries({
  required Iterable<Log> logs,
  String query = '',
  LogLevel? level,
  String? title,
  DateTimeRange? dateRange,
}) {
  final normalizedQuery = query.trim().toLowerCase();
  final start = dateRange == null
      ? null
      : DateTime(
          dateRange.start.year, dateRange.start.month, dateRange.start.day);
  final endExclusive = dateRange == null
      ? null
      : DateTime(
          dateRange.end.year, dateRange.end.month, dateRange.end.day + 1);
  final result = logs.toList().reversed.where((entry) {
    if (level != null && entry.level != level) return false;
    if (title != null && entry.title != title) return false;
    if (start != null && entry.time.isBefore(start)) return false;
    if (endExclusive != null && !entry.time.isBefore(endExclusive)) {
      return false;
    }
    if (normalizedQuery.isEmpty) return true;
    return entry.title.toLowerCase().contains(normalizedQuery) ||
        entry.content.toLowerCase().contains(normalizedQuery);
  }).toList();
  return result;
}

class LogsPage extends StatefulWidget {
  const LogsPage({super.key});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _search = TextEditingController();
  Timer? _refresh;
  List<Log> _snapshot = const [];
  final Set<Log> _snapshotEntries = HashSet<Log>.identity();
  List<Log> _visible = const [];
  Map<LogLevel?, int> _counts = const {};
  LogLevel? _level;
  String? _title;
  DateTimeRange? _dateRange;
  String _query = '';
  int _revision = 0;
  int _pending = 0;
  bool _listCleared = false;
  bool _exporting = false;

  bool get _hasFilters =>
      _query.trim().isNotEmpty ||
      _level != null ||
      _title != null ||
      _dateRange != null;

  bool get _atLatest => !_scroll.hasClients || _scroll.offset <= 24;

  @override
  void initState() {
    super.initState();
    _takeSnapshot();
    LogManager.changes.addListener(_onLogsChanged);
  }

  @override
  void dispose() {
    LogManager.changes.removeListener(_onLogsChanged);
    _refresh?.cancel();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _takeSnapshot() {
    _snapshot = List.of(LogManager.logs);
    _snapshotEntries
      ..clear()
      ..addAll(_snapshot);
    _revision = LogManager.changes.value;
    _pending = 0;
    _listCleared = false;
    _recompute();
  }

  void _recompute() {
    final matching = filterLogEntries(
      logs: _snapshot,
      query: _query,
      title: _title,
      dateRange: _dateRange,
    );
    final counts = <LogLevel?, int>{null: matching.length};
    for (final level in LogLevel.values) {
      counts[level] = matching.where((entry) => entry.level == level).length;
    }
    _counts = counts;
    _visible = _level == null
        ? matching
        : matching.where((entry) => entry.level == _level).toList();
  }

  void _onLogsChanged() {
    if (LogManager.logs.isEmpty) _listCleared = true;
    _refresh ??= Timer(const Duration(milliseconds: 250), () {
      _refresh = null;
      if (!mounted) return;
      final current = LogManager.logs;
      setState(() {
        if (_listCleared || _atLatest) {
          _takeSnapshot();
          return;
        }
        // Count retained additions by identity: equal messages at different
        // times are distinct, and the log cap may evict the snapshot's tail.
        _pending = filterLogEntries(
          logs: current.where((entry) => !_snapshotEntries.contains(entry)),
          query: _query,
          level: _level,
          title: _title,
          dateRange: _dateRange,
        ).length;
      });
    });
  }

  bool _onScrollEnd(ScrollEndNotification notification) {
    if (_atLatest && (_pending > 0 || LogManager.changes.value != _revision)) {
      setState(_takeSnapshot);
    }
    return false;
  }

  void _updateFilters(VoidCallback update) {
    setState(() {
      update();
      _takeSnapshot();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _showLatest() {
    setState(_takeSnapshot);
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year, now.month, now.day),
      initialDateRange: _dateRange,
      helpText: '筛选日期'.tl,
    );
    if (picked == null || !mounted) return;
    _updateFilters(() => _dateRange = picked);
  }

  String _dateLabel(BuildContext context) {
    final range = _dateRange!;
    final localizations = MaterialLocalizations.of(context);
    return '${localizations.formatShortDate(range.start)} - '
        '${localizations.formatShortDate(range.end)}';
  }

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: redactLogText(text)));
      if (mounted) showToast(message: '已复制'.tl);
    } catch (error) {
      Log.warning('Logs', 'Clipboard failed: ${safeNetworkError(error)}');
      if (mounted) showToast(message: '复制失败'.tl);
    }
  }

  void _copyVisible() {
    if (_visible.isEmpty) {
      showToast(message: '暂无日志'.tl);
      return;
    }
    final text = _visible.reversed.map((entry) => entry.toString()).join();
    unawaited(_copy(text.trimRight()));
  }

  Future<void> _exportAll() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final savedPath = await saveLog(LogManager.exportString());
      if (savedPath != null && mounted) {
        showToast(message: '日志已保存：$savedPath');
      }
    } catch (error) {
      Log.warning('Logs', 'Export failed: ${safeNetworkError(error)}');
      if (mounted) showToast(message: '导出失败'.tl);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _clearLogs() {
    showConfirmDialog(context, '清空日志'.tl, '仅清除此页面中的日志列表，日志文件会保留。'.tl, () {
      LogManager.clear();
      if (mounted) setState(_takeSnapshot);
    });
  }

  void _handleMenu(String value) {
    switch (value) {
      case 'copy':
        _copyVisible();
        break;
      case 'clear':
        _clearLogs();
        break;
      case 'limit':
        LogManager.ignoreLimitation = true;
        showToast(message: '仅在本次运行时有效'.tl);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('日志'.tl),
        actions: [
          IconButton(
            tooltip: '导出完整诊断日志'.tl,
            onPressed: _exporting ? null : _exportAll,
            icon: const Icon(Icons.save_alt_outlined),
          ),
          PopupMenuButton<String>(
            onSelected: _handleMenu,
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'copy',
                child: Text('复制当前筛选结果'.tl),
              ),
              if (!LogManager.ignoreLimitation)
                PopupMenuItem(
                  value: 'limit',
                  child: Text('禁用长度限制'.tl),
                ),
              PopupMenuItem(
                value: 'clear',
                child: Text('清空日志'.tl),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          _buildFilters(context),
          Expanded(child: _buildLogList(context)),
        ],
      ),
    );
  }

  Widget _buildFilters(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('log-search-field'),
                  controller: _search,
                  onChanged: (value) => _updateFilters(() => _query = value),
                  decoration: InputDecoration(
                    hintText: '搜索日志'.tl,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除'.tl,
                            onPressed: () {
                              _search.clear();
                              _updateFilters(() => _query = '');
                            },
                            icon: const Icon(Icons.clear),
                          ),
                    isDense: true,
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                key: const ValueKey('log-date-filter'),
                tooltip: '筛选日期'.tl,
                onPressed: _pickDateRange,
                icon: const Icon(Icons.date_range),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (_title case final selectedTitle?)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InputChip(
                      key: const ValueKey('log-title-filter'),
                      avatar: const Icon(Icons.sell_outlined, size: 16),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 144),
                        child: Text(selectedTitle.isEmpty ? '-' : selectedTitle,
                            overflow: TextOverflow.ellipsis),
                      ),
                      onDeleted: () => _updateFilters(() => _title = null),
                    ),
                  ),
                if (_dateRange != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InputChip(
                      key: const ValueKey('log-date-filter-chip'),
                      avatar: const Icon(Icons.date_range, size: 16),
                      label: Text(_dateLabel(context)),
                      onDeleted: () => _updateFilters(() => _dateRange = null),
                    ),
                  ),
                for (final level in <LogLevel?>[
                  null,
                  LogLevel.error,
                  LogLevel.warning,
                  LogLevel.info,
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: ValueKey('log-level-${level?.name ?? 'all'}'),
                      showCheckmark: false,
                      label:
                          Text('${_levelLabel(level)} ${_counts[level] ?? 0}'),
                      selected: _level == level,
                      onSelected: (_) => _updateFilters(() => _level = level),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogList(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (_visible.isEmpty) {
      return Center(
        child: Text(
          _hasFilters ? '没有匹配的日志'.tl : '暂无日志'.tl,
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
      );
    }
    return Stack(
      children: [
        NotificationListener<ScrollEndNotification>(
          onNotification: _onScrollEnd,
          child: ListView.builder(
            key: const ValueKey('log-list'),
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            itemCount: _visible.length,
            itemBuilder: (context, index) {
              final entry = _visible[index];
              return _buildLogEntry(context, entry);
            },
          ),
        ),
        if (_pending > 0)
          Positioned(
            top: 8,
            left: 0,
            right: 0,
            child: Center(
              child: FilledButton.tonalIcon(
                onPressed: _showLatest,
                icon: const Icon(Icons.arrow_downward, size: 16),
                label: Text('@n 条新日志'.tlParams({'n': '$_pending'})),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLogEntry(BuildContext context, Log entry) {
    final colors = Theme.of(context).colorScheme;
    final levelColor = switch (entry.level) {
      LogLevel.error => colors.error,
      LogLevel.warning => colors.tertiary,
      LogLevel.info => colors.primary,
    };
    return Padding(
      key: ObjectKey(entry),
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => _updateFilters(() =>
                      _title = _title == entry.title ? null : entry.title),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text(
                      entry.title.isEmpty ? '-' : entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _title == entry.title
                            ? colors.primary
                            : colors.onSurfaceVariant,
                        fontWeight: _title == entry.title
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _levelLabel(entry.level),
                style:
                    TextStyle(color: levelColor, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  _formatLogTime(context, entry.time),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ),
              IconButton(
                key: ValueKey('copy-log-${entry.time.microsecondsSinceEpoch}'),
                tooltip: '复制'.tl,
                visualDensity: VisualDensity.compact,
                onPressed: () => unawaited(_copy(entry.toString().trimRight())),
                icon: const Icon(Icons.copy, size: 18),
              ),
            ],
          ),
          SelectionArea(child: Text(entry.content)),
          const Divider(height: 16),
        ],
      ),
    );
  }
}

String _levelLabel(LogLevel? level) => switch (level) {
      null => '全部'.tl,
      LogLevel.error => '错误'.tl,
      LogLevel.warning => '警告'.tl,
      LogLevel.info => '信息'.tl,
    };

String _formatLogTime(BuildContext context, DateTime time) {
  final localizations = MaterialLocalizations.of(context);
  final clock = localizations.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: true,
  );
  final now = DateTime.now();
  if (time.year == now.year && time.month == now.month && time.day == now.day) {
    return clock;
  }
  return '${localizations.formatShortDate(time)} $clock';
}

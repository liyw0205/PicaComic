import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/tools/source_health_checker.dart';
import 'package:pica_comic/tools/translations.dart';

class SourceHealthPanel extends StatefulWidget {
  const SourceHealthPanel({super.key, this.probe});

  @visibleForTesting
  final SourceHealthProbeFn? probe;

  @override
  State<SourceHealthPanel> createState() => _SourceHealthPanelState();
}

class _SourceHealthPanelState extends State<SourceHealthPanel> {
  List<SourceHealthItem> _items = [];
  bool _running = false;
  int _runId = 0;

  @override
  void initState() {
    super.initState();
    _startCheck();
  }

  void _startCheck() {
    final id = ++_runId;
    setState(() {
      _running = true;
      _items = [
        for (final key in SourceHealthChecker.targets.keys)
          if (ComicSource.find(key) != null &&
              appdata.appSettings.isComicSourceEnabled(key))
            SourceHealthItem(
                key: key, name: SourceHealthChecker.displayName(key)),
      ];
    });
    SourceHealthChecker.runAll(
      enabledKeys: _items.map((e) => e.key).toList(),
      probe: widget.probe,
      onUpdate: (updated) {
        if (!mounted || id != _runId) return;
        setState(() => _items = List.of(updated));
      },
    ).then((result) {
      if (!mounted || id != _runId) return;
      setState(() {
        _items = result;
        _running = false;
      });
    });
  }

  Color _colorFor(SourceHealthState state, ColorScheme scheme) =>
      switch (state) {
        SourceHealthState.healthy => Colors.green,
        SourceHealthState.challenge => Colors.orange,
        SourceHealthState.blocked ||
        SourceHealthState.httpError ||
        SourceHealthState.unreachable =>
          scheme.error,
        SourceHealthState.checking => scheme.outline,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text('源健康自检'.tl),
        actions: [
          IconButton(
            key: const Key('source-health-copy-report'),
            tooltip: '复制诊断报告'.tl,
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: () async {
              final report =
                  SourceHealthChecker.formatReport(_items, appdata.settings[8]);
              await Clipboard.setData(ClipboardData(text: report));
              if (mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text('诊断报告已复制'.tl)));
              }
            },
          ),
        ],
      ),
      body: _items.isEmpty
          ? Center(child: Text('未启用支持自检的视频源'.tl))
          : RefreshIndicator(
              onRefresh: () async => _startCheck(),
              child: ListView.builder(
                itemCount: _items.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text('检测各视频源首页可达性、CF 拦截与基础格式（结果仅供排查参考）'.tl,
                                style: TextStyle(
                                    color: scheme.outline, fontSize: 12)),
                          ),
                          TextButton.icon(
                            key: const Key('source-health-rerun'),
                            onPressed: _running ? null : _startCheck,
                            icon: const Icon(Icons.refresh, size: 18),
                            label: Text('重新检测'.tl),
                          ),
                        ],
                      ),
                    );
                  }
                  final item = _items[index - 1];
                  final color = _colorFor(item.state, scheme);
                  return ListTile(
                    key: Key('source-health-row-${item.key}'),
                    leading: item.state == SourceHealthState.checking
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(
                            item.state == SourceHealthState.healthy
                                ? Icons.check_circle_outline
                                : item.state == SourceHealthState.challenge
                                    ? Icons.verified_user_outlined
                                    : Icons.error_outline,
                            color: color),
                    title: Text(item.name),
                    subtitle: item.detail.isEmpty
                        ? null
                        : Text(item.detail,
                            style: const TextStyle(fontSize: 12)),
                    trailing: Text(
                      item.state == SourceHealthState.checking
                          ? item.stateLabel
                          : '${item.stateLabel} · ${item.milliseconds}ms',
                      style: TextStyle(color: color, fontSize: 13),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

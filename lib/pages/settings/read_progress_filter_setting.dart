import 'package:flutter/material.dart';

import '../../foundation/read_progress_filter.dart';
import '../../foundation/reader_settings.dart';
import '../../tools/translations.dart';

class ReadProgressFilterSetting extends StatefulWidget {
  const ReadProgressFilterSetting({super.key});

  @override
  State<ReadProgressFilterSetting> createState() => _ReadProgressFilterState();
}

class _ReadProgressFilterState extends State<ReadProgressFilterSetting> {
  final filter = ReadProgressFilter.instance;
  late ReadProgressFilterSettings selected = filter.settings;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    ReaderSettings.instance.addListener(_changed);
  }

  void _changed() {
    if (!saving) setState(() => selected = filter.settings);
  }

  Future<void> _save(ReadProgressFilterSettings next) async {
    setState(() {
      saving = true;
      selected = next;
      error = null;
    });
    try {
      await filter.save(next);
    } catch (_) {
      if (mounted) error = '无法保存进度筛选'.tl;
    } finally {
      if (mounted) {
        setState(() {
          selected = filter.settings;
          saving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    ReaderSettings.instance.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.visibility_off_outlined),
            title: Text('按阅读进度隐藏'.tl),
            value: selected.enabled,
            onChanged: saving
                ? null
                : (enabled) => _save(selected.copyWith(enabled: enabled)),
          ),
          if (selected.enabled)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(children: [
                Row(children: [
                  Expanded(child: Text('隐藏阈值'.tl)),
                  Text('${selected.threshold}%'),
                ]),
                Slider(
                    value: selected.threshold.toDouble(),
                    min: 1,
                    max: 100,
                    divisions: 99,
                    label: '${selected.threshold}%',
                    onChanged: saving
                        ? null
                        : (value) => setState(() => selected =
                            selected.copyWith(threshold: value.round())),
                    onChangeEnd: saving ? null : (_) => _save(selected)),
              ]),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      );
}

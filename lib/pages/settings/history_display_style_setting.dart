import 'package:flutter/material.dart';

import '../../foundation/history_display_settings.dart';
import '../../tools/translations.dart';

class HistoryDisplayStyleSetting extends StatefulWidget {
  const HistoryDisplayStyleSetting({super.key});

  @override
  State<HistoryDisplayStyleSetting> createState() =>
      _HistoryDisplayStyleState();
}

class _HistoryDisplayStyleState extends State<HistoryDisplayStyleSetting> {
  final settings = HistoryDisplaySettings.instance;
  late HistoryDisplayStyle selected = settings.style;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    settings.changes.addListener(_changed);
  }

  void _changed() {
    if (!saving) setState(() => selected = settings.style);
  }

  Future<void> _save(HistoryDisplayStyle value) async {
    setState(() {
      selected = value;
      saving = true;
      error = null;
    });
    try {
      await settings.save(value);
    } catch (_) {
      if (mounted) error = '无法保存历史样式'.tl;
    } finally {
      if (mounted) {
        setState(() {
          selected = settings.style;
          saving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    settings.changes.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
      leading: const Icon(Icons.view_carousel_outlined),
      title: Text('首页历史样式'.tl),
      subtitle: DropdownButtonFormField<HistoryDisplayStyle>(
          key: ValueKey(selected),
          initialValue: selected,
          isExpanded: true,
          decoration: InputDecoration(
              isDense: true, border: InputBorder.none, errorText: error),
          items: [
            DropdownMenuItem(
                value: HistoryDisplayStyle.cover, child: Text('封面'.tl)),
            DropdownMenuItem(
                value: HistoryDisplayStyle.text, child: Text('文字'.tl)),
          ],
          onChanged: saving ? null : (value) => _save(value!)));
}

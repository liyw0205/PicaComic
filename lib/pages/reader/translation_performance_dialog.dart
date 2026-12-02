import 'package:flutter/material.dart';

import '../../foundation/page_translation/translation_performance_settings.dart';
import '../../tools/translations.dart';

Future<void> showTranslationPerformanceSettings(BuildContext context) =>
    showDialog(
        context: context, builder: (_) => const TranslationPerformanceDialog());

class TranslationPerformanceDialog extends StatefulWidget {
  const TranslationPerformanceDialog({super.key});
  @override
  State<TranslationPerformanceDialog> createState() => _PerformanceState();
}

class _PerformanceState extends State<TranslationPerformanceDialog> {
  int concurrency = TranslationPerformanceSettings.instance.concurrency;
  bool saving = false;
  String? error;

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      await TranslationPerformanceSettings.instance.save(concurrency);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => error = '无法保存翻译性能设置'.tl);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('翻译性能'.tl),
          content: SizedBox(
              width: 360,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<int>(
                    key: const ValueKey('translation-request-concurrency'),
                    initialValue: concurrency,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: '同时翻译请求'.tl),
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1')),
                      DropdownMenuItem(value: 2, child: Text('2')),
                    ],
                    onChanged: saving
                        ? null
                        : (value) => setState(() => concurrency = value!)),
                if (saving) const LinearProgressIndicator(),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ])),
          actions: [
            TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: Text('取消'.tl)),
            FilledButton(
                onPressed: saving ? null : _save, child: Text('保存'.tl)),
          ]);
}

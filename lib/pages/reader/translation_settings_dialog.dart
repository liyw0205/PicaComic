import 'package:flutter/material.dart';

import '../../foundation/page_translation/translation_provider.dart';
import '../../tools/translations.dart';

class TranslationSettingsDialog extends StatefulWidget {
  const TranslationSettingsDialog(this.config, {super.key});
  final TranslationConfig? config;

  @override
  State<TranslationSettingsDialog> createState() => _TranslationSettingsState();
}

class _TranslationSettingsState extends State<TranslationSettingsDialog> {
  late final base = TextEditingController(
      text: widget.config?.base ?? 'https://api.openai.com/v1');
  late final model = TextEditingController(text: widget.config?.model ?? '');
  late final keyInput = TextEditingController(text: widget.config?.key ?? '');
  late String target =
      widget.config?.target ?? TranslationConfig.languages.first;
  String? error;
  @override
  void dispose() {
    base.dispose();
    model.dispose();
    keyInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('图片翻译设置'.tl),
          content: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                Text('首次翻译需下载约 20.5 MiB 的识别模型，识别出的文字将发送到所选服务。'.tl),
                TextField(
                    controller: base,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(labelText: 'OpenAI 兼容地址'.tl)),
                TextField(
                    controller: model,
                    decoration: InputDecoration(labelText: '模型名称'.tl)),
                TextField(
                    controller: keyInput,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'API Key')),
                DropdownButtonFormField<String>(
                    initialValue: target,
                    decoration: InputDecoration(labelText: '目标语言'.tl),
                    items: TranslationConfig.languages
                        .map((lang) =>
                            DropdownMenuItem(value: lang, child: Text(lang)))
                        .toList(),
                    onChanged: (value) => setState(() => target = value!)),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context), child: Text('取消'.tl)),
            FilledButton(
                onPressed: () {
                  final cfg = TranslationConfig(base.text.trim(),
                      model.text.trim(), keyInput.text.trim(), target);
                  if (cfg.endpoint == null || cfg.model.isEmpty) {
                    setState(() => error = '请填写有效的服务地址和模型名称'.tl);
                    return;
                  }
                  Navigator.pop(context, cfg);
                },
                child: Text('保存'.tl)),
          ]);
}

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';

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
  late TranslationService service =
      widget.config?.service ?? TranslationService.openai;
  final drafts = <TranslationService, TranslationConfig>{};
  CancelToken? testing;
  String? testResult;
  String? error;
  TranslationConfig get config => TranslationConfig(
      base.text.trim(), model.text.trim(), keyInput.text.trim(), target,
      service: service);

  void _select(TranslationService value) {
    drafts[service] = config;
    final saved = drafts[value];
    setState(() {
      service = value;
      base.text = saved?.base ?? value.base;
      model.text = saved?.model ?? '';
      keyInput.text = saved?.key ?? '';
      error = testResult = null;
    });
  }

  Future<void> _test() async {
    final cfg = config;
    if (!cfg.valid) {
      setState(() => error = '请检查服务地址、模型、Key 和目标语言'.tl);
      return;
    }
    final token = CancelToken();
    setState(() {
      testing = token;
      error = testResult = null;
    });
    try {
      final result = await cfg.translate(['Hello.'], cancelToken: token);
      if (mounted) setState(() => testResult = result.single);
    } catch (e) {
      if (mounted)
        setState(
            () => error = e is TranslationError ? e.message.tl : '测试失败'.tl);
    } finally {
      if (mounted) setState(() => testing = null);
    }
  }

  @override
  void dispose() {
    testing?.cancel();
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
                DropdownButtonFormField<TranslationService>(
                    isExpanded: true,
                    initialValue: service,
                    decoration: const InputDecoration(labelText: '翻译服务'),
                    items: [
                      for (final item in TranslationService.values)
                        DropdownMenuItem(value: item, child: Text(item.label))
                    ],
                    onChanged: testing != null
                        ? null
                        : (value) {
                            if (value != null) _select(value);
                          }),
                if (service != TranslationService.google) ...[
                  TextField(
                      controller: base,
                      enabled: testing == null,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(labelText: '服务地址'.tl)),
                  TextField(
                      controller: model,
                      enabled: testing == null,
                      decoration: InputDecoration(labelText: '模型名称'.tl)),
                  TextField(
                      controller: keyInput,
                      enabled: testing == null,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(labelText: 'API Key')),
                ],
                DropdownButtonFormField<String>(
                    isExpanded: true,
                    initialValue: target,
                    decoration: InputDecoration(labelText: '目标语言'.tl),
                    items: TranslationConfig.languages
                        .map((lang) =>
                            DropdownMenuItem(value: lang, child: Text(lang)))
                        .toList(),
                    onChanged: testing != null
                        ? null
                        : (value) => setState(() => target = value!)),
                if (testing != null) const LinearProgressIndicator(),
                if (testResult != null) SelectableText(testResult!),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ])),
          actions: [
            TextButton(
                onPressed: testing != null ? () => testing!.cancel() : _test,
                child: Text(testing != null ? '取消测试' : '测试翻译')),
            TextButton(
                onPressed: () => Navigator.pop(context), child: Text('取消'.tl)),
            FilledButton(
                onPressed: testing != null
                    ? null
                    : () {
                        final cfg = config;
                        if (!cfg.valid) {
                          setState(() => error = '请检查服务地址、模型、Key 和目标语言'.tl);
                          return;
                        }
                        Navigator.pop(context, cfg);
                      },
                child: Text('保存'.tl)),
          ]);
}

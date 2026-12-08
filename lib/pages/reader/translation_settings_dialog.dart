import 'package:flutter/material.dart';
import 'package:dio/dio.dart';

import '../../foundation/page_translation/translation_provider.dart';
import '../../foundation/page_translation/script_translation.dart';
import '../../foundation/page_translation/script_runtime.dart';
import '../../tools/translations.dart';
import 'translation_display_dialog.dart';
import 'translation_performance_dialog.dart';

class TranslationSettingsDialog extends StatefulWidget {
  const TranslationSettingsDialog(this.config, {super.key, this.client});
  final TranslationConfig? config;
  final Dio? client;

  @override
  State<TranslationSettingsDialog> createState() => _TranslationSettingsState();
}

class _TranslationSettingsState extends State<TranslationSettingsDialog> {
  final name = TextEditingController();
  final base = TextEditingController();
  final model = TextEditingController();
  final keyInput = TextEditingController();
  final prompt = TextEditingController();
  final script = TextEditingController();
  String target = TranslationConfig.languages.first;
  TranslationService service = TranslationService.openai;
  final drafts = <String, Map<TranslationService, TranslationConfig>>{};
  final profiles = <TranslationProfile>[];
  String active = 'default';
  bool loading = true,
      saving = false,
      fetchingModels = false,
      choosingModel = false;
  CancelToken? testing;
  String? testResult, error;
  bool get busy => loading || saving || testing != null || choosingModel;
  TranslationConfig get config => TranslationConfig(
      base.text.trim(), model.text.trim(), keyInput.text.trim(), target,
      service: service,
      prompt: prompt.text.trim(),
      script: script.text,
      profileId: active);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final saved = await TranslationProfiles.load();
      if (!mounted) return;
      if (saved != null) {
        profiles.addAll(saved.entries);
        active = saved.active;
      }
    } catch (_) {
      error = '无法读取翻译配置，请检查后重新保存'.tl;
    }
    if (!mounted) return;
    if (profiles.isEmpty) {
      final initial = widget.config ??
          TranslationConfig(TranslationService.openai.base, '', '', target);
      profiles.add(TranslationProfile(active, initial.service.label, initial));
    }
    _apply(profiles.firstWhere((entry) => entry.id == active));
    setState(() => loading = false);
  }

  void _apply(TranslationProfile profile) {
    active = profile.id;
    name.text = profile.name;
    final cfg = profile.config;
    service = cfg.service;
    target = cfg.target;
    base.text = cfg.base;
    model.text = cfg.model;
    keyInput.text = cfg.key;
    prompt.text = cfg.prompt;
    script.text = cfg.script;
    testResult = null;
  }

  bool _capture() {
    if (!config.valid || name.text.trim().isEmpty) {
      setState(() => error = '请填写配置名称并检查服务地址、模型、Key 和目标语言'.tl);
      return false;
    }
    final index = profiles.indexWhere((entry) => entry.id == active);
    profiles[index] = TranslationProfile(active, name.text.trim(), config);
    drafts.putIfAbsent(active, () => {})[service] = config;
    return true;
  }

  void _profile(String id) {
    if (id == active || !_capture()) return;
    setState(() {
      _apply(profiles.firstWhere((entry) => entry.id == id));
      error = null;
    });
  }

  void _add() {
    if (profiles.length >= 20) {
      setState(() => error = '最多保存 20 个翻译配置'.tl);
      return;
    }
    if (!_capture()) return;
    setState(() {
      final entry = TranslationProfile(
          DateTime.now().microsecondsSinceEpoch.toString(),
          '',
          TranslationConfig(TranslationService.openai.base, '', '', target));
      profiles.add(entry);
      _apply(entry);
      error = null;
    });
  }

  void _delete() {
    if (profiles.length <= 1) return;
    setState(() {
      profiles.removeWhere((entry) => entry.id == active);
      drafts.remove(active);
      _apply(profiles.first);
      error = null;
    });
  }

  void _select(TranslationService value) {
    final profileDrafts = drafts.putIfAbsent(active, () => {});
    profileDrafts[service] = config;
    final saved = profileDrafts[value];
    setState(() {
      service = value;
      base.text = saved?.base ?? value.base;
      model.text = saved?.model ?? '';
      keyInput.text = saved?.key ?? '';
      prompt.text = saved?.prompt ?? '';
      script.text = saved?.script ??
          (value == TranslationService.script
              ? TranslationScriptTranslator.template
              : '');
      error = testResult = null;
    });
  }

  Future<void> _insertTemplate() async {
    if (script.text.trim().isNotEmpty &&
        script.text != TranslationScriptTranslator.template) {
      final replace = await showDialog<bool>(
          context: context,
          builder: (context) =>
              AlertDialog(title: Text('替换翻译脚本？'.tl), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text('取消'.tl)),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text('替换'.tl))
              ]));
      if (replace != true ||
          !mounted ||
          busy ||
          service != TranslationService.script) {
        return;
      }
    }
    setState(() {
      script.text = TranslationScriptTranslator.template;
      error = testResult = null;
    });
  }

  Future<void> _request({bool models = false}) async {
    final cfg = config;
    if (!models && !cfg.valid) {
      setState(() => error = '请检查服务地址、模型、Key 和目标语言'.tl);
      return;
    }
    final token = CancelToken();
    setState(() {
      testing = token;
      fetchingModels = models;
      error = testResult = null;
    });
    try {
      if (models) {
        final values =
            await cfg.listModels(client: widget.client, cancelToken: token);
        if (!mounted || token.isCancelled) return;
        if (values.isEmpty) {
          setState(() => error = '服务未返回模型，可手动填写模型名称'.tl);
          return;
        }
        setState(() {
          choosingModel = true;
        });
        final selected = await showDialog<String>(
            context: context,
            builder: (context) =>
                SimpleDialog(title: Text('选择模型'.tl), children: [
                  for (final value in values)
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(context, value),
                        child: Text(value))
                ]));
        if (selected != null &&
            mounted &&
            !token.isCancelled &&
            identical(testing, token)) {
          model.text = selected;
        }
      } else {
        final result = await cfg
            .translate(['Hello.'], client: widget.client, cancelToken: token);
        if (mounted && !token.isCancelled && identical(testing, token)) {
          setState(() => testResult = result.single);
        }
      }
    } catch (e) {
      if (mounted && !token.isCancelled && identical(testing, token)) {
        setState(() => error = e is TranslationError
            ? e.message.tl
            : models
                ? '获取模型失败，可手动填写模型名称'.tl
                : '测试失败'.tl);
      }
    } finally {
      if (mounted && identical(testing, token)) {
        setState(() {
          testing = null;
          choosingModel = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (!_capture()) return;
    setState(() => saving = true);
    try {
      await TranslationProfiles(active, profiles).save();
      if (mounted) Navigator.pop(context, config);
    } catch (_) {
      if (mounted) setState(() => error = '无法保存翻译配置，请检查配置后重试'.tl);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    testing?.cancel();
    for (final input in [name, base, model, keyInput, prompt, script]) {
      input.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('图片翻译设置'.tl),
          content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                    if (!loading) ...[
                      Row(children: [
                        Expanded(
                            child: InputDecorator(
                                decoration:
                                    InputDecoration(labelText: '服务配置'.tl),
                                child: DropdownButton<String>(
                                    key: ValueKey('profile-$active'),
                                    isExpanded: true,
                                    value: active,
                                    underline: const SizedBox(),
                                    items: [
                                      for (final entry in profiles)
                                        DropdownMenuItem(
                                            value: entry.id,
                                            child: Text(
                                                entry.name.isEmpty
                                                    ? '新配置'.tl
                                                    : entry.name,
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis))
                                    ],
                                    onChanged: busy
                                        ? null
                                        : (value) {
                                            if (value != null) _profile(value);
                                          }))),
                        IconButton(
                            tooltip: '添加配置'.tl,
                            onPressed: busy ? null : _add,
                            icon: const Icon(Icons.add)),
                        IconButton(
                            tooltip: '删除配置'.tl,
                            onPressed:
                                busy || profiles.length <= 1 ? null : _delete,
                            icon: const Icon(Icons.delete_outline)),
                      ]),
                      TextField(
                          key: const ValueKey('profile-name'),
                          controller: name,
                          enabled: !busy,
                          maxLength: 80,
                          decoration: InputDecoration(labelText: '配置名称'.tl)),
                      DropdownButtonFormField<TranslationService>(
                          key: ValueKey('service-${service.name}'),
                          isExpanded: true,
                          initialValue: service,
                          decoration: InputDecoration(labelText: '翻译服务'.tl),
                          items: [
                            for (final item in TranslationService.values)
                              DropdownMenuItem(
                                  value: item, child: Text(item.label))
                          ],
                          onChanged: busy
                              ? null
                              : (value) {
                                  if (value != null) _select(value);
                                }),
                      if (service != TranslationService.google) ...[
                        TextField(
                            key: const ValueKey('provider-base'),
                            controller: base,
                            enabled: !busy,
                            keyboardType: TextInputType.url,
                            decoration: InputDecoration(labelText: '服务地址'.tl)),
                        TextField(
                            key: const ValueKey('provider-model'),
                            controller: model,
                            enabled: !busy,
                            decoration: InputDecoration(
                                labelText: '模型名称'.tl,
                                suffixIcon: service == TranslationService.script
                                    ? null
                                    : IconButton(
                                        tooltip: '获取模型列表'.tl,
                                        onPressed: busy
                                            ? null
                                            : () => _request(models: true),
                                        icon: const Icon(Icons.list_alt)))),
                        TextField(
                            key: const ValueKey('provider-key'),
                            controller: keyInput,
                            enabled: !busy,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration:
                                const InputDecoration(labelText: 'API Key')),
                        if (service != TranslationService.script)
                          TextField(
                              key: const ValueKey('provider-prompt'),
                              controller: prompt,
                              enabled: !busy,
                              minLines: 2,
                              maxLines: 5,
                              maxLength: 8000,
                              decoration:
                                  InputDecoration(labelText: '自定义翻译提示词'.tl)),
                        if (service == TranslationService.script)
                          TextField(
                              key: const ValueKey('provider-script'),
                              controller: script,
                              enabled: !busy,
                              autocorrect: false,
                              enableSuggestions: false,
                              minLines: 6,
                              maxLines: 12,
                              maxLength:
                                  TranslationScriptRuntime.maxSourceBytes,
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 13),
                              decoration: InputDecoration(
                                  labelText: 'JavaScript',
                                  suffixIcon: IconButton(
                                      tooltip: '插入模板'.tl,
                                      onPressed: busy ? null : _insertTemplate,
                                      icon: const Icon(Icons.code)))),
                      ],
                      DropdownButtonFormField<String>(
                          key: ValueKey('target-$target'),
                          isExpanded: true,
                          initialValue: target,
                          decoration: InputDecoration(labelText: '目标语言'.tl),
                          items: TranslationConfig.languages
                              .map((lang) => DropdownMenuItem(
                                  value: lang, child: Text(lang)))
                              .toList(),
                          onChanged: busy
                              ? null
                              : (value) => setState(() => target = value!)),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.format_size),
                          title: Text('译文显示'.tl),
                          onTap: busy
                              ? null
                              : () => showTranslationDisplaySettings(context)),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.speed),
                          title: Text('翻译性能'.tl),
                          onTap: busy
                              ? null
                              : () =>
                                  showTranslationPerformanceSettings(context)),
                    ],
                    if (loading ||
                        saving ||
                        (testing != null && !choosingModel))
                      const LinearProgressIndicator(),
                    if (testResult != null) SelectableText(testResult!),
                    if (error != null)
                      Text(error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                  ]))),
          actions: [
            TextButton(
                onPressed: testing != null
                    ? () => testing!.cancel()
                    : busy
                        ? null
                        : () => _request(),
                child: Text(testing != null
                    ? fetchingModels
                        ? '取消获取'.tl
                        : '取消测试'.tl
                    : '测试翻译'.tl)),
            TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: Text('取消'.tl)),
            FilledButton(onPressed: busy ? null : _save, child: Text('保存'.tl)),
          ]);
}

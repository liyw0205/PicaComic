import 'dart:async';

import 'package:flutter/material.dart';

import '../../foundation/page_translation/page_translation.dart';
import '../../foundation/page_translation/translation_provider.dart';
import '../reader/translation_settings_dialog.dart';
import 'translation_glossary_page.dart';

Future<void> configureTranslation(BuildContext context) async {
  try {
    final config = await TranslationConfig.load();
    if (!context.mounted) return;
    final updated = await showDialog<TranslationConfig>(
        context: context, builder: (_) => TranslationSettingsDialog(config));
    if (updated != null) await updated.save();
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('无法读取或保存翻译配置')));
  }
}

class TranslationLibraryPage extends StatefulWidget {
  const TranslationLibraryPage({super.key, this.library});
  final PageTranslation? library;

  @override
  State<TranslationLibraryPage> createState() => _TranslationLibraryState();
}

class _TranslationLibraryState extends State<TranslationLibraryPage> {
  late final library = widget.library ?? PageTranslation.instance;
  final search = TextEditingController();
  final selected = <String>{};
  String? source, language;
  bool busy = false;
  int limit = 40;
  Timer? debounce;

  @override
  void initState() {
    super.initState();
    library.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    debounce?.cancel();
    library.removeListener(_refresh);
    search.dispose();
    super.dispose();
  }

  void _filter(VoidCallback change) {
    setState(() {
      change();
      selected.clear();
      limit = 40;
    });
  }

  Future<void> _edit(TranslationEntry entry) async {
    final values = await showDialog<List<String>>(
        context: context, builder: (_) => _EditTranslation(entry));
    if (values == null || !mounted) return;
    setState(() => busy = true);
    try {
      await library.editEntry(entry, values);
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is TranslationError ? e.message : '无法保存译文')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _delete() async {
    final ids = Set<String>.of(selected);
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('删除译文'),
                content: Text('删除选中的 ${ids.length} 页已存译文？'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('删除'))
                ]));
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      await library.deleteEntries(ids);
      selected.removeAll(ids);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('删除译文失败')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sources = library.librarySources;
    final languages = library.libraryLanguages;
    if (!sources.contains(source)) source = null;
    if (!languages.contains(language)) language = null;
    final entries = library.libraryEntries(
        search: search.text,
        source: source,
        language: language,
        limit: limit + 1);
    final more = entries.length > limit;
    final shown = entries.take(limit).toList();
    return Scaffold(
        appBar: AppBar(
            title: Text(selected.isEmpty ? '翻译库' : '已选 ${selected.length} 页'),
            actions: [
              if (selected.isNotEmpty) ...[
                IconButton(
                    tooltip: '选择已加载页',
                    icon: const Icon(Icons.select_all),
                    onPressed: busy
                        ? null
                        : () => setState(
                            () => selected.addAll(shown.map((e) => e.id)))),
                IconButton(
                    tooltip: '取消选择',
                    icon: const Icon(Icons.deselect),
                    onPressed: busy ? null : () => setState(selected.clear)),
                IconButton(
                    tooltip: '删除所选译文',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: busy ? null : _delete)
              ],
            ]),
        body: Column(children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                  controller: search,
                  decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search), labelText: '搜索作品、原文或译文'),
                  onChanged: (_) {
                    debounce?.cancel();
                    debounce = Timer(const Duration(milliseconds: 250), () {
                      if (mounted) _filter(() {});
                    });
                  })),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Expanded(
                    child: DropdownButton<String>(
                        isExpanded: true,
                        value: source,
                        hint: const Text('全部来源'),
                        items: [
                          const DropdownMenuItem<String>(
                              value: null, child: Text('全部来源')),
                          for (final value in sources)
                            DropdownMenuItem(value: value, child: Text(value))
                        ],
                        onChanged: busy
                            ? null
                            : (value) => _filter(() => source = value))),
                const SizedBox(width: 12),
                Expanded(
                    child: DropdownButton<String>(
                        isExpanded: true,
                        value: language,
                        hint: const Text('全部语言'),
                        items: [
                          const DropdownMenuItem<String>(
                              value: null, child: Text('全部语言')),
                          for (final value in languages)
                            DropdownMenuItem(value: value, child: Text(value))
                        ],
                        onChanged: busy
                            ? null
                            : (value) => _filter(() => language = value))),
              ])),
          if (busy) const LinearProgressIndicator(),
          Expanded(
              child: entries.isEmpty
                  ? const Center(child: Text('暂无匹配的译文'))
                  : ListView.builder(
                      itemCount: shown.length + (more ? 1 : 0),
                      itemBuilder: (_, index) {
                        if (index == shown.length)
                          return TextButton(
                              onPressed: () => setState(() => limit += 40),
                              child: const Text('加载更多'));
                        final entry = shown[index];
                        return ListTile(
                            key: ValueKey(entry.id),
                            leading: Checkbox(
                                value: selected.contains(entry.id),
                                onChanged: busy
                                    ? null
                                    : (value) => setState(() {
                                          if (value == true) {
                                            selected.add(entry.id);
                                          } else {
                                            selected.remove(entry.id);
                                          }
                                        })),
                            title: Text(
                                entry.title.isEmpty
                                    ? entry.page.book
                                    : entry.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${entry.page.source} · ${entry.language}\n'
                                '${entry.page.chapter} · 第 ${entry.page.index + 1} 页 · ${entry.blocks.length} 段'),
                            isThreeLine: true,
                            trailing: PopupMenuButton<String>(
                                tooltip: '译文操作',
                                enabled: !busy,
                                onSelected: (value) {
                                  if (value == 'edit') {
                                    _edit(entry);
                                  } else {
                                    Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                            builder: (_) =>
                                                TranslationGlossaryPage(
                                                    source: entry.page.source,
                                                    book: entry.page.book,
                                                    title: entry.title,
                                                    language: entry.language,
                                                    library: library)));
                                  }
                                },
                                itemBuilder: (_) => [
                                      if (entry.blocks.isNotEmpty)
                                        const PopupMenuItem(
                                            value: 'edit', child: Text('校对译文')),
                                      const PopupMenuItem(
                                          value: 'glossary',
                                          child: Text('本书术语表'))
                                    ]),
                            onTap: busy || entry.blocks.isEmpty
                                ? null
                                : () => _edit(entry));
                      })),
        ]));
  }
}

class _EditTranslation extends StatefulWidget {
  const _EditTranslation(this.entry);
  final TranslationEntry entry;
  @override
  State<_EditTranslation> createState() => _EditTranslationState();
}

class _EditTranslationState extends State<_EditTranslation> {
  late final inputs = [
    for (final block in widget.entry.blocks)
      TextEditingController(text: block.translation)
  ];
  String? error;
  @override
  void dispose() {
    for (final input in inputs) {
      input.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: const Text('校对译文'),
          content: SizedBox(
              width: 480,
              height: MediaQuery.sizeOf(context).height * 0.55,
              child: ListView.separated(
                  itemCount: inputs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (_, i) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SelectableText(widget.entry.blocks[i].original),
                            TextField(
                                controller: inputs[i],
                                minLines: 1,
                                maxLines: 8,
                                decoration:
                                    const InputDecoration(labelText: '译文'))
                          ]))),
          actions: [
            if (error != null) Text(error!),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            FilledButton(
                onPressed: () {
                  final values =
                      inputs.map((input) => input.text.trim()).toList();
                  if (values.any((s) => s.isEmpty || s.length > 10000)) {
                    setState(() => error = '每段译文需为 1 至 10000 字');
                  } else {
                    Navigator.pop(context, values);
                  }
                },
                child: const Text('保存')),
          ]);
}

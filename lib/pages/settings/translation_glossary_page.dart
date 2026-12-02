import 'package:flutter/material.dart';

import '../../foundation/page_translation/page_translation.dart';
import '../../foundation/page_translation/translation_glossary.dart';
import '../../foundation/page_translation/translation_provider.dart';

class TranslationGlossaryPage extends StatefulWidget {
  const TranslationGlossaryPage(
      {required this.source,
      required this.book,
      required this.title,
      required this.language,
      this.library,
      super.key});
  final String source, book, title, language;
  final PageTranslation? library;
  @override
  State<TranslationGlossaryPage> createState() => _GlossaryState();
}

class _GlossaryState extends State<TranslationGlossaryPage> {
  late final library = widget.library ?? PageTranslation.instance;
  late String language = widget.language;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _edit(MapEntry<String, String>? entry) async {
    final result = await showDialog<MapEntry<String, String>>(
        context: context, builder: (_) => _TermDialog(entry));
    if (result == null || !mounted) return;
    final terms = Map<String, String>.of(
        library.glossary(widget.source, widget.book, language).terms);
    if (result.key != entry?.key && terms.containsKey(result.key)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('该原文已存在，请编辑已有术语')));
      return;
    }
    if (entry != null) terms.remove(entry.key);
    terms[result.key] = result.value;
    try {
      library.saveGlossary(
          widget.source, widget.book, language, TranslationGlossary(terms));
      setState(() {});
    } on FormatException catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _delete(MapEntry<String, String> entry) async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('删除术语'),
                content: Text('${entry.key} → ${entry.value}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('删除'))
                ]));
    if (confirmed != true || !mounted) return;
    final terms = Map<String, String>.of(
        library.glossary(widget.source, widget.book, language).terms)
      ..remove(entry.key);
    library.saveGlossary(
        widget.source, widget.book, language, TranslationGlossary(terms));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final terms = library.glossary(widget.source, widget.book, language).terms;
    final query = search.text.trim().toLowerCase();
    final entries = terms.entries
        .where((entry) =>
            entry.key.toLowerCase().contains(query) ||
            entry.value.toLowerCase().contains(query))
        .toList();
    return Scaffold(
        appBar: AppBar(title: const Text('本书术语表'), actions: [
          IconButton(
              tooltip: '添加术语',
              icon: const Icon(Icons.add),
              onPressed: () => _edit(null))
        ]),
        body: Column(children: [
          ListTile(
              title: Text(widget.title.isEmpty ? widget.book : widget.title,
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${widget.source} · ${terms.length} 项')),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownButtonFormField<String>(
                  initialValue: language,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '目标语言'),
                  items: [
                    for (final value in {
                      ...TranslationConfig.languages,
                      language
                    })
                      DropdownMenuItem(value: value, child: Text(value))
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => language = value);
                  })),
          Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search), labelText: '搜索术语'))),
          Expanded(
              child: entries.isEmpty
                  ? const Center(child: Text('暂无匹配的术语'))
                  : ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (_, i) {
                        final entry = entries[i];
                        return ListTile(
                            title: Text(entry.key),
                            subtitle: Text(entry.value),
                            onTap: () => _edit(entry),
                            trailing: IconButton(
                                tooltip: '删除术语',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(entry)));
                      }))
        ]));
  }
}

class _TermDialog extends StatefulWidget {
  const _TermDialog(this.entry);
  final MapEntry<String, String>? entry;
  @override
  State<_TermDialog> createState() => _TermState();
}

class _TermState extends State<_TermDialog> {
  late final original = TextEditingController(text: widget.entry?.key);
  late final translated = TextEditingController(text: widget.entry?.value);
  String? error;
  @override
  void dispose() {
    original.dispose();
    translated.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(widget.entry == null ? '添加术语' : '编辑术语'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: original,
                maxLength: 200,
                decoration: const InputDecoration(labelText: '原文')),
            TextField(
                controller: translated,
                maxLength: 500,
                decoration: const InputDecoration(labelText: '译文')),
            if (error != null) Text(error!)
          ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            FilledButton(
                onPressed: () {
                  final entry =
                      MapEntry(original.text.trim(), translated.text.trim());
                  if (entry.key.isEmpty || entry.value.isEmpty) {
                    setState(() => error = '原文和译文不能为空');
                  } else {
                    Navigator.pop(context, entry);
                  }
                },
                child: const Text('保存'))
          ]);
}

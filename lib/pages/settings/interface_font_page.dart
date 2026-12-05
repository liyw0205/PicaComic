import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/interface_font_manager.dart';
import 'package:pica_comic/foundation/interface_font_settings.dart';
import 'package:pica_comic/tools/translations.dart';

typedef InterfaceFontPicker = Future<XFile?> Function();

class InterfaceFontPage extends StatefulWidget {
  InterfaceFontPage({
    super.key,
    InterfaceFontManager? manager,
    this.filePicker,
  }) : manager = manager ?? InterfaceFontManager.instance;

  final InterfaceFontManager manager;
  final InterfaceFontPicker? filePicker;

  @override
  State<InterfaceFontPage> createState() => _InterfaceFontPageState();
}

class _InterfaceFontPageState extends State<InterfaceFontPage> {
  InterfaceFontManager get _manager => widget.manager;
  List<InterfaceFontFile> _fonts = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reloadFonts());
  }

  Future<void> _reloadFonts() async {
    try {
      final fonts = await _manager.listFonts();
      final uniqueFonts = <String, InterfaceFontFile>{};
      for (final font in fonts) {
        uniqueFonts.putIfAbsent(font.id, () => font);
      }
      if (mounted) {
        setState(() {
          _fonts = uniqueFonts.values.toList();
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
        _showMessage("无法读取字体列表".tl);
      }
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _errorMessage(Object error, {required bool saving}) {
    if (error is FormatException) {
      return switch (error.message) {
        'Unsupported font type' => "仅支持 TTF 和 OTF 字体".tl,
        'Invalid font size' => "字体文件大小无效".tl,
        'Invalid font file' || 'Invalid font candidate' => "字体文件无效".tl,
        'Font integrity check failed' => "字体文件已损坏".tl,
        _ => "字体导入失败，当前字体未改变".tl,
      };
    }
    return saving ? "字体保存失败，当前字体未改变".tl : "字体导入失败，当前字体未改变".tl;
  }

  Future<void> _select(String id) async {
    setState(() => _busy = true);
    try {
      await _manager.select(id);
      _showMessage(id.isEmpty ? "已恢复系统字体".tl : "字体已应用".tl);
    } catch (error) {
      _showMessage(_errorMessage(error, saving: true));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmPreview({
    required String name,
    required String family,
    required bool importing,
  }) async {
    final apply = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return Theme(
          data: theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: family),
            primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: family),
          ),
          child: AlertDialog(
            scrollable: true,
            title: Text(importing ? "导入并预览".tl : "字体预览".tl),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontFamily: family)),
                const SizedBox(height: 16),
                Text(
                  "字体预览 Aa 你好世界 0123456789\n阅读、搜索与设置页面".tl,
                  style:
                      theme.textTheme.bodyLarge?.copyWith(fontFamily: family),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text("取消".tl),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(importing ? "导入并应用".tl : "应用字体".tl),
              ),
            ],
          ),
        );
      },
    );
    return apply == true;
  }

  Future<void> _preview(InterfaceFontFile font) async {
    setState(() => _busy = true);
    try {
      final family = await _manager.loadFont(font.id);
      if (!mounted) return;
      setState(() => _busy = false);
      final apply = await _confirmPreview(
          name: font.name, family: family, importing: false);
      if (mounted && apply) {
        await _select(font.id);
      }
    } catch (error) {
      _showMessage(_errorMessage(error, saving: false));
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _importFont() async {
    var saving = false;
    setState(() => _busy = true);
    try {
      const group = XTypeGroup(
        label: 'Fonts',
        extensions: ['ttf', 'otf'],
      );
      final file = widget.filePicker == null
          ? await openFile(acceptedTypeGroups: const [group])
          : await widget.filePicker!();
      if (file == null || !mounted) return;
      final size = await file.length();
      if (size > interfaceFontMaxBytes) {
        throw const FormatException('Invalid font size');
      }
      final candidate =
          await _manager.prepareImport(file.name, await file.readAsBytes());
      if (!mounted) return;
      setState(() => _busy = false);
      final confirmed = await _confirmPreview(
          name: candidate.name,
          family: candidate.previewFamily,
          importing: true);
      if (!mounted || !confirmed) {
        return;
      }
      setState(() => _busy = true);
      saving = true;
      await _manager.installAndSelect(candidate);
      await _reloadFonts();
      _showMessage("字体已导入并应用".tl);
    } catch (error) {
      _showMessage(_errorMessage(error, saving: saving));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(InterfaceFontFile font) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text("删除字体".tl),
        content: Text("删除后无法从应用内恢复此字体文件。确定删除吗？".tl),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text("取消".tl),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text("删除".tl),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _manager.delete(font.id);
      await _reloadFonts();
      _showMessage("字体已删除".tl);
    } catch (_) {
      _showMessage("无法删除此字体".tl);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("界面字体".tl),
        actions: [
          IconButton(
            tooltip: "刷新".tl,
            onPressed: _busy || _loading
                ? null
                : () {
                    setState(() => _loading = true);
                    unawaited(_reloadFonts());
                  },
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: "导入字体".tl,
            onPressed: _busy ? null : _importFont,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_busy || _loading) const LinearProgressIndicator(),
          Expanded(
            child: AnimatedBuilder(
              animation: _manager,
              builder: (context, _) {
                final selectedId = _manager.selectedFontId;
                final unavailable = _manager.selectedFontId.isNotEmpty &&
                    _manager.activeFontFamily == null;
                return RadioGroup<String>(
                  groupValue: selectedId,
                  onChanged: (value) {
                    if (!_busy) unawaited(_select(value ?? ''));
                  },
                  child: ListView(children: [
                    if (unavailable)
                      ListTile(
                        leading: const Icon(Icons.warning_amber_outlined),
                        title: Text("所选字体不可用，当前使用系统字体".tl),
                        subtitle: Text("字体文件尚未导入或已损坏".tl),
                      ),
                    RadioListTile<String>(
                      value: '',
                      enabled: !_busy,
                      title: Text("系统字体".tl),
                    ),
                    if (_fonts.isNotEmpty) const Divider(),
                    for (final font in _fonts)
                      RadioListTile<String>(
                        value: font.id,
                        enabled: !_busy,
                        title: Text(font.name),
                        subtitle: Text(
                            '${font.extension.toUpperCase()} · ${_formatSize(font.sizeBytes)}'),
                        secondary: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: "预览字体".tl,
                              onPressed: _busy ? null : () => _preview(font),
                              icon: const Icon(Icons.visibility_outlined),
                            ),
                            IconButton(
                              tooltip: "删除字体".tl,
                              onPressed:
                                  _busy || font.id == _manager.selectedFontId
                                      ? null
                                      : () => _delete(font),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ),
                    if (!_loading && _fonts.isEmpty)
                      ListTile(
                        leading: const Icon(Icons.text_fields),
                        title: Text("暂无自定义字体".tl),
                      ),
                  ]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

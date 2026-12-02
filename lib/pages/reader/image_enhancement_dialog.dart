import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../foundation/image_enhancement_settings.dart';
import '../../foundation/image_enhancer.dart';
import '../../tools/translations.dart';

class ImageEnhancementDialog extends StatefulWidget {
  const ImageEnhancementDialog({
    super.key,
    required this.initial,
    required this.onSave,
    this.preview,
    this.enhancer,
  });

  final ImageEnhancementSettings initial;
  final Future<void> Function(ImageEnhancementSettings settings) onSave;
  final ImageInfo? preview;
  final ImageEnhancer? enhancer;

  @override
  State<ImageEnhancementDialog> createState() => _ImageEnhancementDialogState();
}

class _ImageEnhancementDialogState extends State<ImageEnhancementDialog> {
  late ImageEnhancementSettings draft = widget.initial;
  late final ImageEnhancer enhancer = widget.enhancer ?? ImageEnhancer();
  ui.Image? _rendered;
  int _generation = 0;
  bool _enhanced = true;
  bool _rendering = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_renderPreview());
  }

  Future<void> _renderPreview() async {
    final generation = ++_generation;
    final original = widget.preview;
    _rendered?.dispose();
    _rendered = null;
    _rendering = original != null && draft.hasEffect;
    if (!_rendering) return;
    final result = await enhancer.render(original!.image, draft,
        isCurrent: () => mounted && generation == _generation);
    if (!mounted || generation != _generation) {
      result?.dispose();
      return;
    }
    setState(() {
      _rendering = false;
      _rendered = result;
    });
  }

  void _change(ImageEnhancementSettings settings) {
    setState(() {
      draft = settings;
      _error = null;
      unawaited(_renderPreview());
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.onSave(draft);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => _error = '无法保存阅读设置'.tl);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _generation++;
    _rendered?.dispose();
    if (widget.enhancer == null) enhancer.dispose();
    super.dispose();
  }

  Widget _slider(String title, String key, int value,
          ImageEnhancementSettings Function(int value) next) =>
      ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title.tl),
          subtitle: Slider(
              key: ValueKey('enhancement-$key'),
              value: value.toDouble(),
              min: 0,
              max: 100,
              divisions: 100,
              label: '$value%',
              onChanged: _saving || !draft.enabled
                  ? null
                  : (value) => _change(next(value.round()))),
          trailing: SizedBox(width: 48, child: Text('$value%')));

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !_saving,
      child: AlertDialog(
          title: Row(children: [
            Expanded(child: Text('图片增强'.tl)),
            IconButton(
                tooltip: '恢复默认值'.tl,
                onPressed: _saving
                    ? null
                    : () => _change(const ImageEnhancementSettings()),
                icon: const Icon(Icons.restart_alt)),
          ]),
          content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                    height: 200,
                    width: double.infinity,
                    child: widget.preview == null
                        ? Center(child: Text('暂无预览'.tl))
                        : RawImage(
                            key: const ValueKey('enhancement-preview'),
                            image: _enhanced
                                ? (_rendered ?? widget.preview!.image)
                                : widget.preview!.image,
                            fit: BoxFit.contain)),
                if (_rendering) const LinearProgressIndicator(),
                if (widget.preview != null)
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SegmentedButton<bool>(
                          segments: [
                            ButtonSegment(
                                value: false,
                                icon: const Icon(Icons.image_outlined),
                                label: Text('原图'.tl)),
                            ButtonSegment(
                                value: true,
                                icon: const Icon(Icons.auto_fix_high),
                                label: Text('增强'.tl)),
                          ],
                          selected: {
                            _enhanced
                          },
                          onSelectionChanged: (values) =>
                              setState(() => _enhanced = values.single))),
                SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('图片增强'.tl),
                    value: draft.enabled,
                    onChanged: _saving
                        ? null
                        : (enabled) =>
                            _change(draft.copyWith(enabled: enabled))),
                _slider('锐化', 'sharpness', draft.sharpness,
                    (value) => draft.copyWith(sharpness: value)),
                _slider('清晰度', 'clarity', draft.clarity,
                    (value) => draft.copyWith(clarity: value)),
                _slider('对比度', 'contrast', draft.contrast,
                    (value) => draft.copyWith(contrast: value)),
                _slider('鲜艳度', 'vibrance', draft.vibrance,
                    (value) => draft.copyWith(vibrance: value)),
                if (_saving) const LinearProgressIndicator(),
                if (_error != null)
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ]))),
          actions: [
            TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: Text('取消'.tl)),
            FilledButton(
                onPressed: _saving ? null : _save, child: Text('保存'.tl)),
          ]));
}

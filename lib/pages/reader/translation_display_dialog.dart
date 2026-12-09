import 'package:flutter/material.dart';

import '../../foundation/page_translation/ocr_types.dart';
import '../../foundation/page_translation/page_renderer.dart';
import '../../foundation/page_translation/translation_display_settings.dart';
import '../../foundation/page_translation/translation_style.dart';
import '../../tools/translations.dart';

Future<void> showTranslationDisplaySettings(BuildContext context) => showDialog(
    context: context, builder: (_) => const TranslationDisplayDialog());

class TranslationDisplayDialog extends StatefulWidget {
  const TranslationDisplayDialog({super.key});

  @override
  State<TranslationDisplayDialog> createState() => _TranslationDisplayState();
}

class _TranslationDisplayState extends State<TranslationDisplayDialog> {
  var style = TranslationDisplaySettings.instance.style;
  bool saving = false;
  String? error;

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      await TranslationDisplaySettings.instance.save(style);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => error = '无法保存译文显示设置'.tl);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Row(children: [
          Expanded(child: Text('译文显示'.tl)),
          IconButton(
              tooltip: '恢复默认值'.tl,
              onPressed: saving
                  ? null
                  : () => setState(() => style = const TranslationStyle()),
              icon: const Icon(Icons.restart_alt)),
        ]),
        content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                  height: 160,
                  width: double.infinity,
                  child: CustomPaint(
                      key: const ValueKey('translation-preview'),
                      painter: TranslationStylePreview(style))),
              const SizedBox(height: 16),
              DropdownButtonFormField<TranslationRemoval>(
                  key: ValueKey('translation-removal-${style.removal.name}'),
                  initialValue: style.removal,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: '原文消除'.tl),
                  items: [
                    for (final value in TranslationRemoval.values)
                      DropdownMenuItem(
                          value: value,
                          child: Text(switch (value) {
                            TranslationRemoval.artwork => '保护画面'.tl,
                            TranslationRemoval.plate => '色块遮盖'.tl,
                            TranslationRemoval.local => '本地消除'.tl,
                          }))
                  ],
                  onChanged: saving
                      ? null
                      : (value) => setState(
                          () => style = style.copyWith(removal: value))),
              const SizedBox(height: 16),
              DropdownButtonFormField<TranslationFont>(
                  key: ValueKey('translation-font-${style.font.name}'),
                  initialValue: style.font,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: '译文字体'.tl),
                  items: [
                    for (final value in TranslationFont.values)
                      DropdownMenuItem(
                          value: value,
                          child: Text(switch (value) {
                            TranslationFont.system => '系统默认'.tl,
                            TranslationFont.sans => '无衬线'.tl,
                            TranslationFont.serif => '衬线'.tl,
                          }))
                  ],
                  onChanged: saving
                      ? null
                      : (value) =>
                          setState(() => style = style.copyWith(font: value))),
              const SizedBox(height: 16),
              Row(children: [
                Text('字号'.tl),
                Expanded(
                    child: Slider(
                        key: const ValueKey('translation-scale'),
                        value: style.scale,
                        min: 0.75,
                        max: 1.5,
                        divisions: 15,
                        label: '${(style.scale * 100).round()}%',
                        onChanged: saving
                            ? null
                            : (value) => setState(
                                () => style = style.copyWith(scale: value)))),
                SizedBox(
                    width: 48, child: Text('${(style.scale * 100).round()}%')),
              ]),
              DropdownButtonFormField<TranslationPlate>(
                  key: ValueKey('translation-plate-${style.plate.name}'),
                  initialValue: style.plate,
                  isExpanded: true,
                  decoration: InputDecoration(
                      labelText: style.removal == TranslationRemoval.artwork
                          ? '文字颜色'.tl
                          : style.removal == TranslationRemoval.local
                              ? '回退色块'.tl
                              : '原文遮盖'.tl),
                  items: [
                    for (final value in TranslationPlate.values)
                      DropdownMenuItem(
                          value: value,
                          child: Text(switch (value) {
                            TranslationPlate.sampled => '取原图背景色'.tl,
                            TranslationPlate.white => '白底黑字'.tl,
                            TranslationPlate.black => '黑底白字'.tl,
                          }))
                  ],
                  onChanged: saving ||
                          style.removal == TranslationRemoval.artwork
                      ? null
                      : (value) =>
                          setState(() => style = style.copyWith(plate: value))),
              SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('圆角色块'.tl),
                  value: style.rounded,
                  onChanged:
                      saving || style.removal == TranslationRemoval.artwork
                          ? null
                          : (value) => setState(
                              () => style = style.copyWith(rounded: value))),
              if (saving) const LinearProgressIndicator(),
              if (error != null)
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
            ]))),
        actions: [
          TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: Text('取消'.tl)),
          FilledButton(onPressed: saving ? null : _save, child: Text('保存'.tl)),
        ],
      );
}

class TranslationStylePreview extends CustomPainter {
  TranslationStylePreview(this.style);
  final TranslationStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xffeeeeee));
    final width = size.width.round();
    if (style.removal != TranslationRemoval.plate) {
      canvas.drawRect(Rect.fromLTWH(16, 24, size.width - 32, 112),
          Paint()..color = const Color(0xfffff4cc));
    }
    paintTranslatedBlocks(
        canvas,
        size,
        [
          TranslatedBlock(
              rect: PixelRect(16, 24, width - 16, 136),
              lineRects: [PixelRect(24, 40, width - 24, 72)],
              original: 'Hello. How are you?',
              translation: '你好，今天过得怎么样？',
              vertical: false,
              background: 0xfff4cc,
              foreground: 0x222222),
        ],
        style,
        erased:
            style.removal != TranslationRemoval.plate ? const {0} : const {});
  }

  @override
  bool shouldRepaint(TranslationStylePreview oldDelegate) =>
      oldDelegate.style != style;
}

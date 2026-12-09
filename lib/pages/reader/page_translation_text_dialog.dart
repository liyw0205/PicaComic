import 'package:flutter/material.dart';

import '../../foundation/page_translation/page_translation.dart';
import '../../tools/translations.dart';

Future<void> showPageTranslationText(
        BuildContext context, TranslationEntry entry) =>
    showDialog(
        context: context, builder: (_) => PageTranslationTextDialog(entry));

class PageTranslationTextDialog extends StatelessWidget {
  const PageTranslationTextDialog(this.entry, {super.key});
  final TranslationEntry entry;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('本页译文'.tl),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final block in entry.blocks) ...[
                SelectableText(block.original,
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 8),
                SelectableText(block.translation),
                const Divider(height: 24),
              ]
            ],
          )),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: Text('关闭'.tl))
        ],
      );
}

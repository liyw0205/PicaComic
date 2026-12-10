import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/translations.dart';

import 'select_download_eps.dart';

Future<void> showChapterReadEditor(
    BuildContext context, ChapterReadScope scope, List<String> chapters,
    {bool Function()? isCurrent}) {
  if (scope.length == 0 || scope.length != chapters.length) {
    return Future.value();
  }
  final names = List<String>.unmodifiable(chapters);
  return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
            insetPadding: const EdgeInsets.all(12),
            child: SizedBox(
              width: 640,
              height: math.min(640, MediaQuery.sizeOf(context).height - 48),
              child: ChapterReadEditor(scope, names, isCurrent: isCurrent),
            ),
          ));
}

class ChapterReadEditor extends StatefulWidget {
  const ChapterReadEditor(this.scope, this.chapters,
      {super.key, this.isCurrent});
  final ChapterReadScope scope;
  final List<String> chapters;
  final bool Function()? isCurrent;

  @override
  State<ChapterReadEditor> createState() => _ChapterReadEditorState();
}

class _ChapterReadEditorState extends State<ChapterReadEditor> {
  final store = LocalFavoritesManager();
  late final chapters = List<String>.unmodifiable(widget.chapters);
  bool read = true, saving = false;
  String? error;

  Future<void> save(List<int> indexes) async {
    if (saving) return;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await store.setChapterReadStates(widget.scope, indexes,
          read: read,
          isCurrent: () => mounted && widget.isCurrent?.call() != false);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = safeNetworkError(e);
        });
      }
      return;
    }
    if (!mounted) return;
    if (route.isCurrent) {
      navigator.pop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !saving,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(children: [
              Expanded(
                child: SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: true, label: Text('已读'.tl)),
                    ButtonSegment(value: false, label: Text('未读'.tl)),
                  ],
                  selected: {read},
                  onSelectionChanged: saving
                      ? null
                      : (values) => setState(() => read = values.single),
                ),
              ),
              IconButton(
                tooltip: '关闭'.tl,
                onPressed: saving ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              ),
            ]),
          ),
          SizedBox(
              height: 4,
              child: saving ? const LinearProgressIndicator() : null),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          Expanded(
              child: AbsorbPointer(
            absorbing: saving,
            child: SelectDownloadChapter(
                chapters, (indexes) => unawaited(save(indexes)), const [],
                title: '章节状态',
                allLabel: read ? '全部已读' : '全部未读',
                selectedLabel: read ? '标记已读' : '标记未读'),
          )),
        ]),
      );
}

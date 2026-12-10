import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/tools/translations.dart';

class SelectDownloadChapter extends StatefulWidget {
  const SelectDownloadChapter(this.eps, this.finishSelect, this.downloadedEps,
      {Key? key,
      this.title = '下载漫画',
      this.allLabel = '下载全部',
      this.selectedLabel = '下载选择',
      this.readEps,
      this.finishUnreadSelect})
      : super(key: key);
  final List<String> eps;
  final void Function(List<int>) finishSelect;
  final List<int> downloadedEps;
  final List<int>? readEps;
  final void Function(List<int>)? finishUnreadSelect;
  final String title, allLabel, selectedLabel;

  @override
  State<SelectDownloadChapter> createState() => _SelectDownloadChapterState();
}

class _SelectDownloadChapterState extends State<SelectDownloadChapter> {
  List<String> _chapters = const [];
  Set<int> _downloaded = const {};
  Set<int> _available = const {};
  final _selected = <int>{};
  bool _unreadSelection = false;

  bool get _hasUnread =>
      widget.readEps != null && widget.finishUnreadSelect != null;
  Set<int> get _unread =>
      _available.difference(widget.readEps?.toSet() ?? const <int>{});

  @override
  void initState() {
    super.initState();
    _updateChapters();
  }

  @override
  void didUpdateWidget(covariant SelectDownloadChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateChapters();
  }

  void _updateChapters() {
    // Snapshot the names so in-place edits cannot reuse positional selections.
    if (!listEquals(_chapters, widget.eps)) {
      _selected.clear();
      _unreadSelection = false;
    }
    _chapters = List.of(widget.eps);
    _downloaded = widget.downloadedEps.toSet();
    _available = {
      for (var i = 0; i < _chapters.length; i++)
        if (!_downloaded.contains(i)) i,
    };
    _selected.retainAll(_available);
    if (_unreadSelection) {
      if (_hasUnread) {
        _selected.retainAll(_unread);
      } else {
        _selected.clear();
        _unreadSelection = false;
      }
    }
  }

  void _submit(Set<int> indexes, {bool unread = false}) {
    final selection = indexes.intersection(_available).toList()..sort();
    if (selection.isEmpty) return;
    if (unread && _hasUnread) {
      widget.finishUnreadSelect!(selection);
    } else {
      widget.finishSelect(selection);
    }
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, bounds) {
        final tools = Row(children: [
          IconButton(
            tooltip: '全选'.tl,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            onPressed:
                _available.isEmpty || _selected.length == _available.length
                    ? null
                    : () => setState(() {
                          _unreadSelection = false;
                          _selected
                            ..clear()
                            ..addAll(_available);
                        }),
            icon: const Icon(Icons.select_all),
          ),
          IconButton(
            tooltip: '清空选择'.tl,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            onPressed: _selected.isEmpty
                ? null
                : () => setState(() {
                      _unreadSelection = false;
                      _selected.clear();
                    }),
            icon: const Icon(Icons.deselect),
          ),
          IconButton(
            tooltip: '反选'.tl,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            onPressed: _available.isEmpty
                ? null
                : () => setState(() {
                      _unreadSelection = false;
                      final inverse = _available.difference(_selected);
                      _selected
                        ..clear()
                        ..addAll(inverse);
                    }),
            icon: const Icon(Icons.swap_horiz),
          ),
          if (_hasUnread)
            IconButton(
              tooltip: '选择未读'.tl,
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
              onPressed: _unread.isEmpty
                  ? null
                  : () => setState(() {
                        _unreadSelection = true;
                        _selected
                          ..clear()
                          ..addAll(_unread);
                      }),
              icon: const Icon(Icons.markunread_outlined),
            ),
        ]);
        final actionStyle = FilledButton.styleFrom(
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8));
        final actions = Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(
                child: FilledButton.tonal(
                    style: actionStyle,
                    onPressed:
                        _available.isEmpty ? null : () => _submit(_available),
                    child:
                        Text(widget.allLabel.tl, textAlign: TextAlign.center))),
            const SizedBox(width: 16),
            Expanded(
                child: FilledButton.tonal(
                    style: actionStyle,
                    onPressed: _selected.isEmpty
                        ? null
                        : () => _submit(_selected, unread: _unreadSelection),
                    child: Text(widget.selectedLabel.tl,
                        textAlign: TextAlign.center))),
          ]),
        );
        final bottomHeight = MediaQuery.paddingOf(context).bottom + 4;
        final bottom = SizedBox(height: bottomHeight);
        var actionHeight = 48.0;
        final labelStyle = FilledButtonTheme.of(context)
                .style
                ?.textStyle
                ?.resolve(const <WidgetState>{}) ??
            Theme.of(context).textTheme.labelLarge;
        for (final label in [widget.allLabel, widget.selectedLabel]) {
          final painter = TextPainter(
            text: TextSpan(text: label.tl, style: labelStyle),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(
              maxWidth:
                  ((bounds.maxWidth - 48) / 2 - 8).clamp(1, double.infinity));
          if (painter.height + 16 > actionHeight) {
            actionHeight = painter.height + 16;
          }
          painter.dispose();
        }
        // Short sheets scroll controls too, keeping large labels and chapters usable.
        final scrollControls =
            actionHeight + 8 + 48 + bottomHeight + 48 > bounds.maxHeight;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: CustomScrollView(slivers: [
              SliverToBoxAdapter(
                  child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
                child:
                    Text(widget.title.tl, style: const TextStyle(fontSize: 22)),
              )),
              if (scrollControls) SliverToBoxAdapter(child: tools),
              SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 300, childAspectRatio: 4),
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.all(4),
                  child: InkWell(
                    borderRadius: const BorderRadius.all(Radius.circular(16)),
                    onTap: _downloaded.contains(i)
                        ? null
                        : () => setState(() {
                              _unreadSelection = false;
                              if (!_selected.remove(i)) _selected.add(i);
                            }),
                    child: AnimatedContainer(
                      decoration: BoxDecoration(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                        color:
                            (_selected.contains(i) || _downloaded.contains(i))
                                ? Theme.of(context).colorScheme.primaryContainer
                                : Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                      ),
                      duration: const Duration(milliseconds: 200),
                      child: Row(children: [
                        const SizedBox(width: 16),
                        Expanded(
                            child: Text(_chapters[i],
                                overflow: TextOverflow.ellipsis)),
                        if (_selected.contains(i)) const Icon(Icons.done),
                        if (_downloaded.contains(i))
                          const Icon(Icons.download_done),
                        const SizedBox(width: 16),
                      ]),
                    ),
                  ),
                ),
                itemCount: _chapters.length,
              ),
              if (scrollControls) ...[
                SliverToBoxAdapter(child: actions),
                SliverToBoxAdapter(child: bottom),
              ],
            ])),
            if (!scrollControls) ...[tools, actions, bottom],
          ]),
        );
      });
}

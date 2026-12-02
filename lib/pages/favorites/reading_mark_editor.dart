import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/translations.dart';

Future<void> showReadingMarkEditor(
    BuildContext context, Iterable<WorkKey> keys) {
  final works = keys.toSet();
  if (works.isEmpty) return Future.value();
  return showDialog<void>(context: context, builder: (_) => _Editor(works));
}

class _Editor extends StatefulWidget {
  const _Editor(this.works);
  final Set<WorkKey> works;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final store = LocalFavoritesManager();
  late final initial = widget.works.map(store.readingMark).toList();
  late ReadingState? state =
      initial.every((m) => m.state == initial.first.state)
          ? initial.first.state
          : null;
  final input = TextEditingController();
  late final labels = store.readingLabels.toSet();
  final added = <String>{};
  final removed = <String>{};
  bool saving = false;
  bool stateEdited = false;
  String? error;

  bool? selected(String label) {
    if (added.contains(label)) return true;
    if (removed.contains(label)) return false;
    final count = initial.where((m) => m.labels.contains(label)).length;
    if (count == 0) return false;
    return count == initial.length ? true : null;
  }

  void addLabel() {
    final value = input.text.trim();
    if (value.isEmpty) return;
    setState(() {
      labels.add(value);
      added.add(value);
      removed.remove(value);
      input.clear();
    });
  }

  Future<void> save() async {
    if (saving) return;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    addLabel();
    setState(() => saving = true);
    try {
      await store.editReadingMarks(widget.works,
          state: stateEdited ? state : null, addLabels: added, removeLabels: removed);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = safeNetworkError(e);
          saving = false;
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
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
        canPop: !saving,
        child: AlertDialog(
          title: Text('阅读标记'.tl),
          content: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Wrap(spacing: 6, children: [
                  for (final s in ReadingState.values)
                    ChoiceChip(
                        label: Text(s.label.tl),
                        selected: state == s,
                        onSelected:
                            saving ? null : (_) => setState(() {
                              stateEdited = true;
                              state = s;
                            })),
                ]),
                TextField(
                    controller: input,
                    enabled: !saving,
                    decoration: InputDecoration(
                        labelText: '自定义标签'.tl,
                        suffixIcon: IconButton(
                            icon: const Icon(Icons.add),
                            tooltip: '添加'.tl,
                            onPressed: saving ? null : addLabel)),
                    onSubmitted: (_) => addLabel()),
                for (final label in labels)
                  CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(label),
                      tristate: true,
                      value: selected(label),
                      onChanged: saving
                          ? null
                          : (_) => setState(() {
                                if (selected(label) == true) {
                                  added.remove(label);
                                  removed.add(label);
                                } else {
                                  added.add(label);
                                  removed.remove(label);
                                }
                              })),
                if (error != null) Text(error!),
              ])),
          actions: [
            TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: Text('取消'.tl)),
            FilledButton(onPressed: saving ? null : save, child: Text('保存'.tl)),
          ],
        ));
  }
}

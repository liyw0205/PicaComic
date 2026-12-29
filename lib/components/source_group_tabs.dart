import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/tools/translations.dart';

/// A single entry in the explore/category source switcher.
class SourceGroupItem {
  const SourceGroupItem({
    required this.key,
    required this.title,
    required this.isVideo,
  });

  /// Stable page key: explore page title or category source key.
  final String key;

  final String title;
  final bool isVideo;
}

/// Whether [sourceKey] belongs to a video source.
bool isVideoSourceKey(String sourceKey) => videoSourceKeys.contains(sourceKey);

/// Opens the source settings page so the user can enable sources.
Future<void> openSourceEnableSettings(BuildContext context) async {
  await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      builder: (_) => const SettingsPage(initialPage: 1)));
}

/// External handle for shortcuts that select a specific page key.
class SourceGroupSwitcherController {
  SourceGroupSwitcherState? _state;

  void selectPageKey(String? key) => _state?.selectPageKey(key);

  String? get currentKey => _state?._selectedKey;
}

/// Two-row (comic / video) source switcher. Each row scrolls horizontally on
/// its own; swiping the body moves within the active group; visited pages in
/// each group are kept alive so switching back never reloads or flashes.
class SourceGroupSwitcher extends StatefulWidget {
  const SourceGroupSwitcher({
    required this.items,
    required this.initialPageKey,
    required this.bodyBuilder,
    this.switcherController,
    this.onSelectedKeyChanged,
    this.labelBuilder,
    this.emptyMessage = '暂未启用本子或视频源',
    super.key,
  });

  final List<SourceGroupItem> items;
  final String? initialPageKey;
  final Widget Function(BuildContext context, SourceGroupItem item) bodyBuilder;
  final SourceGroupSwitcherController? switcherController;
  final void Function(String? key)? onSelectedKeyChanged;
  final Widget Function(
      BuildContext context, SourceGroupItem item, bool selected)? labelBuilder;
  final String emptyMessage;

  @override
  State<SourceGroupSwitcher> createState() => SourceGroupSwitcherState();
}

class SourceGroupSwitcherState extends State<SourceGroupSwitcher> {
  late List<SourceGroupItem> _comicItems;
  late List<SourceGroupItem> _videoItems;

  late final PageController _comicPageController;
  late final PageController _videoPageController;
  late final ScrollController _comicRowScroll;
  late final ScrollController _videoRowScroll;
  final Set<String> _visitedKeys = {};
  String? _selectedKey;

  bool get _isVideoSelected {
    final key = _selectedKey;
    if (key == null) return _comicItems.isEmpty && _videoItems.isNotEmpty;
    return _videoItems.any((e) => e.key == key);
  }

  int get _selectedGroupIndex => _isVideoSelected ? 1 : 0;

  List<SourceGroupItem> _groupFor(int groupIndex) =>
      groupIndex == 0 ? _comicItems : _videoItems;

  PageController _pageControllerFor(int groupIndex) =>
      groupIndex == 0 ? _comicPageController : _videoPageController;

  @override
  void initState() {
    super.initState();
    widget.switcherController?._state = this;
    _comicItems = _comicFrom(widget.items);
    _videoItems = _videoFrom(widget.items);
    _selectedKey = _resolveInitialKey(widget.initialPageKey);
    _comicRowScroll = ScrollController();
    _videoRowScroll = ScrollController();
    _comicPageController =
        PageController(initialPage: _indexIn(_comicItems, _selectedKey));
    _videoPageController =
        PageController(initialPage: _indexIn(_videoItems, _selectedKey));
    if (_selectedKey != null) _visitedKeys.add(_selectedKey!);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onSelectedKeyChanged?.call(_selectedKey);
    });
  }

  static List<SourceGroupItem> _comicFrom(List<SourceGroupItem> items) =>
      items.where((e) => !e.isVideo).toList(growable: false);

  static List<SourceGroupItem> _videoFrom(List<SourceGroupItem> items) =>
      items.where((e) => e.isVideo).toList(growable: false);

  String? _resolveInitialKey(String? requested) {
    if (requested != null && widget.items.any((e) => e.key == requested)) {
      return requested;
    }
    if (_comicItems.isNotEmpty) return _comicItems.first.key;
    if (_videoItems.isNotEmpty) return _videoItems.first.key;
    return null;
  }

  static int _indexIn(List<SourceGroupItem> group, String? key) {
    final index = group.indexWhere((e) => e.key == key);
    return index < 0 ? 0 : index;
  }

  void _notifySelected() {
    final key = _selectedKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectedKey == key) {
        widget.onSelectedKeyChanged?.call(key);
      }
    });
  }

  void selectPageKey(String? key, {bool animate = true}) {
    if (key == null || !mounted) return;
    final match = widget.items.where((e) => e.key == key).firstOrNull;
    if (match == null) return;
    final targetGroupIndex = match.isVideo ? 1 : 0;
    final targetGroup = _groupFor(targetGroupIndex);
    final targetIndex = _indexIn(targetGroup, key);
    final groupChanged = targetGroupIndex != _selectedGroupIndex;
    _visitedKeys.add(key);
    setState(() {
      _selectedKey = key;
    });
    _notifySelected();
    _ensureSelectedChipVisible();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _pageControllerFor(targetGroupIndex);
      if (!controller.hasClients) return;
      final currentPage = controller.position.hasContentDimensions
          ? (controller.page?.round() ?? targetIndex)
          : targetIndex;
      if (currentPage == targetIndex) return;
      if (!animate || groupChanged) {
        controller.jumpToPage(targetIndex);
      } else {
        controller.animateToPage(targetIndex,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic);
      }
    });
  }

  @override
  void didUpdateWidget(covariant SourceGroupSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.switcherController != widget.switcherController) {
      oldWidget.switcherController?._state = null;
      widget.switcherController?._state = this;
    }
    if (oldWidget.initialPageKey != widget.initialPageKey &&
        widget.initialPageKey != null &&
        widget.items.any((e) => e.key == widget.initialPageKey)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) selectPageKey(widget.initialPageKey);
      });
    }

    final nextComic = _comicFrom(widget.items);
    final nextVideo = _videoFrom(widget.items);
    if (_sameKeys(_comicItems, nextComic) &&
        _sameKeys(_videoItems, nextVideo)) {
      return;
    }

    final previousComicIndex = _comicPageController.hasClients
        ? (_comicPageController.page?.round() ?? 0)
        : 0;
    final previousVideoIndex = _videoPageController.hasClients
        ? (_videoPageController.page?.round() ?? 0)
        : 0;
    final oldComicLength = _comicItems.length;
    final oldVideoLength = _videoItems.length;

    _comicItems = nextComic;
    _videoItems = nextVideo;
    final allKeys = widget.items.map((e) => e.key).toSet();
    _visitedKeys.retainAll(allKeys);

    String? nextSelected = _selectedKey;
    if (nextSelected == null || !allKeys.contains(nextSelected)) {
      nextSelected = _resolveInitialKey(null);
    }
    final groupIndex =
        nextSelected != null && nextVideo.any((e) => e.key == nextSelected)
            ? 1
            : nextComic.isNotEmpty
                ? 0
                : 1;
    final group = _groupFor(groupIndex);
    final nextIndex = _indexIn(group, nextSelected);
    if (nextSelected != null) _visitedKeys.add(nextSelected);

    final selectionChanged = nextSelected != _selectedKey;
    setState(() {
      _selectedKey = nextSelected;
    });
    if (selectionChanged) _notifySelected();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final entry in [
        (0, previousComicIndex, oldComicLength, nextComic.length),
        (1, previousVideoIndex, oldVideoLength, nextVideo.length),
      ]) {
        final controller = _pageControllerFor(entry.$1);
        if (!controller.hasClients || entry.$4 == 0) continue;
        final target = entry.$1 == groupIndex
            ? nextIndex
            : entry.$2.clamp(0, entry.$4 - 1);
        if (entry.$3 != entry.$4 || entry.$1 == groupIndex) {
          controller.jumpToPage(target);
        }
      }
    });
  }

  static bool _sameKeys(List<SourceGroupItem> a, List<SourceGroupItem> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key || a[i].title != b[i].title) return false;
    }
    return true;
  }

  @override
  void dispose() {
    if (widget.switcherController?._state == this) {
      widget.switcherController?._state = null;
    }
    _comicRowScroll.dispose();
    _videoRowScroll.dispose();
    _comicPageController.dispose();
    _videoPageController.dispose();
    super.dispose();
  }

  void _ensureSelectedChipVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedKey == null) return;
      final context = _chipKeys[_selectedKey]?.currentContext;
      if (context != null && context.mounted) {
        Scrollable.ensureVisible(context,
            alignment: 0.35,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic);
      }
    });
  }

  final Map<String, GlobalKey> _chipKeys = {};

  Widget _buildRow(List<SourceGroupItem> group, ColorScheme colors) {
    return SizedBox(
      height: 46,
      width: double.infinity,
      child: ListView.builder(
        key: PageStorageKey(
            'source-row-${group.firstOrNull?.key ?? 'empty'}-${group.length}'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        itemCount: group.length,
        itemBuilder: (context, index) {
          final item = group[index];
          final selected = item.key == _selectedKey;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: KeyedSubtree(
              key: _chipKeys.putIfAbsent(item.key, GlobalKey.new),
              child: Material(
                key: ValueKey('src-tab-${item.key}'),
                color: selected
                    ? colors.primaryContainer
                    : colors.surfaceContainerHighest.withOpacity(0.45),
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => selectPageKey(item.key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Center(
                      child:
                          widget.labelBuilder?.call(context, item, selected) ??
                              Text(
                                item.title.tl,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: selected
                                      ? colors.onPrimaryContainer
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildGroupPager(List<SourceGroupItem> group, int groupIndex) {
    if (group.isEmpty) return const SizedBox.shrink();
    final active = groupIndex == _selectedGroupIndex;
    return PageView.builder(
      key: PageStorageKey('source-group-pager-$groupIndex'),
      controller: _pageControllerFor(groupIndex),
      itemCount: group.length,
      onPageChanged: (index) {
        if (!active) return;
        final item = group[index];
        if (_selectedKey == item.key) return;
        setState(() {
          _selectedKey = item.key;
          _visitedKeys.add(item.key);
        });
        _notifySelected();
        _ensureSelectedChipVisible();
      },
      itemBuilder: (context, index) {
        final item = group[index];
        final visited = _visitedKeys.contains(item.key);
        // Inactive groups only keep their already-visited pages mounted; they
        // never build unvisited pages or fire background source requests.
        if (!active && !visited) return const SizedBox.shrink();
        _visitedKeys.add(item.key);
        return _KeepAliveWrapper(
          key: ValueKey(item.key),
          child: widget.bodyBuilder(context, item),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasComic = _comicItems.isNotEmpty;
    final hasVideo = _videoItems.isNotEmpty;
    if (!hasComic && !hasVideo) {
      return Material(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.source_outlined, size: 44, color: colors.outline),
              const SizedBox(height: 12),
              Text(widget.emptyMessage.tl),
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const Key('enable-sources-button'),
                onPressed: () => unawaited(openSourceEnableSettings(context)),
                icon: const Icon(Icons.settings_outlined),
                label: Text('去启用'.tl),
              ),
            ],
          ),
        ),
      );
    }

    return Material(
      child: Column(
        children: [
          if (hasComic) _buildRow(_comicItems, colors),
          if (hasComic && hasVideo)
            Divider(height: 1, thickness: 0.6, color: colors.outlineVariant),
          if (hasVideo) _buildRow(_videoItems, colors),
          Divider(height: 1, thickness: 0.6, color: colors.outlineVariant),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: IndexedStack(
                index: _selectedGroupIndex,
                children: [
                  _buildGroupPager(_comicItems, 0),
                  _buildGroupPager(_videoItems, 1),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KeepAliveWrapper extends StatefulWidget {
  const _KeepAliveWrapper({required this.child, super.key});

  final Widget child;

  @override
  State<_KeepAliveWrapper> createState() => _KeepAliveWrapperState();
}

class _KeepAliveWrapperState extends State<_KeepAliveWrapper>
    with AutomaticKeepAliveClientMixin<_KeepAliveWrapper> {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

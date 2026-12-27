part of 'components.dart';

class VideoSourceHeader extends StatelessWidget {
  const VideoSourceHeader(
      {required this.title,
      this.actions = const [],
      this.navigation,
      this.controls,
      this.showTitle = true,
      super.key});

  final String title;
  final List<Widget> actions;
  final Widget? navigation;
  final Widget? controls;
  final bool showTitle;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showTitle ||
                actions.isNotEmpty ||
                ModalRoute.of(context)?.canPop == true)
              LayoutBuilder(
                builder: (context, constraints) => Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (showTitle || ModalRoute.of(context)?.canPop == true)
                      ConstrainedBox(
                        constraints:
                            BoxConstraints(maxWidth: constraints.maxWidth),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (ModalRoute.of(context)?.canPop == true)
                            const BackButton(),
                          if (showTitle)
                            Flexible(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                child: Text(title,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        Theme.of(context).textTheme.titleLarge),
                              ),
                            ),
                        ]),
                      ),
                    ...actions,
                  ],
                ),
              ),
            if (navigation != null) ...[
              const SizedBox(height: 4),
              navigation!,
            ],
            if (controls != null) ...[
              const SizedBox(height: 4),
              controls!,
            ],
          ],
        ),
      );
}

class VideoSourceFilterWrap extends StatelessWidget {
  const VideoSourceFilterWrap({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          const columns = 3;
          final itemWidth = (width - (columns - 1) * 8) / columns;
          return Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final child in children)
                SizedBox(width: itemWidth, child: child),
            ],
          );
        },
      );
}

class VideoSourceFilterButton<T> extends StatelessWidget {
  const VideoSourceFilterButton(
      {required this.label,
      required this.icon,
      required this.value,
      required this.options,
      required this.onSelected,
      super.key});

  final String label;
  final IconData icon;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.labelSmall;
    return VideoSourceGridMenu<T>(
      label: label,
      options: options,
      selected: value,
      onSelected: onSelected,
      buttonBuilder: (context, onPressed, isOpen) => Semantics(
        button: true,
        label: label,
        value: options[value] ?? label,
        child: Material(
          color: isOpen
              ? colors.primaryContainer.withOpacity(0.6)
              : colors.surfaceContainerHighest.withOpacity(0.4),
          borderRadius: BorderRadius.circular(6),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Container(
              constraints: const BoxConstraints(minHeight: 34, maxHeight: 34),
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 15, color: colors.primary),
                const SizedBox(width: 5),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 116),
                    child: Text(options[value] ?? label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: colors.onSurface,
                        )),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(isOpen ? Icons.expand_less : Icons.expand_more,
                    size: 16, color: colors.onSurfaceVariant),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class VideoSourceLabeledMenu<T> extends StatelessWidget {
  const VideoSourceLabeledMenu({
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.icon,
    this.label,
    super.key,
  });

  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final IconData icon;
  final String? label;

  @override
  Widget build(BuildContext context) => VideoSourceFilterButton<T>(
        label: label ?? options[selected] ?? '',
        icon: icon,
        value: selected,
        options: options,
        onSelected: onSelected,
      );
}

class VideoSourceExpandMenu<T> extends StatelessWidget {
  const VideoSourceExpandMenu(
      {required this.label,
      required this.options,
      required this.onSelected,
      this.selected,
      super.key});

  final String label;
  final Map<T, String> options;
  final ValueChanged<T> onSelected;
  final T? selected;

  @override
  Widget build(BuildContext context) => VideoSourceGridMenu<T>(
        label: label,
        options: options,
        selected: selected,
        onSelected: onSelected,
        buttonBuilder: (context, onPressed, isOpen) => IconButton(
          tooltip: label,
          onPressed: onPressed,
          icon: Icon(isOpen ? Icons.expand_less : Icons.expand_more),
        ),
      );
}

class VideoSourceGridMenu<T> extends StatefulWidget {
  const VideoSourceGridMenu(
      {required this.label,
      required this.options,
      required this.onSelected,
      required this.buttonBuilder,
      this.selected,
      super.key});

  final String label;
  final Map<T, String> options;
  final ValueChanged<T> onSelected;
  final Widget Function(BuildContext, VoidCallback, bool) buttonBuilder;
  final T? selected;

  @override
  State<VideoSourceGridMenu<T>> createState() => _VideoSourceGridMenuState<T>();
}

class _VideoSourceGridMenuState<T> extends State<VideoSourceGridMenu<T>> {
  final _controller = OverlayPortalController();

  void _toggle() => setState(() {
        if (_controller.isShowing) {
          _controller.hide();
        } else {
          _controller.show();
        }
      });

  void _select(T value) {
    setState(_controller.hide);
    widget.onSelected(value);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_controller.isShowing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _controller.isShowing) setState(_controller.hide);
        },
        child: OverlayPortal.overlayChildLayoutBuilder(
          controller: _controller,
          overlayChildBuilder: (context, info) {
            const gap = 8.0;
            const cellHeight = 44.0;
            final overlaySize = info.overlaySize;
            final width =
                math.max(0.0, math.min(360.0, overlaySize.width - 16));
            final anchor = MatrixUtils.transformRect(
                info.childPaintTransform, Offset.zero & info.childSize);
            final rowCount = (widget.options.length / 3).ceil();
            final desiredHeight =
                math.min(overlaySize.height - 16, rowCount * cellHeight + 16);
            final below =
                math.max(0.0, overlaySize.height - anchor.bottom - gap);
            final above = math.max(0.0, anchor.top - gap);
            final showAbove = below < desiredHeight && above > below;
            final availableHeight = showAbove ? above : below;
            final height = math.min(desiredHeight, availableHeight);
            final top =
                showAbove ? anchor.top - gap - height : anchor.bottom + gap;
            final left = anchor.left
                .clamp(8.0, math.max(8.0, overlaySize.width - width - 8.0))
                .toDouble();

            return Stack(children: [
              Positioned.fill(
                child: ModalBarrier(
                  onDismiss: _toggle,
                  semanticsLabel: MaterialLocalizations.of(context)
                      .modalBarrierDismissLabel,
                ),
              ),
              Positioned(
                left: left,
                top: top,
                child: Material(
                  color: Theme.of(context).colorScheme.surface,
                  elevation: 6,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                        color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: GridView.builder(
                      padding: const EdgeInsets.all(8),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        mainAxisExtent: cellHeight,
                        crossAxisSpacing: 4,
                        mainAxisSpacing: 4,
                      ),
                      itemCount: widget.options.length,
                      itemBuilder: (context, index) {
                        final entry = widget.options.entries.elementAt(index);
                        final isSelected = entry.key == widget.selected;
                        final colors = Theme.of(context).colorScheme;
                        return Semantics(
                          button: true,
                          selected: isSelected,
                          label: entry.value,
                          child: Material(
                            color: isSelected
                                ? colors.secondaryContainer
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(4),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: () => _select(entry.key),
                              child: Center(
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 4),
                                  child: Text(entry.value,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            color: isSelected
                                                ? colors.onSecondaryContainer
                                                : colors.onSurface,
                                            fontWeight: isSelected
                                                ? FontWeight.w600
                                                : null,
                                          )),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ]);
          },
          child: Builder(
            builder: (context) =>
                widget.buttonBuilder(context, _toggle, _controller.isShowing),
          ),
        ),
      );
}

class VideoSourceFiltersMenu extends StatefulWidget {
  const VideoSourceFiltersMenu(
      {required this.label, required this.children, super.key});

  final String label;
  final List<Widget> children;

  @override
  State<VideoSourceFiltersMenu> createState() => _VideoSourceFiltersMenuState();
}

class _VideoSourceFiltersMenuState extends State<VideoSourceFiltersMenu> {
  final _controller = OverlayPortalController();

  void _hide() => setState(_controller.hide);

  @override
  Widget build(BuildContext context) {
    // A single filter has its own overlay. Rendering the filter button directly
    // removes the extra "open menu, then open the real picker" step.
    if (widget.children.length == 1) return widget.children.single;
    return PopScope(
      canPop: !_controller.isShowing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _controller.isShowing) _hide();
      },
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _controller,
        overlayChildBuilder: (context, info) {
          final width =
              math.max(0.0, math.min(info.overlaySize.width - 32, 320.0));
          final anchor = MatrixUtils.transformRect(
              info.childPaintTransform, Offset.zero & info.childSize);
          final left = (anchor.right - width)
              .clamp(8.0, info.overlaySize.width - width - 8.0);
          final top = anchor.bottom + 8;
          return Stack(children: [
            Positioned.fill(
              child: ModalBarrier(
                onDismiss: _hide,
                semanticsLabel:
                    MaterialLocalizations.of(context).modalBarrierDismissLabel,
              ),
            ),
            Positioned(
              left: left,
              top: top,
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                elevation: 6,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: width,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                        maxHeight: math.min(200.0,
                            math.max(0.0, info.overlaySize.height - top - 8))),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: SingleChildScrollView(
                        child: VideoSourceFilterWrap(children: widget.children),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ]);
        },
        child: IconButton(
          tooltip: widget.label,
          onPressed: () => setState(() =>
              _controller.isShowing ? _controller.hide() : _controller.show()),
          icon: const Icon(Icons.filter_alt_outlined),
        ),
      ),
    );
  }
}

/// Compact, horizontally scrollable text tabs for in-source sections such as
/// 最近更新 / 热门 / 新片. Selecting an item updates the source page in place.
class SourceSectionChips<T> extends StatelessWidget {
  const SourceSectionChips({
    required this.options,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in options.entries)
            Builder(builder: (context) {
              final isSelected = entry.key == selected;
              return Semantics(
                button: true,
                selected: isSelected,
                label: entry.value,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    if (!isSelected) onSelected(entry.key);
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          entry.value,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight:
                                isSelected ? FontWeight.w600 : FontWeight.w400,
                            color: isSelected
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 4),
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: isSelected ? 20 : 0,
                          height: 3,
                          decoration: BoxDecoration(
                            color: colors.primary,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class WrappingSourceTabs<T> extends StatelessWidget {
  const WrappingSourceTabs(
      {required this.labels,
      required this.selected,
      required this.onSelected,
      super.key});

  final Map<T, String> labels;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) => Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final entry in labels.entries)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                child: ChoiceChip(
                  label: Text(entry.value,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis),
                  selected: entry.key == selected,
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6)),
                  onSelected: (_) {
                    if (entry.key != selected) onSelected(entry.key);
                  },
                ),
              ),
          ],
        ),
      );
}

/// One-row in-source section selector: leading items use plain text with an
/// underline on the selected one (matching Jable's tabs), while overflow
/// options fold into a trailing icon button that opens the grid popup.
/// Optional [trailing] widgets (e.g. sort button) share this single row.
class SourceQuickSelectBar<T> extends StatelessWidget {
  const SourceQuickSelectBar({
    required this.options,
    required this.selected,
    required this.onSelected,
    this.maxInline = 3,
    this.icon = Icons.expand_more,
    this.menuKey,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    super.key,
  });

  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final int maxInline;
  final IconData icon;
  final Key? menuKey;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  List<MapEntry<T, String>> get _inlineEntries {
    final entries = options.entries.toList();
    final head = entries.take(maxInline).toList();
    final selectedEntry = entries.where((e) => e.key == selected).firstOrNull;
    if (selectedEntry != null && !head.any((e) => e.key == selected)) {
      // Show the selected non-head option in the last inline slot so users
      // always see what they picked.
      if (head.length >= maxInline && maxInline > 0) {
        head[maxInline - 1] = selectedEntry;
      } else {
        head.add(selectedEntry);
      }
    }
    return head;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final inline = _inlineEntries;
    final inlineKeys = {for (final e in inline) e.key};
    final overflowOptions = Map.fromEntries(
        options.entries.where((e) => !inlineKeys.contains(e.key)));
    final hasOverflow = overflowOptions.isNotEmpty;
    final selectedInOverflow = overflowOptions.containsKey(selected);

    return Padding(
      padding: padding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 42),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final entry in inline)
                      Semantics(
                        button: true,
                        selected: entry.key == selected,
                        label: entry.value,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () {
                            if (entry.key != selected) onSelected(entry.key);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 6),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  entry.value,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: entry.key == selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: entry.key == selected
                                        ? colors.primary
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  width: entry.key == selected ? 18 : 0,
                                  height: 2.5,
                                  decoration: BoxDecoration(
                                    color: colors.primary,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            // The overflow trigger stays pinned on the right and never
            // scrolls off-screen even when inline labels are wide.
            if (hasOverflow)
              VideoSourceGridMenu<T>(
                key: menuKey,
                label: '全部选项',
                options: overflowOptions,
                selected: selected,
                onSelected: onSelected,
                buttonBuilder: (context, onPressed, isOpen) => IconButton(
                  key: const Key('source-quick-more'),
                  tooltip: '更多',
                  onPressed: onPressed,
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(32, 32),
                    fixedSize: const Size(32, 32),
                    foregroundColor: selectedInOverflow || isOpen
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                  icon: Icon(isOpen ? Icons.expand_less : icon, size: 20),
                ),
              ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

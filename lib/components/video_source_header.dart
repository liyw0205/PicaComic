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
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              border: Border.all(color: colors.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 16, color: colors.onSurfaceVariant),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Text(options[value] ?? label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle),
              ),
              Icon(isOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                  size: 18, color: colors.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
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

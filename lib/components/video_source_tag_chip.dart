part of components;

/// The shared tag chip used by comic and video source category pages.
///
/// Both `CategoryPage.buildTag` and the video source category grids render
/// this one widget, so every source displays tags with the same look. The
/// surrounding grid layout stays up to each page.
class VideoSourceTagChip extends StatelessWidget {
  const VideoSourceTagChip({
    required this.label,
    required this.onTap,
    this.tooltip,
    super.key,
  });

  final String label;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final child = Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: InkWell(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        onTap: onTap,
        child: Builder(
          builder: (context) => Material(
            elevation: 1,
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            color: context.colorScheme.surfaceContainerLow,
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? child : Tooltip(message: tooltip!, child: child);
  }
}

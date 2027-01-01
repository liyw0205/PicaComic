part of components;

/// Decode to the frame width and crop to fill with [BoxFit.cover] without
/// stretching the cover's natural aspect ratio.
/// Target decode width for video covers at [slotWidth] logical pixels, rounded
/// up to 64px steps so nearby grid slots share decoded images in imageCache.
/// Highest device pixel ratio used when decoding list covers.
///
/// Phone grids are about 170 logical pixels wide, so a 3x panel decoded every
/// card at ~512px. At these sizes 2x is visually the same image while decoded
/// pixels drop by more than half, which is what stops the image cache from
/// thrashing (and frames from dropping) during fast scrolling.
const double kVideoCoverMaxDecodeRatio = 2;

int? videoCoverDecodeWidth(double slotWidth, double devicePixelRatio) {
  final ratio = (devicePixelRatio.isFinite && devicePixelRatio > 0)
      ? (devicePixelRatio > kVideoCoverMaxDecodeRatio
          ? kVideoCoverMaxDecodeRatio
          : devicePixelRatio)
      : 1.0;
  final raw = thumbnailCacheDimension(null, slotWidth, ratio);
  return raw == null ? null : ((raw + 63) ~/ 64) * 64;
}

class VideoCover extends StatelessWidget {
  const VideoCover({
    super.key,
    required this.image,
    this.shrinkToFit = true,
  });

  final ImageProvider<Object> image;
  final bool shrinkToFit;

  @override
  Widget build(BuildContext context) {
    Widget render(ImageProvider<Object> provider) => Image(
          image: provider,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) => Center(
            child: Icon(Icons.movie_outlined,
                color: Theme.of(context).colorScheme.outline),
          ),
        );
    // Always decode at the display slot width. Decoding full-resolution covers
    // (e.g. 1920x1080 = ~8MB each) thrashes the bounded imageCache during
    // scrolling, causing covers to reload and frames to drop.
    // [shrinkToFit] is kept for API compatibility; BoxFit.cover above still
    // handles cropping to fill the frame.
    return LayoutBuilder(builder: (context, constraints) {
      final maxW = constraints.maxWidth.isFinite && constraints.maxWidth > 0
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width;
      final width =
          videoCoverDecodeWidth(maxW, MediaQuery.devicePixelRatioOf(context));
      if (width == null) return render(image);
      // ResizeImage now actually reaches the codec (BaseImageProvider forwards
      // getTargetSize), so covers decode at the slot width instead of the full
      // original resolution and the bounded imageCache holds far more covers.
      return render(
          ResizeImage(image, width: width, policy: ResizeImagePolicy.fit));
    });
  }
}

/// Rounded 16:9 landscape video card with a surfaced footer so there is never
/// a bare white gap below or beside the cover.
class VideoLandscapeCard extends StatelessWidget {
  const VideoLandscapeCard({
    super.key,
    required this.title,
    required this.coverUrl,
    this.headers,
    this.sourceKey,
    this.subtitle = '',
    this.badge,
    this.badgeOnCover,
    this.durationLabel,
    this.downloaded = false,
    this.selected = false,
    this.coverChild,
    required this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
  });

  final String title;
  final String coverUrl;
  final Map<String, String>? headers;
  final String? sourceKey;
  final String subtitle;
  final String? badge;
  final String? badgeOnCover;
  final String? durationLabel;
  final bool downloaded;
  final bool selected;
  final Widget? coverChild;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasCover = coverUrl.trim().isNotEmpty;
    final Widget cover;
    if (coverChild != null) {
      cover = coverChild!;
    } else if (hasCover) {
      cover = VideoCover(
          image: CachedImageProvider(coverUrl,
              headers: headers, sourceKey: sourceKey),
          shrinkToFit: false);
    } else {
      cover = ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.play_circle_outline, size: 32, color: scheme.outline),
      );
    }
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapDown: onSecondaryTapDown,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  cover,
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 28,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.0),
                              Colors.black.withValues(alpha: 0.36),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (durationLabel != null && durationLabel!.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: _pill(durationLabel!,
                          background: Colors.black.withValues(alpha: 0.68)),
                    ),
                  if (badgeOnCover != null && badgeOnCover!.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: _pill(badgeOnCover!,
                          background: scheme.primary.withValues(alpha: 0.88)),
                    ),
                  if (downloaded)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Icon(Icons.download_done,
                            size: 15, color: Colors.white),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title.isEmpty ? '-' : title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13,
                          height: 1.2,
                          fontWeight: FontWeight.w600),
                    ),
                    if (subtitle.isNotEmpty ||
                        (badge != null && badge!.isNotEmpty)) ...[
                      const SizedBox(height: 2),
                      Text(
                        badge != null &&
                                badge!.isNotEmpty &&
                                subtitle.isNotEmpty
                            ? '$subtitle · $badge'
                            : subtitle.isNotEmpty
                                ? subtitle
                                : badge!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill(String text, {required Color background}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                height: 1.2)),
      );
}

/// Horizontal list row with a 16:9 cover thumbnail frame on the left. The
/// cover crops to fill the frame without stretching, see [VideoCover].
class VideoLandscapeListRow extends StatelessWidget {
  const VideoLandscapeListRow({
    super.key,
    required this.title,
    required this.coverUrl,
    this.headers,
    this.sourceKey,
    this.subtitle = '',
    this.metaLabel = '',
    this.badge,
    this.trailingText = '',
    this.downloaded = false,
    this.selected = false,
    this.coverChild,
    required this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
  });

  final String title;
  final String coverUrl;
  final Map<String, String>? headers;
  final String? sourceKey;
  final String subtitle;
  final String metaLabel;
  final String? badge;
  final String trailingText;
  final bool downloaded;
  final bool selected;
  final Widget? coverChild;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasCover = coverUrl.trim().isNotEmpty;
    final Widget cover;
    if (coverChild != null) {
      cover = coverChild!;
    } else if (hasCover) {
      cover = VideoCover(
          image: CachedImageProvider(coverUrl,
              headers: headers, sourceKey: sourceKey));
    } else {
      cover = ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.play_circle_outline, color: scheme.outline),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Material(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.55)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          onSecondaryTapDown: onSecondaryTapDown,
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 144,
                  height: 81,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        cover,
                        if (metaLabel.isNotEmpty)
                          Positioned(
                            right: 4,
                            bottom: 4,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.7),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(metaLabel,
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 10)),
                            ),
                          ),
                        if (downloaded)
                          Positioned(
                            left: 4,
                            top: 4,
                            child: Icon(Icons.download_done,
                                size: 17, color: Colors.greenAccent.shade200),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title.isEmpty ? '-' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14,
                              height: 1.22,
                              fontWeight: FontWeight.w600)),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      ],
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          if (badge != null && badge!.isNotEmpty) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(badge!,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      color: scheme.onSecondaryContainer)),
                            ),
                            const SizedBox(width: 6),
                          ],
                          if (trailingText.isNotEmpty)
                            Expanded(
                              child: Text(trailingText,
                                  textAlign: TextAlign.end,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant)),
                            )
                          else
                            const Spacer(),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

part of components;

/// Common controls keep their order across video sources.
class VideoDetailActions extends StatelessWidget {
  const VideoDetailActions({
    super.key,
    required this.onPlay,
    required this.onDownload,
    required this.onFavorite,
    required this.onShare,
    this.playKey,
    this.downloadKey,
    this.favoriteKey,
    this.shareKey,
    this.playLabel,
    this.downloaded = false,
    this.preparingDownload = false,
    this.favoriteAdded = false,
    this.saving = false,
    this.onOpenInBrowser,
  });

  final VoidCallback? onPlay, onDownload, onFavorite, onOpenInBrowser;
  final VoidCallback onShare;
  final Key? playKey, downloadKey, favoriteKey, shareKey;
  final String? playLabel;
  final bool downloaded, preparingDownload, favoriteAdded, saving;

  @override
  Widget build(BuildContext context) {
    final actions = [
      VideoDetailAction(
          key: playKey,
          icon: Icons.play_arrow,
          label: playLabel ?? '播放'.tl,
          onPressed: onPlay),
      VideoDetailAction(
          key: downloadKey,
          icon: Icons.download_outlined,
          label: (downloaded ? '已下载' : '下载').tl,
          busy: preparingDownload,
          onPressed: onDownload),
      VideoDetailAction(
          key: favoriteKey,
          icon: favoriteAdded
              ? Icons.collections_bookmark
              : Icons.collections_bookmark_outlined,
          label: favoriteAdded ? '已收藏' : '收藏'.tl,
          busy: saving,
          onPressed: onFavorite),
      VideoDetailAction(
          key: shareKey, icon: Icons.share, label: '分享'.tl, onPressed: onShare),
      if (onOpenInBrowser != null)
        VideoDetailAction(
            icon: Icons.open_in_new,
            label: '网页版'.tl,
            tooltip: '使用浏览器打开'.tl,
            onPressed: onOpenInBrowser),
    ];
    final fontSize = Theme.of(context).textTheme.labelMedium!.fontSize!;
    final scaled = MediaQuery.textScalerOf(context).scale(fontSize);
    return LayoutBuilder(builder: (context, constraints) {
      // Balance short rows (e.g. 3 + 3 instead of 5 + 1). The tallest
      // label sets each row's height, including resume times and translations.
      final capacity = math.max(1, constraints.maxWidth ~/ (scaled * 5 + 12));
      final rows = (actions.length / capacity).ceil();
      final columns = (actions.length / rows).ceil();
      return Table(
          defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
          children: [
            for (var start = 0; start < actions.length; start += columns)
              TableRow(children: [
                for (var i = start; i < start + columns; i++)
                  if (i < actions.length)
                    Padding(padding: const EdgeInsets.all(4), child: actions[i])
                  else
                    const SizedBox.shrink(),
              ]),
          ]);
    });
  }
}

class VideoDetailAction extends StatelessWidget {
  const VideoDetailAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool busy;

  @override
  Widget build(BuildContext context) => Tooltip(
      message: tooltip ?? label,
      excludeFromSemantics: tooltip == null,
      child: FilledButton.tonal(
          style: FilledButton.styleFrom(
              alignment: Alignment.topCenter,
              textStyle: Theme.of(context).textTheme.labelMedium,
              minimumSize: const Size.square(kMinInteractiveDimension),
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8))),
          onPressed: busy ? null : onPressed,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (busy)
              const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(icon, size: 18),
            const SizedBox(height: 2),
            Text(label, textAlign: TextAlign.center),
          ])));
}

part of 'components.dart';

class SliverGridViewWithFixedItemHeight extends StatelessWidget {
  const SliverGridViewWithFixedItemHeight(
      {required this.delegate,
      required this.maxCrossAxisExtent,
      required this.itemHeight,
      super.key});

  final SliverChildDelegate delegate;

  final double maxCrossAxisExtent;

  final double itemHeight;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
        builder: ((context, constraints) => SliverGrid(
              delegate: delegate,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: maxCrossAxisExtent,
                  childAspectRatio:
                      calcChildAspectRatio(constraints.crossAxisExtent)),
            )));
  }

  double calcChildAspectRatio(double width) {
    var crossItems = width ~/ maxCrossAxisExtent;
    if (width % maxCrossAxisExtent != 0) {
      crossItems += 1;
    }
    final itemWidth = width / crossItems;
    return itemWidth / itemHeight;
  }
}

class SliverGridDelegateWithFixedHeight extends SliverGridDelegate {
  const SliverGridDelegateWithFixedHeight({
    required this.maxCrossAxisExtent,
    required this.itemHeight,
  });

  final double maxCrossAxisExtent;

  final double itemHeight;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    var crossItems = width ~/ maxCrossAxisExtent;
    if (width % maxCrossAxisExtent != 0) {
      crossItems += 1;
    }
    return SliverGridRegularTileLayout(
        crossAxisCount: crossItems,
        mainAxisStride: itemHeight,
        crossAxisStride: width / crossItems,
        childMainAxisExtent: itemHeight,
        childCrossAxisExtent: width / crossItems,
        reverseCrossAxis: false);
  }

  @override
  bool shouldRelayout(covariant SliverGridDelegate oldDelegate) {
    if (oldDelegate is! SliverGridDelegateWithFixedHeight) return true;
    if (oldDelegate.maxCrossAxisExtent != maxCrossAxisExtent ||
        oldDelegate.itemHeight != itemHeight) {
      return true;
    }
    return false;
  }
}

class SliverGridDelegateWithComics extends SliverGridDelegate {
  SliverGridDelegateWithComics([this.useBriefMode = false, this.scale])
      : videoMode = false,
        textScale = 1;

  SliverGridDelegateWithComics.forSource(String sourceKey, {this.textScale = 1})
      : useBriefMode = false,
        scale = null,
        videoMode = videoSourceKeys.contains(sourceKey);

  SliverGridDelegateWithComics.forVideos(this.videoMode, {this.textScale = 1})
      : useBriefMode = false,
        scale = null;

  final bool useBriefMode;

  final String? scale;
  final bool videoMode;
  final double textScale;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    if (videoMode) {
      final columns = videoListColumns();
      final width = math.max(
          0.0, (constraints.crossAxisExtent - 16 * (columns - 1)) / columns);
      final height = width * 9 / 16 + 84 * textScale;
      return SliverGridRegularTileLayout(
          crossAxisCount: columns,
          mainAxisStride: height + 12,
          crossAxisStride: width + 16,
          childMainAxisExtent: height,
          childCrossAxisExtent: width,
          reverseCrossAxis:
              axisDirectionIsReversed(constraints.crossAxisDirection));
    }
    var setting = appdata.settings[44].split(',');
    if (setting.length == 1) {
      setting.add("1.0");
    }
    if (setting[0] == "1" || setting[0] == "2" || useBriefMode) {
      return getBriefModeLayout(constraints, double.parse(scale ?? setting[1]));
    } else {
      return getDetailedModeLayout(
          constraints, double.parse(scale ?? setting[1]));
    }
  }

  SliverGridLayout getDetailedModeLayout(
      SliverConstraints constraints, double scale) {
    const maxCrossAxisExtent = 650;
    final itemHeight = 164 * scale;
    final width = constraints.crossAxisExtent;
    var crossItems = width ~/ maxCrossAxisExtent;
    if (width % maxCrossAxisExtent != 0) {
      crossItems += 1;
    }
    return SliverGridRegularTileLayout(
        crossAxisCount: crossItems,
        mainAxisStride: itemHeight,
        crossAxisStride: width / crossItems,
        childMainAxisExtent: itemHeight,
        childCrossAxisExtent: width / crossItems,
        reverseCrossAxis: false);
  }

  SliverGridLayout getBriefModeLayout(
      SliverConstraints constraints, double scale) {
    final maxCrossAxisExtent = 192.0 * scale;
    const childAspectRatio = 0.72;
    const crossAxisSpacing = 0.0;
    int crossAxisCount =
        (constraints.crossAxisExtent / (maxCrossAxisExtent + crossAxisSpacing))
            .ceil();
    // Ensure a minimum count of 1, can be zero and result in an infinite extent
    // below when the window size is 0.
    crossAxisCount = math.max(1, crossAxisCount);
    final double usableCrossAxisExtent = math.max(
      0.0,
      constraints.crossAxisExtent - crossAxisSpacing * (crossAxisCount - 1),
    );
    final double childCrossAxisExtent = usableCrossAxisExtent / crossAxisCount;
    final double childMainAxisExtent = childCrossAxisExtent / childAspectRatio;
    return SliverGridRegularTileLayout(
      crossAxisCount: crossAxisCount,
      mainAxisStride: childMainAxisExtent,
      crossAxisStride: childCrossAxisExtent + crossAxisSpacing,
      childMainAxisExtent: childMainAxisExtent,
      childCrossAxisExtent: childCrossAxisExtent,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(covariant SliverGridDelegate oldDelegate) {
    return true;
  }
}

/// 解析视频卡片列表每行显示数量：'0'/'1'/'2' 分别表示 1/2/3 列。
/// 缺失、非整数或越界值一律回退到默认的 2 列，不夹取、不回绕。
int parseVideoListColumns(String? raw) {
  switch (raw) {
    case '0':
      return 1;
    case '1':
      return 2;
    case '2':
      return 3;
    default:
      return 2;
  }
}

/// 视频卡片列表每行显示数量：0 一行一个，1 一行两个，2 一行三个。
int videoListColumns() {
  if (videoListColumnsSettingIndex >= appdata.settings.length) return 2;
  return parseVideoListColumns(
      appdata.settings[videoListColumnsSettingIndex]);
}

/// SliverGrid delegate where each row can report its own item height. Used for
/// mixed history/download lists so landscape video rows never get stretched
/// inside portrait-comic slots (or leave blank space).
class SliverGridDelegateWithItemHeight extends SliverGridDelegate {
  SliverGridDelegateWithItemHeight({
    required this.itemCount,
    required double Function(int index, double itemWidth) heightForIndex,
    this.crossAxisCountForWidth,
  }) : _heightForIndex = heightForIndex;

  final int itemCount;
  final double Function(int index, double itemWidth) _heightForIndex;
  final int Function(double width)? crossAxisCountForWidth;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final items = crossAxisCountForWidth?.call(width) ??
        math.max(1, (width ~/ 420).clamp(1, 4));
    final stride = width / items;
    return _VariableHeightGridLayout(
        crossAxisCount: items,
        crossAxisStride: stride,
        itemCrossExtent: stride,
        heightForRow: (row) {
          var maxH = 0.0;
          for (var i = 0; i < items; i++) {
            final idx = row * items + i;
            if (idx < itemCount) {
              final h = _heightForIndex(idx, stride);
              if (h > maxH) maxH = h;
            }
          }
          return maxH;
        },
        itemCount: itemCount);
  }

  @override
  bool shouldRelayout(covariant SliverGridDelegate oldDelegate) => true;
}

/// Favorite page grid delegate that adapts row heights per item. Video
/// favorites use the rounded 16:9 card, while comics keep the layout the user
/// selected in settings[44]. Mixed folders therefore never stretch a video
/// card inside a portrait comic slot or leave bare background around it.
SliverGridDelegate favoriteComicsGridDelegate<T>({
  required List<T> items,
  required bool Function(T item) isVideo,
  required double textScale,
}) {
  final anyVideo = items.any(isVideo);
  final allVideo = items.isNotEmpty && items.every(isVideo);
  if (allVideo) {
    return SliverGridDelegateWithComics.forVideos(true, textScale: textScale);
  }
  if (!anyVideo) {
    return SliverGridDelegateWithComics.forVideos(false, textScale: textScale);
  }
  final setting = appdata.settings[44].split(',');
  if (setting.length == 1) setting.add('1.0');
  final scale = double.tryParse(setting[1]) ?? 1.0;
  final useBrief = setting[0] == '1' || setting[0] == '2';
  return SliverGridDelegateWithItemHeight(
    itemCount: items.length,
    crossAxisCountForWidth: (width) => useBrief
        ? math.max(1, (width / (192.0 * textScale)).ceil())
        : math.max(1, (width / 650).ceil()),
    heightForIndex: (index, itemWidth) {
      if (isVideo(items[index])) {
        return itemWidth * 9 / 16 + 84 * textScale;
      }
      return useBrief ? itemWidth / 0.72 : 164 * scale;
    },
  );
}

class _VariableHeightGridLayout extends SliverGridLayout {
  _VariableHeightGridLayout({
    required this.crossAxisCount,
    required this.crossAxisStride,
    required this.itemCrossExtent,
    required double Function(int row) heightForRow,
    required this.itemCount,
  }) : _rowStarts = _computeStarts(itemCount, crossAxisCount, heightForRow);

  static List<double> _computeStarts(
      int count, int cols, double Function(int) hForRow) {
    final rCount = (count / cols).ceil();
    final starts = List<double>.filled(rCount + 1, 0);
    for (var r = 0; r < rCount; r++) {
      starts[r + 1] = starts[r] + hForRow(r);
    }
    return starts;
  }

  final int crossAxisCount;
  final double crossAxisStride;
  final double itemCrossExtent;
  final int itemCount;
  final List<double> _rowStarts;

  int get rowCount => (itemCount / crossAxisCount).ceil();

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final starts = _rowStarts;
    if (index < 0 || index >= itemCount || rowCount == 0) {
      return SliverGridGeometry(
        scrollOffset: starts.last,
        crossAxisOffset: 0,
        mainAxisExtent: 0,
        crossAxisExtent: itemCrossExtent,
      );
    }
    final row = index ~/ crossAxisCount;
    final col = index % crossAxisCount;
    return SliverGridGeometry(
      scrollOffset: starts[row],
      crossAxisOffset: col * crossAxisStride,
      mainAxisExtent: starts[row + 1] - starts[row],
      crossAxisExtent: itemCrossExtent,
    );
  }

  @override
  double computeMaxScrollOffset(int childCount) {
    final starts = _rowStarts;
    final rows = (childCount / crossAxisCount).ceil().clamp(0, rowCount);
    return starts[rows];
  }

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) {
    if (itemCount <= 0) return 0;
    final starts = _rowStarts;
    var row = 0;
    while (row < rowCount - 1 && starts[row + 1] <= scrollOffset) {
      row++;
    }
    final index = row * crossAxisCount;
    return index < itemCount ? index : itemCount - 1;
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    if (itemCount <= 0) return -1;
    final starts = _rowStarts;
    var row = 0;
    while (row < rowCount - 1 && starts[row + 1] <= scrollOffset) {
      row++;
    }
    return math.min(itemCount, (row + 1) * crossAxisCount) - 1;
  }
}

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart'
    show VideoPagedGrid;
import 'package:pica_comic/tools/translations.dart';

/// Source-specific browsing behavior for [VideoBrowseShell].
abstract class VideoBrowseAdapter<T extends BaseComic> {
  String get sourceLabel;
  String get refreshTag;
  bool isAvailable();
  Listenable? get availabilityChanges;
  String unavailableMessage();
  Map<String, String> get imageHeaders;

  /// Optional section/filter bar key; rendered when [sectionBar] is non-null.
  Widget? sectionBar(void Function() setState);

  /// Optional leading widget in the filter toolbar row (e.g. section popup or
  /// back button). When non-null, rendered in the toolbar row instead of above
  /// the grid as a standalone section bar.
  Widget? toolbarLeading(void Function() setState) => null;

  /// Optional trailing widget in the filter toolbar row (e.g. sort button).
  Widget? toolbarActions(void Function() setState) => null;

  /// Optional grid key so filter changes reset pagination state in one place.
  Key? gridKey(void Function() setState) => null;

  /// Called before an explicit refresh (pull-to-refresh / host refresh button).
  /// Sources with a read cache should drop it here so refresh stays honest.
  void onRefresh() {}

  /// Optional footer/keys overrides so a source keeps its own automation keys
  /// and copy without forking the shared paging grid.
  Key? get loadMoreKey => null;
  Key? get retryKey => null;
  String? get emptyText => null;
  Widget Function(BuildContext context, String message, VoidCallback retry)?
      get errorBuilder => null;

  Future<Res<List<T>>> load(int page, CancelToken token);
  bool visible(T item);
  String identity(T item);
  String? durationLabel(T item);
  String subtitle(T item);
  Widget buildTile(T item, BuildContext context, void Function()? onOpen,
      List<ComicTileMenuOption>? addonMenuOptions);
}

/// Shared browse shell for Jable and Iwara list/search pages.
class VideoBrowseShell<T extends BaseComic> extends StatefulWidget {
  const VideoBrowseShell({
    required this.adapter,
    required this.onOpenVideo,
    this.header,
    this.wrapContent,
    this.compactTiles = false,
    this.asScaffold = true,
    this.customBody,
    this.headerAsSliver = true,
    super.key,
  });

  final VideoBrowseAdapter<T> adapter;
  final void Function(BuildContext, T) onOpenVideo;
  final Widget? header;

  /// Optional host wrapper (e.g. a source's headless browser host).
  final Widget Function(Widget child)? wrapContent;

  final bool compactTiles;

  /// Set false when embedding inside an existing Scaffold body (e.g. the
  /// global search results page).
  final bool asScaffold;

  /// Optional fully custom body for sources with their own paging engine (e.g.
  /// MissAV's hidden-WebView cursor paging). When non-null, the shell still
  /// provides the shared Scaffold/SafeArea, source-availability guard and
  /// [header] placement, while [customBody] renders the scrolling content and
  /// toolbar using the shell's [VideoLandscapeCard] family.
  final Widget Function(BuildContext context)? customBody;

  /// When [customBody] is used, pass [header] as a sliver widget directly into
  /// its CustomScrollView (set true) instead of inside a CustomScrollView header.
  final bool headerAsSliver;

  bool get usesCustomBody => customBody != null;

  @override
  State<VideoBrowseShell<T>> createState() => _VideoBrowseShellState<T>();
}

class _VideoBrowseShellState<T extends BaseComic>
    extends State<VideoBrowseShell<T>> {
  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    final customBody = widget.customBody;
    if (customBody != null) {
      final customChild = widget.headerAsSliver || header == null
          ? customBody(context)
          : Column(children: [
              header,
              Expanded(child: customBody(context)),
            ]);
      Widget customScope() => customChild;
      final customChanges = widget.adapter.availabilityChanges;
      final scopedCustom = customChanges == null
          ? customScope()
          : ListenableBuilder(
              listenable: customChanges, builder: (_, __) => customScope());
      final guarded = widget.adapter.isAvailable()
          ? scopedCustom
          : VideoNetworkScope(
              isAvailable: false,
              availabilityChanges: null,
              unavailableMessage: widget.adapter.unavailableMessage(),
              child: const SizedBox.shrink(),
            );
      final wrapped = widget.wrapContent?.call(guarded) ?? guarded;
      if (!widget.asScaffold) return wrapped;
      return Scaffold(
        body: SafeArea(bottom: false, child: wrapped),
      );
    }
    final grid = VideoPagedGrid<T>(
      key: widget.adapter.gridKey(() => setState(() {})),
      header: header,
      refreshTag: widget.adapter.refreshTag,
      beforeRefresh: widget.adapter.onRefresh,
      sectionBar: widget.adapter.toolbarLeading(() => setState(() {})) == null
          ? widget.adapter.sectionBar(() => setState(() {}))
          : null,
      toolbarLeading: widget.adapter.toolbarLeading(() => setState(() {})),
      toolbarActions: widget.adapter.toolbarActions(() => setState(() {})),
      compactTiles: widget.compactTiles,
      load: widget.adapter.load,
      loadMoreKey: widget.adapter.loadMoreKey,
      retryKey: widget.adapter.retryKey,
      emptyText: widget.adapter.emptyText,
      errorBuilder: widget.adapter.errorBuilder,
      identity: widget.adapter.identity,
      visible: widget.adapter.visible,
      tile: (context, item) => widget.adapter.buildTile(
        item,
        context,
        () => widget.onOpenVideo(context, item),
        null,
      ),
    );
    final changes = widget.adapter.availabilityChanges;
    Widget scopeBuilder() => VideoNetworkScope(
          isAvailable: widget.adapter.isAvailable(),
          availabilityChanges: null,
          unavailableMessage: widget.adapter.unavailableMessage(),
          header: header,
          child: grid,
        );
    final scoped = changes == null
        ? scopeBuilder()
        : ListenableBuilder(
            listenable: changes, builder: (_, __) => scopeBuilder());
    final body = widget.wrapContent?.call(scoped) ?? scoped;
    if (!widget.asScaffold) return body;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: body,
      ),
    );
  }
}

/// Availability guard shared by Jable and Iwara browse pages.
class VideoNetworkScope extends StatelessWidget {
  const VideoNetworkScope({
    required this.isAvailable,
    required this.availabilityChanges,
    required this.unavailableMessage,
    required this.child,
    this.header,
    super.key,
  });

  final bool isAvailable;
  final Listenable? availabilityChanges;
  final String unavailableMessage;
  final Widget child;
  final Widget? header;

  Widget _body() {
    if (isAvailable) return child;
    final message = Center(child: Text(unavailableMessage.tl));
    return header == null
        ? message
        : CustomScrollView(slivers: [
            header!,
            SliverFillRemaining(hasScrollBody: false, child: message),
          ]);
  }

  @override
  Widget build(BuildContext context) {
    final changes = availabilityChanges;
    return changes == null
        ? _body()
        : ListenableBuilder(listenable: changes, builder: (_, __) => _body());
  }
}

/// Shared landscape card for Jable/Iwara tiles.
class VideoLandscapeTile<T extends BaseComic> extends StatelessWidget {
  const VideoLandscapeTile({
    required this.video,
    required this.headers,
    required this.durationLabel,
    required this.subtitle,
    required this.sourceLabel,
    required this.isAvailable,
    required this.onOpen,
    required this.onDefaultOpen,
    this.addonMenuOptions,
    super.key,
  });

  final T video;
  final Map<String, String> headers;
  final String? durationLabel;
  final String subtitle;
  final String sourceLabel;
  final bool isAvailable;
  final VoidCallback? onOpen;
  final VoidCallback onDefaultOpen;
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget build(BuildContext context) {
    final blocked = isBlocked(video);
    if (blocked != null) {
      return Center(child: Text('${'屏蔽'.tl}: $blocked'));
    }
    return VideoLandscapeCard(
      title: video.title,
      coverUrl: video.cover,
      headers: headers,
      durationLabel: durationLabel,
      subtitle: subtitle.isNotEmpty ? subtitle : sourceLabel,
      onTap: () {
        if (!isAvailable) return;
        if (onOpen != null) {
          onOpen!();
        } else {
          onDefaultOpen();
        }
      },
      onLongPress: addonMenuOptions?.isNotEmpty == true
          ? () => showDialog<void>(
                context: context,
                builder: (dialogContext) => SimpleDialog(
                  title: Text(video.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  children: [
                    for (final option in addonMenuOptions!)
                      ListTile(
                        leading: Icon(option.icon),
                        title: Text(option.title),
                        onTap: () {
                          Navigator.of(dialogContext).pop();
                          if (isAvailable) option.onTap(video.id);
                        },
                      )
                  ],
                ),
              )
          : null,
    );
  }
}

bool visibleVideoTile(BaseComic video) =>
    !appdata.appSettings.fullyHideBlockedWorks || isBlocked(video) == null;

String videoTileMeta(String? duration, String? info) => [
      if (duration != null && duration.isNotEmpty) duration,
      if (info != null && info.isNotEmpty) info,
    ].join(' · ');

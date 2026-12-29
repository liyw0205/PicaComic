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

  /// Called before an explicit refresh (pull-to-refresh / host refresh button).
  /// Sources with a read cache should drop it here so refresh stays honest.
  void onRefresh() {}

  Future<Res<List<T>>> load(int page, CancelToken token);
  bool visible(T item);
  String identity(T item);
  String? durationLabel(T item);
  String subtitle(T item);
  Widget buildTile(
      T item, BuildContext context, void Function()? onOpen,
      List<ComicTileMenuOption>? addonMenuOptions);
}

/// Shared browse shell for Jable and Iwara list/search pages.
class VideoBrowseShell<T extends BaseComic> extends StatefulWidget {
  const VideoBrowseShell({
    required this.adapter,
    required this.onOpenVideo,
    this.header,
    super.key,
  });

  final VideoBrowseAdapter<T> adapter;
  final void Function(BuildContext, T) onOpenVideo;
  final Widget? header;

  @override
  State<VideoBrowseShell<T>> createState() => _VideoBrowseShellState<T>();
}

class _VideoBrowseShellState<T extends BaseComic>
    extends State<VideoBrowseShell<T>> {
  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: VideoNetworkScope(
          isAvailable: widget.adapter.isAvailable(),
          availabilityChanges: widget.adapter.availabilityChanges,
          unavailableMessage: widget.adapter.unavailableMessage(),
          header: header,
          child: VideoPagedGrid<T>(
            header: header,
            refreshTag: widget.adapter.refreshTag,
            beforeRefresh: widget.adapter.onRefresh,
            sectionBar: widget.adapter.sectionBar(() => setState(() {})),
            toolbarLeading: null,
            load: widget.adapter.load,
            identity: widget.adapter.identity,
            visible: widget.adapter.visible,
            tile: (context, item) => widget.adapter.buildTile(
              item,
              context,
              () => widget.onOpenVideo(context, item),
              null,
            ),
          ),
        ),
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

String videoTileMeta(String? duration, String? info) =>
    [if (duration != null && duration.isNotEmpty) duration,
     if (info != null && info.isNotEmpty) info,
    ].join(' · ');

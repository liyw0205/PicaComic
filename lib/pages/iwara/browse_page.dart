import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
import 'package:pica_comic/network/res.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/tools/translations.dart';

import 'video_page.dart';

typedef IwaraVideoSelection = void Function(BuildContext, IwaraVideoBrief);

class IwaraListPage extends StatefulWidget {
  const IwaraListPage({
    required this.onOpenVideo,
    this.network,
    this.keyword,
    this.tag,
    this.title = 'Iwara',
    this.initialSort = IwaraSort.date,
    super.key,
  });

  final IwaraVideoSelection onOpenVideo;
  final IwaraNetwork? network;
  final String? keyword;
  final String? tag;
  final String title;
  final IwaraSort initialSort;

  @override
  State<IwaraListPage> createState() => _IwaraListPageState();
}

class _IwaraListPageState extends State<IwaraListPage> {
  late IwaraSort _sort = widget.initialSort;
  late final _defaultNetwork = IwaraNetwork();

  @override
  void didUpdateWidget(covariant IwaraListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSort != widget.initialSort) {
      _sort = widget.initialSort;
    }
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    final sort = _sort;
    final canPop = ModalRoute.of(context)?.canPop == true;
    final header = SliverToBoxAdapter(
        child: !canPop && widget.keyword == null
            ? const SizedBox.shrink()
            : VideoSourceHeader(title: widget.title));
    return VideoBrowseShell<IwaraVideoBrief>(
      key: ValueKey((network, widget.keyword, widget.tag, sort)),
      header: header,
      onOpenVideo: widget.onOpenVideo,
      adapter: _IwaraBrowseAdapter(
        network: network,
        keyword: widget.keyword,
        tag: widget.tag,
        sort: sort,
        onSelectSort: (value) {
          if (value != _sort) setState(() => _sort = value);
        },
      ),
    );
  }
}

class _IwaraBrowseAdapter extends VideoBrowseAdapter<IwaraVideoBrief> {
  _IwaraBrowseAdapter({
    required this.network,
    required this.keyword,
    required this.tag,
    required this.sort,
    required this.onSelectSort,
  });

  final IwaraNetwork network;
  final String? keyword;
  final String? tag;
  final IwaraSort sort;
  final ValueChanged<IwaraSort> onSelectSort;

  @override
  String get sourceLabel => 'Iwara';
  @override
  String get refreshTag => 'Iwara';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => IwaraNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders => iwaraImageHeaders;

  @override
  Widget? sectionBar(void Function() setState) => keyword == null
      ? SourceQuickSelectBar<IwaraSort>(
          key: const Key('iwara-filters'),
          options: {
            for (final option in IwaraSort.values)
              option: option.label.tl,
          },
          selected: sort,
          maxInline: IwaraSort.values.length,
          onSelected: onSelectSort,
        )
      : null;

  @override
  Future<Res<List<IwaraVideoBrief>>> load(int page, CancelToken token) =>
      keyword != null
          ? network.search(keyword!, page, cancelToken: token)
          : network.getList(page,
              sort: sort, tag: tag, cancelToken: token);
  @override
  bool visible(IwaraVideoBrief item) => visibleVideoTile(item);
  @override
  String identity(IwaraVideoBrief item) => item.id;
  @override
  String? durationLabel(IwaraVideoBrief item) => item.duration;
  @override
  String subtitle(IwaraVideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(IwaraVideoBrief item, BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      IwaraVideoTile(
          video: item,
          network: network,
          onOpen: onOpen,
          addonMenuOptions: addonMenuOptions);
}

class IwaraNetworkScope extends VideoNetworkScope {
  IwaraNetworkScope({required IwaraNetwork network, required super.child, super.header, super.key})
      : super(
          isAvailable: network.isAvailable,
          availabilityChanges: network.availabilityChanges,
          unavailableMessage: IwaraNetwork.unavailableMessage);
}

class IwaraSearchResults extends StatefulWidget {
  const IwaraSearchResults(
      {required this.keyword, required this.header, this.network, super.key});

  final String keyword;
  final Widget header;
  final IwaraNetwork? network;

  @override
  State<IwaraSearchResults> createState() => _IwaraSearchResultsState();
}

class _IwaraSearchResultsState extends State<IwaraSearchResults> {
  late final _defaultNetwork = IwaraNetwork();

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    return VideoBrowseShell<IwaraVideoBrief>(
      key: ValueKey((widget.keyword, network)),
      header: widget.header,
      onOpenVideo: (context, video) => openIwaraVideoDetail(context, video,
          network: network),
      adapter: _IwaraSearchAdapter(network: network, keyword: widget.keyword),
    );
  }
}

class _IwaraSearchAdapter extends VideoBrowseAdapter<IwaraVideoBrief> {
  _IwaraSearchAdapter({required this.network, required this.keyword});
  final IwaraNetwork network;
  final String keyword;
  @override
  String get sourceLabel => 'Iwara';
  @override
  String get refreshTag => 'Iwara';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => IwaraNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders => iwaraImageHeaders;
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Future<Res<List<IwaraVideoBrief>>> load(int page, CancelToken token) =>
      network.search(keyword, page, cancelToken: token);
  @override
  bool visible(IwaraVideoBrief item) => visibleVideoTile(item);
  @override
  String identity(IwaraVideoBrief item) => item.id;
  @override
  String? durationLabel(IwaraVideoBrief item) => item.duration;
  @override
  String subtitle(IwaraVideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(IwaraVideoBrief item, BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      IwaraVideoTile(
          video: item,
          network: network,
          onOpen: onOpen,
          addonMenuOptions: addonMenuOptions);
}

class IwaraVideoTile extends StatelessWidget {
  const IwaraVideoTile(
      {required this.video,
      required this.network,
      this.onOpen,
      this.addonMenuOptions,
      super.key});

  final BaseComic video;
  final IwaraNetwork network;
  final VoidCallback? onOpen;
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget build(BuildContext context) {
    final brief = video is IwaraVideoBrief ? video as IwaraVideoBrief : null;
    return VideoLandscapeTile<BaseComic>(
      video: video,
      headers: iwaraImageHeaders,
      durationLabel: brief?.duration,
      subtitle: brief == null
          ? 'Iwara'
          : videoTileMeta(brief.duration, brief.info),
      sourceLabel: 'Iwara',
      isAvailable: network.isAvailable,
      onOpen: onOpen,
      onDefaultOpen: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => IwaraVideoPage(
              id: video.id, cover: video.cover, network: network))),
      addonMenuOptions: addonMenuOptions,
    );
  }
}

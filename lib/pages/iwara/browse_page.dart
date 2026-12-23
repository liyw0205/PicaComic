import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart'
    show VideoPagedGrid;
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
    final header =
        SliverToBoxAdapter(child: VideoSourceHeader(title: widget.title));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: IwaraNetworkScope(
          network: network,
          header: header,
          child: VideoPagedGrid<IwaraVideoBrief>(
            key: ValueKey((network, widget.keyword, widget.tag, sort)),
            header: header,
            toolbarLeading: Row(mainAxisSize: MainAxisSize.min, children: [
              if (ModalRoute.of(context)?.canPop == true) const BackButton(),
            ]),
            toolbarActions: VideoSourceFiltersMenu(
              key: const Key('iwara-filters'),
              label: '筛选'.tl,
              children: [
                VideoSourceFilterButton<IwaraSort>(
                    key: const Key('iwara-sort'),
                    label: '排序'.tl,
                    icon: Icons.sort,
                    value: sort,
                    options: {
                      for (final option in IwaraSort.values)
                        option: option.label.tl
                    },
                    onSelected: (value) {
                      if (value != _sort) setState(() => _sort = value);
                    }),
              ],
            ),
            load: (page, token) => widget.keyword != null
                ? network.search(widget.keyword!, page, cancelToken: token)
                : network.getList(page,
                    sort: sort, tag: widget.tag, cancelToken: token),
            identity: (video) => video.id,
            visible: _visibleVideo,
            tile: (context, video) => IwaraVideoTile(
                video: video,
                network: network,
                onOpen: () => widget.onOpenVideo(context, video)),
          ),
        ),
      ),
    );
  }
}

class IwaraNetworkScope extends StatelessWidget {
  const IwaraNetworkScope(
      {required this.network, required this.child, this.header, super.key});

  final IwaraNetwork network;
  final Widget child;
  final Widget? header;

  Widget _body() {
    if (network.isAvailable) return child;
    final message = Center(child: Text(IwaraNetwork.unavailableMessage.tl));
    return header == null
        ? message
        : CustomScrollView(slivers: [
            header!,
            SliverFillRemaining(hasScrollBody: false, child: message),
          ]);
  }

  @override
  Widget build(BuildContext context) {
    final changes = network.availabilityChanges;
    return changes == null
        ? _body()
        : ListenableBuilder(listenable: changes, builder: (_, __) => _body());
  }
}

bool _visibleVideo(IwaraVideoBrief video) =>
    !appdata.appSettings.fullyHideBlockedWorks || isBlocked(video) == null;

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
    return IwaraNetworkScope(
      network: network,
      child: VideoPagedGrid<IwaraVideoBrief>(
        key: ValueKey((widget.keyword, network)),
        header: widget.header,
        load: (page, token) =>
            network.search(widget.keyword, page, cancelToken: token),
        identity: (video) => video.id,
        visible: _visibleVideo,
        tile: (context, video) =>
            IwaraVideoTile(video: video, network: network),
      ),
    );
  }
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
    final blocked = isBlocked(video);
    if (blocked != null) {
      return Center(child: Text('${'屏蔽'.tl}: $blocked'));
    }
    return InkWell(
      onTap: () {
        if (!network.isAvailable) return;
        if (onOpen != null) {
          onOpen!();
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => IwaraVideoPage(
                  id: video.id, cover: video.cover, network: network)));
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
                          if (network.isAvailable) option.onTap(video.id);
                        },
                      )
                  ],
                ),
              )
          : null,
      borderRadius: BorderRadius.circular(4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: video.cover.isEmpty
                ? ColoredBox(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    child: const Icon(Icons.video_library_outlined),
                  )
                : AnimatedImage(
                    width: double.infinity,
                    height: double.infinity,
                    image: CachedImageProvider(video.cover,
                        headers: iwaraImageHeaders),
                    fit: BoxFit.cover,
                  ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(video.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontWeight: FontWeight.w500, fontSize: 14, height: 1.2)),
        ),
        const SizedBox(height: 3),
        Text(
          [
            if (brief != null) brief.author,
            if (brief != null) brief.duration,
            if (brief != null) brief.info,
          ].where((text) => text.isNotEmpty).join(' | '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ]),
    );
  }
}

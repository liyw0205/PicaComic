import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart'
    show VideoPagedGrid;
import 'package:pica_comic/tools/translations.dart';

import 'video_page.dart';

typedef JableVideoSelection = void Function(BuildContext, JableVideoBrief);

const jableSections = <String, String>{
  JableNetwork.latestPath: '最近更新',
  JableNetwork.hotPath: '热门',
  JableNetwork.newReleasePath: '新片',
};

class JableListPage extends StatefulWidget {
  const JableListPage({
    required this.onOpenVideo,
    this.network,
    this.path = JableNetwork.latestPath,
    this.keyword,
    this.title = 'Jable',
    super.key,
  });

  final JableVideoSelection onOpenVideo;
  final JableNetwork? network;
  final String path;
  final String? keyword;
  final String title;

  @override
  State<JableListPage> createState() => _JableListPageState();
}

class _JableListPageState extends State<JableListPage> {
  late final _defaultNetwork = JableNetwork();

  void _openSection(String path) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => JableListPage(
              network: widget.network ?? _defaultNetwork,
              path: path,
              title: (jableSections[path] ?? widget.title).tl,
              onOpenVideo: widget.onOpenVideo,
            )));
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    final header = SliverToBoxAdapter(
        child: VideoSourceHeader(
            title: widget.keyword == null ? widget.title : widget.title));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: JableNetworkScope(
          network: network,
          header: header,
          child: VideoPagedGrid<JableVideoBrief>(
            key: ValueKey((network, widget.path, widget.keyword)),
            header: header,
            toolbarLeading: Row(mainAxisSize: MainAxisSize.min, children: [
              if (ModalRoute.of(context)?.canPop == true) const BackButton(),
              if (widget.keyword == null)
                VideoSourceExpandMenu<String>(
                  key: const Key('jable-navigation-menu'),
                  label: '浏览'.tl,
                  options: {
                    for (final entry in jableSections.entries)
                      entry.key: entry.value.tl,
                  },
                  selected: widget.path,
                  onSelected: _openSection,
                ),
            ]),
            load: (page, token) => widget.keyword == null
                ? network.getList(widget.path, page, cancelToken: token)
                : network.search(widget.keyword!, page, cancelToken: token),
            identity: (video) => video.id,
            visible: _visibleVideo,
            tile: (context, video) => JableVideoTile(
                video: video,
                network: network,
                onOpen: () => widget.onOpenVideo(context, video)),
          ),
        ),
      ),
    );
  }
}

class JableCategoryPage extends StatelessWidget {
  const JableCategoryPage({required this.onOpenVideo, this.network, super.key});

  final JableVideoSelection onOpenVideo;
  final JableNetwork? network;

  @override
  Widget build(BuildContext context) {
    final client = network ?? JableNetwork();
    final header =
        SliverToBoxAdapter(child: VideoSourceHeader(title: '浏览'.tl));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: JableNetworkScope(
          network: client,
          header: header,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 5, 10),
                child: Text('浏览'.tl,
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w500)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                child: Wrap(
                  children: [
                    for (final entry in jableSections.entries)
                      VideoSourceTagChip(
                        key: Key('jable-category-${entry.key}'),
                        label: entry.value.tl,
                        onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => JableListPage(
                                      network: client,
                                      path: entry.key,
                                      title: entry.value.tl,
                                      onOpenVideo: onOpenVideo,
                                    ))),
                      ),
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class JableNetworkScope extends StatelessWidget {
  const JableNetworkScope(
      {required this.network, required this.child, this.header, super.key});

  final JableNetwork network;
  final Widget child;
  final Widget? header;

  Widget _body() {
    if (network.isAvailable) return child;
    final message = Center(child: Text(JableNetwork.unavailableMessage.tl));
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

bool _visibleVideo(JableVideoBrief video) =>
    !appdata.appSettings.fullyHideBlockedWorks || isBlocked(video) == null;

class JableSearchResults extends StatefulWidget {
  const JableSearchResults(
      {required this.keyword, required this.header, this.network, super.key});

  final String keyword;
  final Widget header;
  final JableNetwork? network;

  @override
  State<JableSearchResults> createState() => _JableSearchResultsState();
}

class _JableSearchResultsState extends State<JableSearchResults> {
  late final _defaultNetwork = JableNetwork();

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    return JableNetworkScope(
      network: network,
      child: VideoPagedGrid<JableVideoBrief>(
        key: ValueKey((widget.keyword, network)),
        header: widget.header,
        load: (page, token) =>
            network.search(widget.keyword, page, cancelToken: token),
        identity: (video) => video.id,
        visible: _visibleVideo,
        tile: (context, video) =>
            JableVideoTile(video: video, network: network),
      ),
    );
  }
}

class JableVideoTile extends StatelessWidget {
  const JableVideoTile(
      {required this.video,
      required this.network,
      this.onOpen,
      this.addonMenuOptions,
      super.key});

  final BaseComic video;
  final JableNetwork network;
  final VoidCallback? onOpen;
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget build(BuildContext context) {
    final brief = video is JableVideoBrief ? video as JableVideoBrief : null;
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
              builder: (_) => JableVideoPage(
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
                        headers: jableImageHeaders),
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

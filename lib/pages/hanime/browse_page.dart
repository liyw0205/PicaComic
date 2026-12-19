import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart'
    show VideoPagedGrid;

import 'video_page.dart';
import 'browser_host.dart';

class HanimeBrowsePage extends StatefulWidget {
  const HanimeBrowsePage(
      {this.network,
      this.keyword = '',
      this.genre = '',
      this.sort = '',
      this.tag,
      super.key});

  final HanimeNetwork? network;
  final String keyword, genre, sort;
  final String? tag;
  @override
  State<HanimeBrowsePage> createState() => _HanimeBrowsePageState();
}

class _HanimeBrowsePageState extends State<HanimeBrowsePage> {
  late final _network = widget.network ?? HanimeNetwork();
  late String _sort = widget.sort;
  late String _genre = widget.genre;

  @override
  Widget build(BuildContext context) => Scaffold(
      body: SafeArea(
          bottom: false,
          child: HanimeResults(
              network: _network,
              keyword: widget.keyword,
              genre: _genre,
              sort: _sort,
              tag: widget.tag,
              toolbarLeading: Row(mainAxisSize: MainAxisSize.min, children: [
                if (ModalRoute.of(context)?.canPop == true) const BackButton(),
                VideoSourceExpandMenu<String>(
                    key: const Key('hanime-navigation-menu'),
                    label: '分类',
                    options: hanimeGenres,
                    selected: _genre,
                    onSelected: (value) => setState(() => _genre = value)),
              ]),
              toolbarActions: VideoSourceFiltersMenu(
                  key: const Key('hanime-filters'),
                  label: '筛选',
                  children: [
                    VideoSourceFilterButton<String>(
                        key: const Key('hanime-sort'),
                        label: '排序',
                        icon: Icons.sort,
                        value: _sort,
                        options: const {'': '默认排序', ...hanimeSorts},
                        onSelected: (value) => setState(() => _sort = value)),
                  ]),
              header: const SliverToBoxAdapter(child: SizedBox.shrink()))));
}

class HanimeCategoryPage extends StatelessWidget {
  const HanimeCategoryPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
      body: SafeArea(
          bottom: false,
          child: ListView(children: [
            const VideoSourceHeader(title: 'Hanime 分类'),
            Padding(
                padding: const EdgeInsets.all(16),
                child: LayoutBuilder(
                    builder: (context, constraints) =>
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final entry in hanimeGenres.entries)
                            ConstrainedBox(
                                constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth),
                                child: ActionChip(
                                    label: Text(entry.value,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis),
                                    onPressed: () => Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                            builder: (_) => HanimeBrowsePage(
                                                genre: entry.key)))))
                        ]))),
          ])));
}

class HanimeResults extends StatefulWidget {
  const HanimeResults(
      {this.network,
      this.keyword = '',
      this.genre = '',
      this.sort = '',
      this.tag,
      this.header,
      this.toolbarLeading,
      this.toolbarActions,
      super.key});
  final HanimeNetwork? network;
  final String keyword, genre, sort;
  final String? tag;
  final Widget? header;
  final Widget? toolbarLeading;
  final Widget? toolbarActions;
  @override
  State<HanimeResults> createState() => _HanimeResultsState();
}

class _HanimeResultsState extends State<HanimeResults> {
  late final _defaultNetwork = HanimeNetwork();
  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    Widget body() {
      if (!network.isAvailable) {
        const message = Center(child: Text('漫画源已关闭或已变更'));
        return widget.header == null
            ? message
            : CustomScrollView(slivers: [
                widget.header!,
                const SliverFillRemaining(hasScrollBody: false, child: message),
              ]);
      }
      return VideoPagedGrid<HanimeVideoBrief>(
          key: ValueKey(
              (network, widget.keyword, widget.genre, widget.sort, widget.tag)),
          header: widget.header,
          toolbarLeading: widget.toolbarLeading,
          toolbarActions: widget.toolbarActions,
          identity: (video) => video.id,
          visible: (video) =>
              !appdata.appSettings.fullyHideBlockedWorks ||
              isBlocked(video) == null,
          load: (page, token) => network.getList(page,
              keyword: widget.keyword,
              genre: widget.genre,
              sort: widget.sort,
              tag: widget.tag,
              cancelToken: token),
          tile: (_, video) => HanimeTile(video: video, network: network));
    }

    final changes = network.availabilityChanges;
    final content = changes == null
        ? body()
        : ListenableBuilder(listenable: changes, builder: (_, __) => body());
    return HanimeBrowserHost(network: network, child: content);
  }
}

class HanimeTile extends StatelessWidget {
  const HanimeTile(
      {required this.video, this.network, this.addonMenuOptions, super.key});
  final BaseComic video;
  final HanimeNetwork? network;
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget build(BuildContext context) {
    final brief = video is HanimeVideoBrief ? video as HanimeVideoBrief : null;
    final blocked = isBlocked(video);
    if (blocked != null) return Center(child: Text('屏蔽: $blocked'));
    return InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () {
          final client = network ?? HanimeNetwork();
          if (!client.isAvailable) return;
          unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => HanimeVideoPage(
                  id: video.id, cover: video.cover, network: client))));
        },
        onLongPress: addonMenuOptions?.isNotEmpty == true
            ? () => unawaited(showDialog<void>(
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
                                  Navigator.pop(dialogContext);
                                  if ((network ?? HanimeNetwork())
                                      .isAvailable) {
                                    option.onTap(video.id);
                                  }
                                })
                        ])))
            : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: video.cover.isEmpty
                      ? ColoredBox(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHigh,
                          child: const Icon(Icons.video_library_outlined))
                      : AnimatedImage(
                          image: CachedImageProvider(video.cover,
                              headers: hanimeImageHeaders),
                          fit: BoxFit.cover))),
          const SizedBox(height: 8),
          Text(video.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontWeight: FontWeight.w500, fontSize: 14, height: 1.2)),
          const SizedBox(height: 3),
          Text(
              [brief?.duration ?? '', video.description]
                  .where((v) => v.isNotEmpty)
                  .join(' | '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall),
        ]));
  }
}

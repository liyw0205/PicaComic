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
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    _query.text = widget.keyword;
    final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('搜索 Hanime'),
                content: TextField(
                    controller: _query,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (value) => Navigator.pop(context, value)),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消')),
                  FilledButton.icon(
                      icon: const Icon(Icons.search),
                      onPressed: () => Navigator.pop(context, _query.text),
                      label: const Text('搜索'))
                ]));
    if (!mounted || value == null || value.trim().isEmpty) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => HanimeBrowsePage(
            network: _network,
            keyword: value.trim(),
            genre: _genre,
            sort: _sort)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(
          title: Text(widget.tag ??
              (widget.keyword.isEmpty ? 'Hanime' : widget.keyword)),
          actions: [
            IconButton(
                tooltip: '搜索',
                icon: const Icon(Icons.search),
                onPressed: () => unawaited(_search()))
          ]),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                  child: DropdownButton<String>(
                      isExpanded: true,
                      value: _genre,
                      items: [
                        for (final entry in hanimeGenres.entries)
                          DropdownMenuItem(
                              value: entry.key,
                              child: Text(entry.value,
                                  maxLines: 1, overflow: TextOverflow.ellipsis))
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => _genre = value);
                      })),
              const SizedBox(width: 16),
              Expanded(
                  child: DropdownButton<String>(
                      isExpanded: true,
                      value: _sort,
                      items: [
                        const DropdownMenuItem(value: '', child: Text('默认排序')),
                        for (final entry in hanimeSorts.entries)
                          DropdownMenuItem(
                              value: entry.key, child: Text(entry.value))
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => _sort = value);
                      }))
            ])),
        Expanded(
            child: HanimeResults(
                network: _network,
                keyword: widget.keyword,
                genre: _genre,
                sort: _sort,
                tag: widget.tag)),
      ]));
}

class HanimeCategoryPage extends StatelessWidget {
  const HanimeCategoryPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Hanime 分类')),
      body: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final entry in hanimeGenres.entries)
              ActionChip(
                  label: Text(entry.value),
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => HanimeBrowsePage(genre: entry.key))))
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
      super.key});
  final HanimeNetwork? network;
  final String keyword, genre, sort;
  final String? tag;
  final Widget? header;
  @override
  State<HanimeResults> createState() => _HanimeResultsState();
}

class _HanimeResultsState extends State<HanimeResults> {
  late final _defaultNetwork = HanimeNetwork();
  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    Widget body() => !network.isAvailable
        ? const Center(child: Text('漫画源已关闭或已变更'))
        : VideoPagedGrid<HanimeVideoBrief>(
            key: ValueKey((
              network,
              widget.keyword,
              widget.genre,
              widget.sort,
              widget.tag
            )),
            header: widget.header,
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
              style: const TextStyle(fontWeight: FontWeight.w500)),
          const SizedBox(height: 4),
          Text(
              [brief?.duration ?? '', video.description]
                  .where((v) => v.isNotEmpty)
                  .join(' | '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ]));
  }
}

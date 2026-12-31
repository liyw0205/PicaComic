import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';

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
  Widget build(BuildContext context) => VideoBrowseShell<HanimeVideoBrief>(
        wrapContent: (child) => HanimeBrowserHost(network: _network, child: child),
        onOpenVideo: (context, video) => unawaited(Navigator.of(context)
            .push(MaterialPageRoute<void>(
                builder: (_) => HanimeVideoPage(
                    id: video.id, cover: video.cover, network: _network)))),
        adapter: _HanimeBrowseAdapter(
          network: _network,
          genre: _genre,
          sort: _sort,
          keyword: widget.keyword,
          tag: widget.tag,
          onSelectGenre: (value) => setState(() => _genre = value),
          onSelectSort: (value) => setState(() => _sort = value),
        ),
      );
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
                                child: VideoSourceTagChip(
                                    label: entry.value,
                                    onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                            builder: (_) => HanimeBrowsePage(
                                                genre: entry.key)))))
                        ]))),
          ]),
        ),
      );
}

class _HanimeBrowseAdapter extends VideoBrowseAdapter<HanimeVideoBrief> {
  _HanimeBrowseAdapter({
    required this.network,
    required this.genre,
    required this.sort,
    required this.keyword,
    required this.tag,
    required this.onSelectGenre,
    required this.onSelectSort,
    this.customToolbarLeading,
    this.customToolbarActions,
    this.plainResultsMode = false,
  });

  final HanimeNetwork network;
  final String genre;
  final String sort;
  final String keyword;
  final String? tag;
  final ValueChanged<String> onSelectGenre;
  final ValueChanged<String> onSelectSort;
  final Widget? customToolbarLeading;
  final Widget? customToolbarActions;
  final bool plainResultsMode;

  @override
  String get sourceLabel => 'Hanime';
  @override
  String get refreshTag =>
      customToolbarLeading != null || customToolbarActions != null
          ? (keyword.isEmpty ? 'Hanime' : 'Hanime-search')
          : (keyword.isEmpty ? 'Hanime' : 'Hanime-search');
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => '漫画源已关闭或已变更';
  @override
  Map<String, String> get imageHeaders => hanimeImageHeaders;
  @override
  void onRefresh() => network.dropReadCache();
  @override
  Key? gridKey(void Function() setState) =>
      ValueKey((network, keyword, genre, sort, tag));
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Widget? toolbarLeading(void Function() setState) {
    if (plainResultsMode) return customToolbarLeading;
    if (customToolbarLeading != null || customToolbarActions != null) {
      return customToolbarLeading;
    }
    return SourceQuickSelectBar<String>(
      menuKey: const Key('hanime-navigation-menu'),
      icon: Icons.grid_view_rounded,
      options: hanimeGenres,
      selected: genre,
      maxInline: 3,
      onSelected: onSelectGenre,
      padding: EdgeInsets.zero,
      trailing: VideoSourceFilterButton<String>(
          key: const Key('hanime-sort'),
          label: '排序',
          icon: Icons.sort,
          value: sort,
          options: const {'': '默认排序', ...hanimeSorts},
          onSelected: onSelectSort),
    );
  }

  @override
  Widget? toolbarActions(void Function() setState) => customToolbarActions;
  @override
  Future<Res<List<HanimeVideoBrief>>> load(int page, CancelToken token) =>
      network.getList(page,
          keyword: keyword,
          genre: genre,
          sort: sort,
          tag: tag,
          cancelToken: token);
  @override
  bool visible(HanimeVideoBrief item) =>
      !appdata.appSettings.fullyHideBlockedWorks || isBlocked(item) == null;
  @override
  String identity(HanimeVideoBrief item) => item.id;
  @override
  String? durationLabel(HanimeVideoBrief item) => item.duration;
  @override
  String subtitle(HanimeVideoBrief item) =>
      item.description.isNotEmpty ? item.description : 'Hanime';
  @override
  Widget buildTile(
      HanimeVideoBrief item,
      BuildContext context,
      void Function()? onOpen,
      List<ComicTileMenuOption>? addonMenuOptions) =>
      VideoLandscapeTile<HanimeVideoBrief>(
        video: item,
        headers: hanimeImageHeaders,
        durationLabel: item.duration,
        subtitle: subtitle(item),
        sourceLabel: sourceLabel,
        isAvailable: network.isAvailable,
        onOpen: onOpen,
        onDefaultOpen: () => unawaited(Navigator.of(context)
            .push(MaterialPageRoute<void>(
                builder: (_) => HanimeVideoPage(
                    id: item.id, cover: item.cover, network: network)))),
        addonMenuOptions: addonMenuOptions,
      );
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
    final hasCustomToolbar =
        widget.toolbarLeading != null || widget.toolbarActions != null;
    return VideoBrowseShell<HanimeVideoBrief>(
      asScaffold: false,
      header: widget.header,
      wrapContent: (child) => HanimeBrowserHost(network: network, child: child),
      onOpenVideo: (context, video) => unawaited(Navigator.of(context)
          .push(MaterialPageRoute<void>(
              builder: (_) => HanimeVideoPage(
                  id: video.id, cover: video.cover, network: network)))),
      adapter: _HanimeBrowseAdapter(
        network: network,
        genre: widget.genre,
        sort: widget.sort,
        keyword: widget.keyword,
        tag: widget.tag,
        onSelectGenre: (_) {},
        onSelectSort: (_) {},
        plainResultsMode: true,
        customToolbarLeading: widget.toolbarLeading,
        customToolbarActions: hasCustomToolbar ? widget.toolbarActions : null,
      ),
    );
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
    return VideoLandscapeCard(
      title: video.title,
      coverUrl: video.cover,
      headers: hanimeImageHeaders,
      durationLabel: brief?.duration,
      subtitle: video.description.isNotEmpty ? video.description : 'Hanime',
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
                              if ((network ?? HanimeNetwork()).isAvailable) {
                                option.onTap(video.id);
                              }
                            })
                    ]),
              ))
          : null,
    );
  }
}

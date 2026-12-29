import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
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
  late String _path = widget.path;

  void _selectSection(String path) {
    if (path == _path) return;
    setState(() => _path = path);
  }

  @override
  void didUpdateWidget(covariant JableListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _path = widget.path;
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.network ?? _defaultNetwork;
    final canPop = ModalRoute.of(context)?.canPop == true;
    final header = SliverToBoxAdapter(
        child: !canPop && widget.keyword == null
            ? const SizedBox.shrink()
            : VideoSourceHeader(title: widget.title));
    return VideoBrowseShell<JableVideoBrief>(
      key: ValueKey((network, _path, widget.keyword)),
      header: header,
      onOpenVideo: widget.onOpenVideo,
      adapter: _JableBrowseAdapter(
        network: network,
        path: _path,
        keyword: widget.keyword,
        onSelectSection: _selectSection,
      ),
    );
  }
}

class _JableBrowseAdapter extends VideoBrowseAdapter<JableVideoBrief> {
  _JableBrowseAdapter({
    required this.network,
    required this.path,
    required this.keyword,
    required this.onSelectSection,
  });

  final JableNetwork network;
  final String path;
  final String? keyword;
  final ValueChanged<String> onSelectSection;

  @override
  String get sourceLabel => 'Jable';
  @override
  String get refreshTag => 'Jable';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => JableNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders => jableImageHeaders;

  @override
  Widget? sectionBar(void Function() setState) => keyword == null
      ? SourceQuickSelectBar<String>(
          key: const Key('jable-section-tabs'),
          options: {
            for (final entry in jableSections.entries)
              entry.key: entry.value.tl,
          },
          selected: path,
          maxInline: 3,
          onSelected: onSelectSection,
        )
      : null;

  @override
  Future<Res<List<JableVideoBrief>>> load(int page, CancelToken token) =>
      keyword == null
          ? network.getList(path, page, cancelToken: token)
          : network.search(keyword!, page, cancelToken: token);
  @override
  bool visible(JableVideoBrief item) => visibleVideoTile(item);
  @override
  String identity(JableVideoBrief item) => item.id;
  @override
  String? durationLabel(JableVideoBrief item) => item.duration;
  @override
  String subtitle(JableVideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(JableVideoBrief item, BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      JableVideoTile(
          video: item,
          network: network,
          onOpen: onOpen,
          addonMenuOptions: addonMenuOptions);
}

class JableCategoryPage extends StatelessWidget {
  const JableCategoryPage({required this.onOpenVideo, this.network, super.key});

  final JableVideoSelection onOpenVideo;
  final JableNetwork? network;

  @override
  Widget build(BuildContext context) {
    final client = network ?? JableNetwork();
    final header = SliverToBoxAdapter(child: VideoSourceHeader(title: '浏览'.tl));
    return Scaffold(
          body: SafeArea(
            bottom: false,
            child: JableNetworkScope(
              network: client,
              header: header,
              child: SingleChildScrollView(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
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
                                onTap: () => Navigator.of(context)
                                    .push(MaterialPageRoute<void>(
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

class JableNetworkScope extends VideoNetworkScope {
  JableNetworkScope({required JableNetwork network, required super.child, super.header, super.key})
      : super(
          isAvailable: network.isAvailable,
          availabilityChanges: network.availabilityChanges,
          unavailableMessage: JableNetwork.unavailableMessage);
}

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
    return VideoBrowseShell<JableVideoBrief>(
      key: ValueKey((widget.keyword, network)),
      header: widget.header,
      onOpenVideo: (context, video) => openJableVideoDetail(context, video,
          network: network),
      adapter: _JableSearchAdapter(network: network, keyword: widget.keyword),
    );
  }
}

class _JableSearchAdapter extends VideoBrowseAdapter<JableVideoBrief> {
  _JableSearchAdapter({required this.network, required this.keyword});
  final JableNetwork network;
  final String keyword;
  @override
  String get sourceLabel => 'Jable';
  @override
  String get refreshTag => 'Jable';
  @override
  bool isAvailable() => network.isAvailable;
  @override
  Listenable? get availabilityChanges => network.availabilityChanges;
  @override
  String unavailableMessage() => JableNetwork.unavailableMessage;
  @override
  Map<String, String> get imageHeaders => jableImageHeaders;
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Future<Res<List<JableVideoBrief>>> load(int page, CancelToken token) =>
      network.search(keyword, page, cancelToken: token);
  @override
  bool visible(JableVideoBrief item) => visibleVideoTile(item);
  @override
  String identity(JableVideoBrief item) => item.id;
  @override
  String? durationLabel(JableVideoBrief item) => item.duration;
  @override
  String subtitle(JableVideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(JableVideoBrief item, BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      JableVideoTile(
          video: item,
          network: network,
          onOpen: onOpen,
          addonMenuOptions: addonMenuOptions);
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
    return VideoLandscapeTile<BaseComic>(
      video: video,
      headers: jableImageHeaders,
      durationLabel: brief?.duration,
      subtitle: brief == null
          ? 'Jable'
          : videoTileMeta(brief.duration, brief.info),
      sourceLabel: 'Jable',
      isAvailable: network.isAvailable,
      onOpen: onOpen,
      onDefaultOpen: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => JableVideoPage(
              id: video.id, cover: video.cover, network: network))),
      addonMenuOptions: addonMenuOptions,
    );
  }
}

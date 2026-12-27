import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/tag_localization.dart';
import 'package:pica_comic/network/iwara/tags.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart'
    show VideoPagedGrid;
import 'package:pica_comic/tools/translations.dart';

import 'browse_page.dart';

const _iwaraTagFilters = [
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  '0',
  '1',
  '2',
  '3',
  '4',
  '5',
  '6',
  '7',
  '8',
  '9',
];

/// Iwara's category page lists tags by their first character.
///
/// The `/tags` endpoint only accepts a single-character `filter`; broader
/// values return an empty list. Tapping a tag opens the video grid filtered
/// by that tag. The A-Z/0-9 index lives in a side drawer opened from a
/// floating button on the right edge (6 columns x 6 rows).
class IwaraCategoryPage extends StatefulWidget {
  const IwaraCategoryPage({
    required this.onOpenVideo,
    this.network,
    super.key,
  });

  final IwaraVideoSelection onOpenVideo;
  final IwaraNetwork? network;

  @override
  State<IwaraCategoryPage> createState() => _IwaraCategoryPageState();
}

class _IwaraCategoryPageState extends State<IwaraCategoryPage> {
  late final IwaraNetwork _network = IwaraNetwork();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  String _filter = 'A';

  IwaraNetwork get network => widget.network ?? _network;

  @override
  void initState() {
    super.initState();
    IwaraTagLocalization.ensureLoaded();
  }

  void _openTag(IwaraTag tag) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => IwaraListPage(
        network: network,
        tag: tag.id,
        title: IwaraTagLocalization.label(tag.id),
        onOpenVideo: widget.onOpenVideo,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final client = network;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
          key: _scaffoldKey,
          backgroundColor: Colors.transparent,
          endDrawer: _buildIndexDrawer(colors),
          body: Stack(
            children: [
              IwaraNetworkScope(
                network: client,
                child: VideoPagedGrid<IwaraTag>(
                  key: ValueKey('iwara-category-tags-$_filter'),
                  compactTiles: true,
                  header: SliverToBoxAdapter(
                    child: VideoSourceHeader(
                      title: '标签'.tl,
                      controls: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 72, 8),
                        child: Text('${'当前索引'.tl}：$_filter',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: colors.primary)),
                      ),
                    ),
                  ),
                  load: (page, token) =>
                      client.getTags(page, filter: _filter, cancelToken: token),
                  identity: (tag) => tag.id,
                  tile: (context, tag) => VideoSourceTagChip(
                    key: Key('iwara-tag-${tag.id}'),
                    label: IwaraTagLocalization.label(tag.id),
                    tooltip: tag.id,
                    onTap: () => _openTag(tag),
                  ),
                ),
              ),
              Positioned(
                right: 10,
                top: 130,
                child: Material(
                  elevation: 3,
                  color: colors.primaryContainer,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  child: InkWell(
                    key: const Key('iwara-index-side-button'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _scaffoldKey.currentState?.openEndDrawer(),
                    child: Padding(
                      padding: const EdgeInsets.all(9),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.abc_rounded,
                            size: 22, color: colors.onPrimaryContainer),
                        Text(_filter,
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: colors.onPrimaryContainer)),
                      ]),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
  }

  Widget _buildIndexDrawer(ColorScheme colors) {
    return Drawer(
      width: 248,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.abc_rounded, color: colors.primary),
                const SizedBox(width: 8),
                Text('标签索引'.tl,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600)),
              ]),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 6,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                children: [
                  for (final value in _iwaraTagFilters)
                    Builder(builder: (context) {
                      final selected = value == _filter;
                      return Material(
                        key: Key('iwara-tag-filter-$value'),
                        color: selected
                            ? colors.primaryContainer
                            : colors.surfaceContainerHighest.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(8),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            setState(() => _filter = value);
                            Navigator.of(context).pop();
                          },
                          child: Center(
                            child: Text(value,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? colors.onPrimaryContainer
                                      : colors.onSurfaceVariant,
                                )),
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

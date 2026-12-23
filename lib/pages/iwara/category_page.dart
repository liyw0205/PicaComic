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
  'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M',
  'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
];

/// Iwara's category page lists tags by their first character.
///
/// The `/tags` endpoint only accepts a single-character `filter`; broader
/// values return an empty list. Tapping a tag opens the video grid filtered
/// by that tag.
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
    return IwaraNetworkScope(
      network: client,
      child: VideoPagedGrid<IwaraTag>(
        key: ValueKey('iwara-category-tags-$_filter'),
        compactTiles: true,
        header: SliverToBoxAdapter(
          child: VideoSourceHeader(
            title: '标签'.tl,
            controls: _buildFilterBar(),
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
    );
  }

  Widget _buildFilterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _iwaraTagFilters.length,
          separatorBuilder: (_, __) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final value = _iwaraTagFilters[index];
            final selected = value == _filter;
            return ChoiceChip(
              key: Key('iwara-tag-filter-$value'),
              label: Text(value),
              selected: selected,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              labelStyle: TextStyle(
                fontSize: 12,
                fontWeight:
                    selected ? FontWeight.bold : FontWeight.normal,
              ),
              onSelected: (_) {
                if (value != _filter) setState(() => _filter = value);
              },
            );
          },
        ),
      ),
    );
  }
}

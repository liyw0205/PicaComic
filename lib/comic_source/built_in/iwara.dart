import 'dart:collection';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/comic_source/video_source_entries.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/iwara/browse_page.dart';
import 'package:pica_comic/pages/iwara/category_page.dart';
import 'package:pica_comic/pages/iwara/video_page.dart';

final iwara = ComicSource.named(
  name: 'Iwara',
  key: iwaraKey,
  filePath: 'built-in',
  initData: _iwaraInit,
  explorePages: [
    ExplorePageData.named(
      title: 'Iwara',
      type: ExplorePageType.override,
      overridePageBuilder: (_) =>
          const IwaraListPage(onOpenVideo: openIwaraVideoDetail),
    ),
  ],
  categoryData: CategoryData(
    title: 'Iwara',
    key: iwaraKey,
    categories: const [],
    enableRankingPage: false,
    overridePageBuilder: (_) =>
        const IwaraCategoryPage(onOpenVideo: openIwaraVideoDetail),
  ),
  searchPageData: SearchPageData.named(
    searchOptions: [
      SearchOptions(
        LinkedHashMap.of({
          for (final sort in IwaraSearchSort.values) sort.value: sort.label,
        }),
        '排序',
      ),
    ],
    loadPage: (keyword, page, options) =>
        _search(IwaraNetwork())(keyword, page, options),
    createSession: (_) => _search(IwaraNetwork()),
    customResultsBuilder: (keyword, options, header) =>
        IwaraSearchResults(keyword: keyword, header: header),
  ),
  comicPageBuilder: (_, id, cover) => IwaraVideoPage(id: id, cover: cover),
  comicTileBuilderOverride: (_, comic, options) => IwaraVideoTile(
    video: comic,
    network: IwaraNetwork(),
    addonMenuOptions: options,
  ),
  idMatcher: RegExp(
      r'^https://(?:www\.)?iwara\.tv/video/[A-Za-z0-9]{6,64}/?$'),
  matchBriefIdReg: r'/video/([A-Za-z0-9]{6,64})/?',
  getThumbnailLoadingConfig: (_) => {'headers': iwaraImageHeaders},
);

Future<void> _iwaraInit(ComicSource source) async {
  await ensureVideoSourcePageEntries(source);
}

SearchFunction _search(IwaraNetwork client) => (keyword, page, options) async {
      final result = await client.search(keyword, page,
          sort: IwaraSearchSort.fromValue(options.firstOrNull));
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      return Res<List<BaseComic>>(result.data, subData: result.subData);
    };

// Protocol adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'dart:collection';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/parser.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';

final rule34video = ComicSource.named(
  name: 'Rule34Video',
  key: rule34videoKey,
  filePath: 'built-in',
  explorePages: [
    ExplorePageData.named(
      title: 'Rule34Video',
      type: ExplorePageType.override,
      overridePageBuilder: (_) =>
          const R34VideoListPage(onOpenVideo: openR34VideoDetail),
    ),
  ],
  categoryData: CategoryData(
    title: 'Rule34Video',
    key: rule34videoKey,
    categories: const [],
    enableRankingPage: false,
    overridePageBuilder: (_) =>
        const R34CategoryPage(onOpenVideo: openR34VideoDetail),
  ),
  searchPageData: SearchPageData.named(
    searchOptions: [
      SearchOptions(
          LinkedHashMap.of({
            for (final sort in R34Sort.values) sort.value: sort.label,
          }),
          '排序'),
    ],
    loadPage: (keyword, page, options) =>
        _search(Rule34VideoNetwork())(keyword, page, options),
    createSession: (_) => _search(Rule34VideoNetwork()),
    customResultsBuilder: (keyword, options, header) => R34SearchResults(
        keyword: keyword,
        sort: R34Sort.fromValue(options.firstOrNull),
        header: header),
  ),
  comicPageBuilder: (_, id, cover) => R34VideoPage(
      id: R34Parser.idOf(id) ?? id,
      cover: cover,
      network: Rule34VideoNetwork()),
  comicTileBuilderOverride: (context, comic, options) => R34VideoTile(
      video: comic, network: Rule34VideoNetwork(), addonMenuOptions: options),
  idMatcher: RegExp(
      r'^https://(?:www\.)?rule34video\.com/video/[1-9][0-9]*/[A-Za-z0-9_-]+/?$'),
  matchBriefIdReg: r'/video/([1-9][0-9]*/[A-Za-z0-9_-]+)/?',
  getThumbnailLoadingConfig: (_) => {
    'headers': {
      'User-Agent': webUA,
      'Referer': '${R34Parser.baseUrl}/',
    },
  },
);

SearchFunction _search(Rule34VideoNetwork client) =>
    (keyword, page, options) async {
      final result = await client.search(keyword, page,
          sort: R34Sort.fromValue(options.firstOrNull));
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      return Res<List<BaseComic>>(result.data, subData: result.subData);
    };

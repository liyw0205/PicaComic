import 'dart:collection';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/comic_source/video_source_entries.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/jable/browse_page.dart';
import 'package:pica_comic/pages/jable/video_page.dart';

final jable = ComicSource.named(
  name: 'Jable',
  key: jableKey,
  filePath: 'built-in',
  initData: _jableInit,
  explorePages: [
    ExplorePageData.named(
      title: 'Jable',
      type: ExplorePageType.override,
      overridePageBuilder: (_) =>
          const JableListPage(onOpenVideo: openJableVideoDetail),
    ),
  ],
  categoryData: CategoryData(
    title: 'Jable',
    key: jableKey,
    categories: const [],
    enableRankingPage: false,
    overridePageBuilder: (_) =>
        const JableCategoryPage(onOpenVideo: openJableVideoDetail),
  ),
  searchPageData: SearchPageData.named(
    searchOptions: [
      SearchOptions(LinkedHashMap.of(const {'': '关键词'}), '搜索'),
    ],
    loadPage: (keyword, page, options) =>
        _search(JableNetwork())(keyword, page, options),
    createSession: (_) => _search(JableNetwork()),
    customResultsBuilder: (keyword, options, header) =>
        JableSearchResults(keyword: keyword, header: header),
  ),
  comicPageBuilder: (_, id, cover) =>
      JableVideoPage(id: normalizeJableId(id), cover: cover),
  comicTileBuilderOverride: (_, comic, options) => JableVideoTile(
    video: comic,
    network: JableNetwork(),
    addonMenuOptions: options,
  ),
  idMatcher: RegExp(r'^https://jable\.tv/videos/[A-Za-z0-9][A-Za-z0-9_-]*/?$'),
  matchBriefIdReg: r'/videos/([A-Za-z0-9][A-Za-z0-9_-]*)/?',
  getThumbnailLoadingConfig: (_) => {'headers': jableImageHeaders},
);

Future<void> _jableInit(ComicSource source) async {
  await ensureVideoSourcePageEntries(source);
}

SearchFunction _search(JableNetwork client) => (keyword, page, options) async {
      final result = await client.search(keyword, page);
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      return Res<List<BaseComic>>(result.data, subData: result.subData);
    };

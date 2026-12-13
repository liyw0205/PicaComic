import 'dart:collection';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/hanime/browse_page.dart';
import 'package:pica_comic/pages/hanime/video_page.dart';

final hanime = ComicSource.named(
  name: 'Hanime',
  key: hanimeKey,
  filePath: 'built-in',
  explorePages: [
    ExplorePageData.named(
        title: 'Hanime',
        type: ExplorePageType.override,
        overridePageBuilder: (_) => const HanimeBrowsePage())
  ],
  categoryData: CategoryData(
      title: 'Hanime',
      key: hanimeKey,
      categories: const [],
      enableRankingPage: false,
      overridePageBuilder: (_) => const HanimeCategoryPage()),
  searchPageData: SearchPageData.named(
      searchOptions: [SearchOptions(LinkedHashMap.of(hanimeSorts), '排序')],
      loadPage: (keyword, page, options) =>
          _search(HanimeNetwork())(keyword, page, options),
      createSession: (_) => _search(HanimeNetwork()),
      customResultsBuilder: (keyword, options, header) => HanimeResults(
          keyword: keyword, sort: options.firstOrNull ?? '', header: header)),
  comicPageBuilder: (_, id, cover) =>
      HanimeVideoPage(id: hanimeIdOf(id) ?? id, cover: cover),
  comicTileBuilderOverride: (_, comic, options) =>
      HanimeTile(video: comic, addonMenuOptions: options),
  idMatcher: RegExp(r'^https://hanime1\.me/watch\?v=[1-9][0-9]{0,14}$'),
  matchBriefIdReg: r'[?&]v=([1-9][0-9]*)',
  getThumbnailLoadingConfig: (_) => {'headers': hanimeImageHeaders},
);

SearchFunction _search(HanimeNetwork client) => (keyword, page, options) async {
      final result = await client.getList(page,
          keyword: keyword, sort: options.firstOrNull ?? '最新上市');
      return result.error
          ? Res.fromErrorRes(result)
          : Res<List<BaseComic>>(result.data, subData: result.subData);
    };

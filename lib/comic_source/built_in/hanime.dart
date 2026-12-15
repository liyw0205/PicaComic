import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/favorite_action.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/pages/hanime/login.dart';
import 'package:pica_comic/pages/hanime/browse_page.dart';
import 'package:pica_comic/pages/hanime/browser_host.dart';
import 'package:pica_comic/pages/hanime/video_page.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';

final hanime = ComicSource.named(
  name: 'Hanime',
  key: hanimeKey,
  filePath: 'built-in',
  initData: _hanimeInit,
  favoriteData: const FavoriteData(
    key: hanimeKey,
    title: 'Hanime',
    multiFolder: false,
    loadComic: _loadHanimeFavorites,
    addOrDelFavorite: _mutateHanimeFavorite,
    overridePageBuilder: _hanimeFavoritePage,
  ),
  account: AccountConfig.named(
    allowReLogin: false,
    registerWebsite: '$hanimeBaseUrl/register',
    loginActions: [
      const AccountLoginAction(
        title: '网页登录',
        loggedInTitle: '重新网页登录',
        icon: Icons.language,
        onLogin: openHanimeLogin,
      ),
    ],
    loginStateChanges: HanimeNetwork.accountChanges,
    refreshLogin: () => HanimeNetwork().refreshAccount(),
    logout: () => HanimeNetwork().logout(),
    infoItems: [
      AccountInfoItem(
        title: '账号 ID',
        data: () =>
            ComicSource.find(hanimeKey)?.data['account']?.toString() ?? '',
      ),
    ],
  ),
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

Future<void> _hanimeInit(ComicSource source) async {
  if (source.data['pageEntriesVersion'] == 1) return;
  final favorites = appdata.appSettings.networkFavorites
      .where((key) => key.isNotEmpty)
      .toList();
  final categories =
      appdata.appSettings.categoryPages.where((key) => key.isNotEmpty).toList();
  if (!favorites.contains(hanimeKey)) favorites.add(hanimeKey);
  if (!categories.contains(hanimeKey)) categories.add(hanimeKey);
  appdata.appSettings.networkFavorites = favorites;
  appdata.appSettings.categoryPages = categories;
  await appdata.updateSettings(false);
  source.data['pageEntriesVersion'] = 1;
  await source.saveData();
}

Widget _hanimeFavoritePage(BuildContext context) => HanimeBrowserHost(
    network: HanimeNetwork(),
    child: NetworkFavoritePage.content(hanime.favoriteData!));

SearchFunction _search(HanimeNetwork client) => (keyword, page, options) async {
      final result = await client.getList(page,
          keyword: keyword, sort: options.firstOrNull ?? '最新上市');
      return result.error
          ? Res.fromErrorRes(result)
          : Res<List<BaseComic>>(result.data, subData: result.subData);
    };

Future<Res<List<BaseComic>>> _loadHanimeFavorites(int page,
    [String? folder]) async {
  final source = ComicSource.find(hanimeKey);
  if (source == null) return const Res.error('Source unavailable');
  return source.runWithLoginRetry(() async {
    final result = await HanimeNetwork(source: source).getFavorites(page);
    return result.error
        ? Res.fromErrorRes(result, subData: result.subData)
        : Res<List<BaseComic>>(result.data, subData: result.subData);
  });
}

Future<Res<bool>> _mutateHanimeFavorite(
    String id, String folder, bool isAdding) async {
  final source = ComicSource.find(hanimeKey);
  if (source == null) return const Res.error('Source unavailable');
  return source.runWithLoginRetry(() => runHanimeFavoriteAction(
      () => HanimeNetwork(source: source).setSaved(id, saved: isAdding)));
}

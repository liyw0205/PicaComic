// Protocol adapted from Et3rW/PicaComic at 06ff90f6 (MIT; see LICENSE).
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/parser.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';
import 'package:pica_comic/pages/rule34video/login.dart';
import 'package:pica_comic/pages/rule34video/login_sheet.dart';

final rule34video = ComicSource.named(
  name: 'Rule34Video',
  key: rule34videoKey,
  filePath: 'built-in',
  initData: _rule34videoInit,
  favoriteData: const FavoriteData(
    key: rule34videoKey,
    title: 'Rule34Video',
    multiFolder: false,
    loadComic: _loadRule34Favorites,
    addOrDelFavorite: _mutateRule34Favorite,
  ),
  account: AccountConfig.named(
    allowReLogin: false,
    registerWebsite: 'https://rule34video.com/signup/',
    loginActions: [
      const AccountLoginAction(
        title: '网页登录',
        loggedInTitle: '重新网页登录',
        icon: Icons.language,
        onLogin: openRule34VideoLogin,
      ),
      const AccountLoginAction(
        title: '账号密码登录',
        loggedInTitle: '账号密码重新登录',
        icon: Icons.login,
        onLogin: showRule34VideoLoginSheet,
      ),
    ],
    loginStateChanges: Rule34VideoNetwork.accountChanges,
    refreshLogin: () => Rule34VideoNetwork().refreshAccount(),
    logout: () => Rule34VideoNetwork().logout(),
    infoItems: [
      AccountInfoItem(
        title: '用户 ID',
        data: () =>
            ComicSource.find(rule34videoKey)?.data['account']?.toString() ?? '',
      ),
    ],
  ),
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

Future<void> _rule34videoInit(ComicSource source) async {
  if (source.data['pageEntriesVersion'] == 1) return;
  final favorites = appdata.appSettings.networkFavorites
      .where((key) => key.isNotEmpty)
      .toList();
  final categories =
      appdata.appSettings.categoryPages.where((key) => key.isNotEmpty).toList();
  if (!favorites.contains(rule34videoKey)) favorites.add(rule34videoKey);
  if (!categories.contains(rule34videoKey)) categories.add(rule34videoKey);
  appdata.appSettings.networkFavorites = favorites;
  appdata.appSettings.categoryPages = categories;
  await appdata.updateSettings(false);
  source.data['pageEntriesVersion'] = 1;
  await source.saveData();
}

SearchFunction _search(Rule34VideoNetwork client) =>
    (keyword, page, options) async {
      final result = await client.search(keyword, page,
          sort: R34Sort.fromValue(options.firstOrNull));
      if (result.error) {
        return Res.fromErrorRes(result, subData: result.subData);
      }
      return Res<List<BaseComic>>(result.data, subData: result.subData);
    };

Future<Res<List<BaseComic>>> _loadRule34Favorites(int page,
    [String? folder]) async {
  final source = ComicSource.find(rule34videoKey);
  if (source == null) return const Res.error('Source unavailable');
  return source.runWithLoginRetry(() async {
    final result =
        await Rule34VideoNetwork.forSource(source).getFavorites(page);
    return result.error
        ? Res.fromErrorRes(result, subData: result.subData)
        : Res<List<BaseComic>>(result.data, subData: result.subData);
  });
}

Future<Res<bool>> _mutateRule34Favorite(
    String id, String folder, bool isAdding) async {
  final source = ComicSource.find(rule34videoKey);
  if (source == null) return const Res.error('Source unavailable');
  return source.runWithLoginRetry(() =>
      Rule34VideoNetwork.forSource(source).setFavorite(id, add: isAdding));
}

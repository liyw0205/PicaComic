import 'package:flutter/material.dart';
import 'dart:collection';

import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/iwara_auth.dart';
import 'package:pica_comic/pages/video_favorite_feed_page.dart';
import 'package:pica_comic/pages/iwara/login.dart';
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
    ExplorePageData.named(
      title: 'Iwara关注推送',
      type: ExplorePageType.override,
      overridePageBuilder: (_) => _iwaraFollowingPage(),
    ),
  ],
  favoriteData: const FavoriteData(
    key: iwaraKey,
    title: 'Iwara',
    multiFolder: false,
    loadComic: _loadIwaraFavorites,
    addOrDelFavorite: _mutateIwaraFavorite,
  ),
  account: AccountConfig.named(
    // Custom email-password login and WebView login via loginActions so labels
    // explicitly say email (the API rejects nickname/ID logins).
    allowReLogin: false,
    registerWebsite: '$iwaraBaseUrl/register',
    loginWebsite: '$iwaraBaseUrl/login',
    logout: _logoutIwara,
    refreshLogin: _refreshIwara,
    loginStateChanges: IwaraAuth.accountChanges,
    loginActions: [
      const AccountLoginAction(
        title: '邮箱密码登录',
        loggedInTitle: '邮箱密码登录（更换账号）',
        icon: Icons.alternate_email,
        onLogin: openIwaraEmailLogin,
      ),
      const AccountLoginAction(
        title: '网页登录',
        loggedInTitle: '重新网页登录',
        icon: Icons.language,
        onLogin: openIwaraWebLogin,
      ),
    ],
    infoItems: [
      AccountInfoItem(
        title: '昵称',
        data: () => IwaraAuth.instance.displayName ?? '',
      ),
    ],
  ),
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
  idMatcher: RegExp(r'^https://(?:www\.)?iwara\.tv/video/[A-Za-z0-9]{6,64}/?$'),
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

Future<Res<List<BaseComic>>> _loadIwaraFavorites(int page,
    [String? folder]) async {
  final source = ComicSource.find(iwaraKey);
  if (source == null) return const Res.error('Source unavailable');
  return source.runWithLoginRetry(() async {
    final res = await IwaraAccountApi().getFavorites(page, allowCached: true);
    return res.error
        ? Res.fromErrorRes(res)
        : Res<List<BaseComic>>(res.data, subData: res.subData);
  });
}

Future<Res<bool>> _mutateIwaraFavorite(
    String id, String folder, bool isAdding) async {
  final res = await IwaraAccountApi().setLiked(id, liked: isAdding);
  return res.error ? Res.fromErrorRes(res) : const Res(true);
}

Widget _iwaraFollowingPage() => VideoFavoriteFeedPage(
      sourceKey: iwaraKey,
      initialTab: 1,
      feedLoader: (page) async {
        final res = await IwaraAccountApi().getSubscribedFeed(page);
        return res.error
            ? Res.fromErrorRes(res)
            : Res<List<BaseComic>>(res.data, subData: res.subData);
      },
      isLoggedIn: () => IwaraAuth.instance.isLoggedIn,
      listenable: IwaraAuth.accountChanges,
    );

Future<void> _logoutIwara() => IwaraAuth.instance.logout();

Future<void> _refreshIwara() async {
  if (IwaraAuth.instance.isLoggedIn) {
    await IwaraAuth.instance.getAccessToken();
  }
}

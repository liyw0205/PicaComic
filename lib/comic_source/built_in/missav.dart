import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/comic_source/video_source_entries.dart';
import 'package:pica_comic/network/missav/web_session.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/missav/tile.dart';
import 'package:pica_comic/pages/missav/cookie_login.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

final missav = ComicSource.named(
  name: 'MissAV',
  key: missavKey,
  filePath: 'built-in',
  initData: _missavInit,
  favoriteData: const FavoriteData(
    key: missavKey,
    title: 'MissAV',
    multiFolder: false,
    loadComic: _missavFavorites,
    addOrDelFavorite: _missavMutateFavorite,
    overridePageBuilder: _missavFavoritePage,
  ),
  loadComicInfo: _missavComicInfo,
  account: AccountConfig.named(
    allowReLogin: false,
    registerWebsite: '${MissAvNetwork.baseUrl}${MissAvNetwork.homePath}',
    // Reuses the shared account login page (which also offers Cloudflare
    // verification) instead of a MissAV-only form. The shared form has no
    // "remember me" toggle, so long-lived sessions are always requested.
    login: (email, password) =>
        MissAvNetwork().loginWithPassword(email, password, remember: true),
    loginActions: [
      const AccountLoginAction(
          title: '网页登录', loggedInTitle: '重新网页登录', onLogin: _missavWebLogin),
      const AccountLoginAction(
          title: 'Cookie 登录',
          loggedInTitle: '更换 Cookie',
          icon: Icons.cookie_outlined,
          onLogin: _missavCookieLogin),
    ],
    refreshLogin: _missavRefreshAccount,
    loginStateChanges: MissAvNetwork.accountChanges,
    logout: _missavLogout,
    infoItems: [
      AccountInfoItem(title: '登录状态', data: () => '已登录'.tl),
      AccountInfoItem(
        title: '登录方式',
        data: () =>
            ComicSource.find(missavKey)?.data['account'] == 'cookie'
                ? 'Cookie'.tl
                : ComicSource.find(missavKey)?.data['account'] == 'password'
                    ? '邮箱密码'.tl
                    : '网页登录'.tl,
      ),
    ],
  ),
  explorePages: [
    ExplorePageData.named(
      title: 'MissAV',
      type: ExplorePageType.override,
      overridePageBuilder: (_) => const MissAvBrowsePage(),
    ),
  ],
  searchPageData: SearchPageData.named(
    loadPage: (keyword, page, options) => MissAvNetwork().search(keyword, page),
    createSession: (_) {
      final network = MissAvNetwork();
      return (keyword, page, options) => network.search(keyword, page);
    },
    customResultsBuilder: (keyword, options, header) => MissAvBrowseBody(
        path: MissAvNetwork()
            .sitePath('/cn/search/${Uri.encodeComponent(keyword.trim())}'),
        rendered: true,
        header: header),
  ),
  categoryData: CategoryData(
      title: 'MissAV',
      key: missavKey,
      categories: const [],
      enableRankingPage: false,
      overridePageBuilder: (_) => const MissAvCategoryPage()),
  comicPageBuilder: (_, id, cover) => MissAvVideoPage(id: id, cover: cover),
  comicTileBuilderOverride: (_, comic, options) => MissAvVideoTile(
    video: comic as MissAvVideoBrief,
    addonMenuOptions: options,
  ),
  idMatcher: RegExp(
      r'^https://missav\.ai/(?:dm[0-9]+/)?(?:[a-z]{2}/)?(?!(?:search|legacy|login|register|saved|favorites?|history|playlists|genres|actresses|makers|series|labels|directors|new|release|new-releases|most-popular|today-hot|weekly-hot|monthly-hot|chinese-subtitle|english-subtitle|uncensored-leak|api|random|account|contact|privacy|terms|logout)(?:/|$))[A-Za-z0-9][A-Za-z0-9_-]{2,80}/?$'),
  matchBriefIdReg:
      r'^(?:https?://(?:www\.)?missav\.ai)?/?(?:dm[0-9]+/)?(?:[a-z]{2}/)?([A-Za-z0-9][A-Za-z0-9_-]{2,80})/?$',
  getThumbnailLoadingConfig: (_) => {
    'headers': {
      'User-Agent': ComicSource.find(missavKey)?.data['userAgent'] is String
          ? ComicSource.find(missavKey)!.data['userAgent'] as String
          : webUA,
      'Referer': '${MissAvNetwork.baseUrl}/',
    },
  },
);

Widget _missavFavoritePage(BuildContext context) => const MissAvBrowsePage(
    path: MissAvNetwork.favoritePath, title: 'MissAV 收藏', rendered: true);

Future<void> _missavInit(ComicSource source) async {
  await ensureVideoSourcePageEntries(source);
}

Future<Res<List<MissAvVideoBrief>>> _missavFavorites(int page,
    [String? folder]) {
  final source = ComicSource.find(missavKey);
  if (source == null) {
    return Future.value(const Res.error('Source unavailable'));
  }
  return source.runWithLoginRetry(() => MissAvNetwork().getFavorites(page));
}

Future<Res<ComicInfoData>> _missavComicInfo(String id) async {
  final result = await MissAvNetwork().getDetail(id, alternateNames: true);
  if (result.error) return Res.fromErrorRes(result);
  final video = result.data;
  final tags = <String, List<String>>{};
  for (final link in video.links) {
    final group = MissAvSite.relationNames[link.kind] ?? '相关';
    (tags[group] ??= <String>[]).add(link.bilingualName);
  }
  return Res(ComicInfoData(
    video.brief.title,
    video.brief.info,
    video.brief.cover,
    video.description,
    tags,
    null,
    null,
    null,
    0,
    video.recommendations,
    missavKey,
    video.brief.id,
  ));
}

Future<Res<bool>> _missavMutateFavorite(
    String id, String folder, bool isAdding) {
  final source = ComicSource.find(missavKey);
  if (source == null) {
    return Future.value(const Res.error('Source unavailable'));
  }
  return source
      .runWithLoginRetry(() => MissAvNetwork().mutateFavorite(id, isAdding));
}

Future<void> _missavWebLogin(BuildContext context) async {
  final navigator = App.navigatorKey.currentState;
  final source = ComicSource.find(missavKey);
  if (navigator == null || source == null) return;
  final epoch = source.requestEpoch.value;
  final network = MissAvNetwork(source: source);
  final userAgent = await network.browserUserAgent();
  if (!network.available || source.requestEpoch.value != epoch) return;

  final flow = MissAvWebLoginFlow();
  Timer? poll;
  InAppWebViewController? activeController;
  late final AppPageRoute<void> route;
  bool isCurrent() =>
      route.isActive &&
      identical(ComicSource.find(missavKey), source) &&
      source.requestEpoch.value == epoch;

  Future<void> probe(InAppWebViewController controller) async {
    bool current() => isCurrent() && identical(activeController, controller);
    if (!current() || flow.completed) return;
    try {
      await flow.probe(
        readAuthentication: () => readMissAvBrowserAuthentication(controller),
        readCookies: () => controller.getHttpCookies(MissAvNetwork.baseUrl),
        readUserAgent: () =>
            controller.getUA().timeout(const Duration(seconds: 3)),
        publish: (cookies, userAgent) => MissAvNetwork.publishWebSession(
          source: source,
          cookies: cookies,
          userAgent: userAgent!,
          isCurrent: current,
        ),
        close: () => App.closeRoute(route),
        isCurrent: current,
      );
      if (current() && !flow.completed) {
        await controller
            .evaluateJavascript(source: missAvOpenLogin)
            .timeout(const Duration(seconds: 3));
      }
    } catch (error) {
      Log.warning(
          'MissAV', 'Login cookie capture failed: ${error.runtimeType}');
    }
  }

  route = AppPageRoute<void>(
      builder: (_) => AppWebview(
            singlePage: true,
            pageTitle: 'MissAV 登录',
            initialUrl:
                '${MissAvNetwork.baseUrl}${network.sitePath(MissAvNetwork.homePath)}',
            userAgent: userAgent,
            mainFrameNavigationOnly: true,
            onNavigation: (url) =>
                url != 'about:blank' && MissAvParser.siteUrl(url) == null,
            onStarted: (controller) {
              activeController = controller;
              flow.invalidate();
              poll?.cancel();
              poll = Timer.periodic(const Duration(seconds: 1),
                  (_) => unawaited(probe(controller)));
            },
            onTitleChange: (_, controller) => unawaited(probe(controller)),
            onLoadStop: (controller) => unawaited(probe(controller)),
            onClose: () {
              flow.cancel();
              poll?.cancel();
            },
          ));
  try {
    await navigator.push(route);
  } finally {
    flow.cancel();
    poll?.cancel();
  }
}

Future<void> _missavLogout() => MissAvNetwork().logout();

Future<void> _missavRefreshAccount() => MissAvNetwork().refreshAccount();

Future<void> _missavCookieLogin(BuildContext context) =>
    showMissAvCookieLogin(context);

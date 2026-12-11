import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/web_session.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

final missav = ComicSource.named(
  name: 'MissAV',
  key: missavKey,
  filePath: 'built-in',
  favoriteData: const FavoriteData(
    key: missavKey,
    title: 'MissAV',
    multiFolder: false,
    loadComic: _missavFavorites,
    addOrDelFavorite: _missavMutateFavorite,
  ),
  account: AccountConfig.named(
    allowReLogin: false,
    registerWebsite: '${MissAvNetwork.baseUrl}/register',
    loginActions: [
      const AccountLoginAction(title: '网页登录', onLogin: _missavWebLogin),
    ],
    logout: _missavLogout,
    infoItems: [
      AccountInfoItem(
        title: '登录方式',
        data: () => ComicSource.find(missavKey)?.data['account'] == 'web'
            ? '网页登录'.tl
            : '账号密码'.tl,
      ),
    ],
  ),
  explorePages: [
    ExplorePageData.named(
      title: 'MissAV',
      type: ExplorePageType.multiPageComicList,
      loadPage: (page) => MissAvNetwork().getLatest(page),
    ),
  ],
  searchPageData: SearchPageData.named(
    loadPage: (keyword, page, options) => MissAvNetwork().search(keyword, page),
  ),
  comicPageBuilder: (_, id, cover) => MissAvVideoPage(id: id, cover: cover),
  comicTileBuilderOverride: (_, comic, options) => _MissAvTile(
    comic: comic as MissAvVideoBrief,
    addonMenuOptions: options,
  ),
  idMatcher: RegExp(
      r'^https://(?:www\.)?missav\.ai/(?:[a-z]{2}/)?(?!(?:search|login|register|favorites|favorite|account|new-releases|most-popular)(?:/|$))[A-Za-z0-9][A-Za-z0-9_-]{2,80}/?$'),
  matchBriefIdReg: r'missav\.ai/(?:[a-z]{2}/)?([A-Za-z0-9][A-Za-z0-9_-]{2,80})',
  getThumbnailLoadingConfig: (_) => {
    'headers': {
      'User-Agent': ComicSource.find(missavKey)?.data['userAgent'] is String
          ? ComicSource.find(missavKey)!.data['userAgent'] as String
          : webUA,
      'Referer': '${MissAvNetwork.baseUrl}/',
    },
  },
);

Future<Res<List<MissAvVideoBrief>>> _missavFavorites(int page,
    [String? folder]) {
  final source = ComicSource.find(missavKey);
  if (source == null) {
    return Future.value(const Res.error('Source unavailable'));
  }
  return source.runWithLoginRetry(() => MissAvNetwork().getFavorites(page));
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

  const authenticatedScript = '''(() => {
    if (location.origin !== 'https://missav.ai' ||
        document.readyState === 'loading') return false;
    return !!document.querySelector(
      'a[href*="logout"], form[action*="logout"]');
  })()''';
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
        readAuthentication: () => controller
            .evaluateJavascript(source: authenticatedScript)
            .timeout(const Duration(seconds: 3)),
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
    } catch (error) {
      Log.warning(
          'MissAV', 'Login cookie capture failed: ${error.runtimeType}');
    }
  }

  route = AppPageRoute<void>(
      builder: (_) => AppWebview(
            singlePage: true,
            pageTitle: 'MissAV 登录',
            initialUrl: '${MissAvNetwork.baseUrl}/ja/login',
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

void _missavLogout() {
  MissAvNetwork().logout();
  final source = ComicSource.find(missavKey);
  if (source != null) unawaited(source.saveData());
}

class _MissAvTile extends ComicTile {
  const _MissAvTile({required this.comic, this.addonMenuOptions});

  final MissAvVideoBrief comic;
  @override
  final List<ComicTileMenuOption>? addonMenuOptions;

  @override
  Widget get image => AnimatedImage(
        image: CachedImageProvider(comic.cover, headers: const {
          'User-Agent': webUA,
          'Referer': '${MissAvNetwork.baseUrl}/',
        }),
        fit: BoxFit.cover,
        height: double.infinity,
        width: double.infinity,
        filterQuality: FilterQuality.medium,
      );

  @override
  String get title => comic.title;

  @override
  String get subTitle => comic.id;

  @override
  String get description => comic.info.isNotEmpty ? comic.info : comic.duration;

  @override
  String? get badge => comic.duration.isEmpty ? null : comic.duration;

  @override
  String get comicID => comic.id;

  @override
  FavoriteItem? get favoriteItem => FavoriteItem(
        target: comic.id,
        name: comic.title,
        coverPath: comic.cover,
        author: comic.subTitle,
        type: FavoriteType(missavKey.hashCode),
        tags: const [],
      );

  @override
  void onTap_() {
    App.mainNavigatorKey?.currentContext?.to(
      () => MissAvVideoPage(id: comic.id, cover: comic.cover),
    );
  }
}

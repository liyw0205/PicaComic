import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/app_links.dart';
import 'package:pica_comic/tools/background_service.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'category_page.dart';
import 'downloading_page.dart';
import 'explore_page.dart';
import 'favorites/main_favorites_page.dart';
import 'pre_search_page.dart';
import 'settings/settings_page.dart';
import 'update_dialog.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/update.dart';
import 'me_page.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';

bool _haveClipboardDialog = false;

Future<void> checkClipboard() async {
  try {
    if (appdata.settings[61] == "0") {
      return;
    }
    var data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && canHandle(data!.text!)) {
      await Future.delayed(const Duration(milliseconds: 200));
      if (_haveClipboardDialog) {
        return;
      }
      _haveClipboardDialog = true;
      await showDialog(
        context: App.globalContext!,
        builder: (context) => ContentDialog(
          title: "发现剪切板中的链接".tl,
          content: Text(data.text!),
          actions: [
            TextButton(
              onPressed: () {
                App.globalContext!.pop();
                handleAppLinks(Uri.parse(data.text!));
              },
              child: Text("打开".tl),
            ),
          ],
        ),
      );
    }
  } catch (error, stack) {
    Log.warning(
      'Clipboard',
      'Clipboard link check failed: ${safeNetworkError(error)}\n$stack',
    );
  } finally {
    _haveClipboardDialog = false;
  }
}

class MainPage extends StatefulWidget {
  const MainPage({Key? key}) : super(key: key);

  static MainPageState of(BuildContext context) {
    return context.findAncestorStateOfType<MainPageState>()!;
  }

  @override
  State<MainPage> createState() => MainPageState();
}

class MainPageState extends State<MainPage> {
  GlobalKey<NavigatorState>? _navigatorKey;
  final GlobalKey<NaviPaneState> _naviKey = GlobalKey();
  final GlobalKey<ExplorePageState> _exploreKey = GlobalKey<ExplorePageState>();
  final GlobalKey<AllCategoryPageState> _categoryKey =
      GlobalKey<AllCategoryPageState>();
  String? _explorePageKey;
  String? _categoryPageKey;

  late final NaviObserver _observer;

  NaviObserver get navigationObserver => _observer;

  void to(Widget Function() widget, {bool preventDuplicate = false}) {
    if (preventDuplicate) {
      var page = widget();
      if ("/${page.runtimeType}" == _observer.routes.last.toString()) return;
    }
    App.to(_navigatorKey!.currentContext!, widget);
  }

  void back() {
    _navigatorKey!.currentContext!.pop();
  }

  final _selected = ValueNotifier(appdata.initialTab);

  @override
  void dispose() {
    _selected.dispose();
    super.dispose();
  }

  List<PaneItemShortcut> _exploreShortcuts() {
    final enabled = appdata.appSettings.explorePages
        .where((title) => ComicSource.sources.any(
            (source) => source.explorePages.any((page) => page.title == title)))
        .toList();
    return [
      for (final title in enabled)
        PaneItemShortcut(
            label: title.tl,
            group: _exploreGroup(title) ? 'video' : 'comic',
            onTap: () => _selectExplorePage(title)),
    ];
  }

  bool _exploreGroup(String title) {
    for (final source in ComicSource.sources) {
      if (source.explorePages.any((page) => page.title == title)) {
        return videoSourceKeys.contains(source.key);
      }
    }
    return false;
  }

  List<PaneItemShortcut> _categoryShortcuts() {
    final enabled = appdata.appSettings.categoryPages
        .where((key) => ComicSource.sources
            .any((source) => source.categoryData?.key == key))
        .toList();
    return [
      for (final key in enabled)
        PaneItemShortcut(
            label: _categoryTitle(key).tl,
            group: _categoryGroup(key) ? 'video' : 'comic',
            onTap: () => _selectCategoryPage(key)),
    ];
  }

  bool _categoryGroup(String key) {
    for (final source in ComicSource.sources) {
      if (source.categoryData?.key == key) {
        return videoSourceKeys.contains(source.key);
      }
    }
    return false;
  }

  List<PaneItemShortcut> _favoritesShortcuts() {
    List<String> localFolders = const [];
    try {
      localFolders = LocalFavoritesManager().folderNames;
    } catch (_) {}
    final networkFavorites = <FavoriteData>[
      for (final key in appdata.appSettings.networkFavorites)
        if (getFavoriteDataOrNull(key) case final data?) data,
    ];
    final items = <PaneItemShortcut>[
      for (final data in networkFavorites)
        PaneItemShortcut(
          label: data.title.tl,
          group: 'network',
          onTap: () => _openFavoritesFolder(networkData: data),
        ),
      for (final folder in localFolders)
        PaneItemShortcut(
          label: folder.tl,
          group: 'local',
          onTap: () => _openFavoritesFolder(localFolder: folder),
        ),
    ];
    if (items.isEmpty) {
      items.add(PaneItemShortcut(
        label: '选择收藏夹'.tl,
        group: 'empty',
        onTap: () => _openFavoritesFolder(),
      ));
    }
    return items;
  }

  void _openFavoritesFolder({String? localFolder, FavoriteData? networkData}) {
    final controller = StateController.putIfNotExists<FavoritesPageController>(
        FavoritesPageController());
    controller.selectedComics.clear();
    if (networkData != null) {
      controller.current = networkData.title;
      controller.isNetwork = true;
      controller.networkData = networkData;
      controller.selectingFolder = false;
    } else if (localFolder != null) {
      controller.current = localFolder;
      controller.isNetwork = false;
      controller.selectingFolder = false;
      controller.filterState = null;
      controller.filterLabel = null;
    } else {
      controller.selectingFolder = true;
    }
    controller.update();
    final navi = _naviKey.currentState;
    navi?.selectPage(MainTab.favorites.index);
  }

  String _categoryTitle(String key) {
    for (final source in ComicSource.sources) {
      if (source.categoryData?.key == key) return source.categoryData!.title;
    }
    return key;
  }

  void _selectExplorePage(String key) {
    // initialPageKey is only used when Explore is mounted for the first time.
    if (_exploreKey.currentState == null) _explorePageKey = key;
    final navi = _naviKey.currentState;
    navi?.selectPage(MainTab.explore.index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _exploreKey.currentState?.selectPageKey(key);
    });
  }

  void _selectCategoryPage(String key) {
    // initialPageKey is only used when Category is mounted for the first time.
    if (_categoryKey.currentState == null) _categoryPageKey = key;
    final navi = _naviKey.currentState;
    navi?.selectPage(MainTab.category.index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _categoryKey.currentState?.selectPageKey(key);
    });
  }

  void _login() {
    network.updateProfile().then((res) {
      if (res.error) {
        showToast(message: res.errorMessageWithoutNull);
      } else {
        //检查是否打卡
        if (network.user?.isPunched == false && appdata.settings[6] == "1") {
          if (App.isMobile) {
            unawaited(runBackgroundService());
          } else {
            network.user?.isPunched = true;
            network.punchIn().then((b) {
              if (b) {
                showToast(message: "打卡成功".tl);
                network.user?.exp += 10;
              }
            });
          }
        }
      }
    });
  }

  Future<void> _checkUpdates() async {
    var s = await SharedPreferences.getInstance();
    if (appdata.settings[2] != "1") {
      return;
    }
    var res = await checkUpdateWithThrottle(s, checkUpdate);
    if (res != true) return;
    final release = latestRelease;
    if (!mounted || release == null) return;
    await showReleaseUpdate(context, release,
        onBackup: () => exportDataSetting(context),
        disableCheck: () {
          appdata.settings[2] = "0";
          unawaited(appdata.writeData().catchError((error, stack) {
            Log.warning(
                'MainPage',
                'Failed to persist update setting: '
                    '${safeNetworkError(error)}\n$stack');
          }));
        });
  }

  void _checkDownload() {
    if (downloadManager.downloading.isNotEmpty) {
      Future.delayed(const Duration(microseconds: 500), () {
        if (mounted) {
          showDialog(
            context: context,
            builder: (dialogContext) {
              return AlertDialog(
                title: Text("下载管理器".tl),
                content: Text("继续未完成的下载?".tl),
                actions: [
                  TextButton(onPressed: dialogContext.pop, child: Text("否".tl)),
                  TextButton(
                      onPressed: () {
                        downloadManager.start();
                        dialogContext.pop();
                      },
                      child: Text("是".tl))
                ],
              );
            },
          );
        }
      });
    }
  }

  @override
  void initState() {
    _navigatorKey = GlobalKey();
    App.mainNavigatorKey = _navigatorKey;
    _login();
    unawaited(notifications.requestPermission());
    unawaited(notifications.cancelOrdinaryNotifications());
    unawaited(cleanupOldUpdates().catchError((Object error) {
      Log.warning('Update', 'APK cleanup failed: ${error.runtimeType}');
    }));
    unawaited(_checkUpdates().catchError((error, stack) {
      Log.warning(
        'MainPage',
        'Update check failed: ${safeNetworkError(error)}\n$stack',
      );
    }));
    _checkDownload();

    if (appdata.firstUse[3] == "0") {
      appdata.firstUse[3] = "1";
      unawaited(appdata.writeData().catchError((error, stack) {
        Log.warning(
          'MainPage',
          'Failed to persist first-use state: '
              '${safeNetworkError(error)}\n$stack',
        );
      }));
    }

    unawaited(Future.delayed(
            const Duration(milliseconds: 300), () => Webdav.syncData())
        .then((v) => checkClipboard())
        .catchError((error, stack) {
      Log.warning(
        'MainPage',
        'Startup sync failed: ${safeNetworkError(error)}\n$stack',
      );
    }));
    _observer = NaviObserver();
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return NaviPane(
      key: _naviKey,
      initialPage: _selected.value.index,
      observer: _observer,
      paneItems: [
        PaneItemEntry(
            label: MainTab.me.label.tl,
            icon: Icons.person_outline,
            activeIcon: Icons.person),
        PaneItemEntry(
            label: MainTab.favorites.label.tl,
            icon: Icons.local_activity_outlined,
            activeIcon: Icons.local_activity,
            shortcutsProvider: _favoritesShortcuts),
        PaneItemEntry(
            label: MainTab.explore.label.tl,
            icon: Icons.explore_outlined,
            activeIcon: Icons.explore,
            shortcuts: _exploreShortcuts()),
        PaneItemEntry(
            label: MainTab.category.label.tl,
            icon: Icons.account_tree_outlined,
            activeIcon: Icons.account_tree,
            shortcuts: _categoryShortcuts()),
        PaneItemEntry(
            label: MainTab.settings.label.tl,
            icon: Icons.settings_outlined,
            activeIcon: Icons.settings),
      ],
      paneActions: [
        PaneActionEntry(
            icon: Icons.search,
            label: "搜索".tl,
            onTap: () => to(() => PreSearchPage(), preventDuplicate: true)),
        PaneActionEntry(
            icon: Icons.download_outlined,
            label: "下载".tl,
            onTap: () => openDownloadManager()),
        PaneActionEntry(
            icon: Icons.settings_outlined,
            label: "设置".tl,
            onTap: () => SettingsPage.open(),
            hiddenOnPage: MainTab.settings.index),
      ],
      pageBuilder: (index) {
        return Navigator(
          observers: [_observer],
          key: _navigatorKey,
          onGenerateRoute: (settings) => AppPageRoute(
            preventRebuild: false,
            isRootRoute: true,
            builder: (context) => NaviPaddingWidget(
              child: ValueListenableBuilder(
                valueListenable: _selected,
                builder: (context, tab, _) => MainTabBody(
                  tab: tab,
                  exploreKey: _exploreKey,
                  categoryKey: _categoryKey,
                  explorePageKey: _explorePageKey,
                  categoryPageKey: _categoryPageKey,
                ),
              ),
            ),
          ),
        );
      },
      onPageChange: (index) {
        HapticFeedback.selectionClick();
        _navigatorKey!.currentState?.popUntil((route) => route.isFirst);
        _selected.value = MainTab.values[index];
      },
    );
  }
}

/// Keep Explore's scroll positions and pending loads, but don't start any
/// source requests until Explore is first opened.
class MainTabBody extends StatefulWidget {
  const MainTabBody({
    required this.tab,
    this.exploreKey,
    this.categoryKey,
    this.explorePageKey,
    this.categoryPageKey,
    super.key,
  });

  final MainTab tab;
  final GlobalKey<ExplorePageState>? exploreKey;
  final GlobalKey<AllCategoryPageState>? categoryKey;
  final String? explorePageKey;
  final String? categoryPageKey;

  @override
  State<MainTabBody> createState() => _MainTabBodyState();
}

class _MainTabBodyState extends State<MainTabBody> {
  bool _visitedExplore = false;

  void _updateTabScope() {
    final center = CloudflareChallengeCenter.instance;
    switch (widget.tab) {
      case MainTab.explore:
        final title = widget.exploreKey?.currentState?.currentPageKey;
        String? sourceKey;
        if (title != null) {
          for (final source in ComicSource.sources) {
            if (source.explorePages.any((page) => page.title == title)) {
              sourceKey = source.key;
              break;
            }
          }
        }
        center.setScope(sourceKey == null
            ? CloudflareScope.none
            : CloudflareScope.sources({sourceKey}));
      case MainTab.category:
        final key = widget.categoryKey?.currentState?.currentPageKey;
        center.setScope(key == null
            ? CloudflareScope.none
            : CloudflareScope.sources({key}));
      case MainTab.favorites:
        final controller =
            StateController.findOrNull<FavoritesPageController>();
        final key = controller != null &&
                controller.isNetwork == true &&
                !controller.selectingFolder
            ? controller.networkData?.key
            : null;
        center.setScope(key == null
            ? CloudflareScope.none
            : CloudflareScope.sources({key}));
      case MainTab.me:
      case MainTab.settings:
        center.setScope(CloudflareScope.none);
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateTabScope();
    });
    final exploring = widget.tab == MainTab.explore;
    if (exploring) _visitedExplore = true;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_visitedExplore)
          Visibility(
            visible: exploring,
            maintainState: true,
            child: HeroMode(
              enabled: exploring,
              child: ExplorePage(
                key: widget.exploreKey,
                initialPageKey: widget.explorePageKey,
              ),
            ),
          ),
        switch (widget.tab) {
          MainTab.explore => const SizedBox.shrink(),
          MainTab.category => AllCategoryPage(
              key: widget.categoryKey, initialPageKey: widget.categoryPageKey),
          MainTab.favorites => FavoritesPage(),
          MainTab.me => const MePage(),
          MainTab.settings => const SettingsPage(embedded: true),
        },
      ],
    );
  }
}

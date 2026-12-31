library pica_settings;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_reorderable_grid_view/widgets/reorderable_builder.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/picacg.dart';
import 'package:pica_comic/comic_source/built_in/jm.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import '../reader/comic_reading_page.dart'
    show ChapterTranslationTasksPage, ReaderTranslationTasks;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/main.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/hanime/dio_experiment.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/pages/logs_page.dart';
import 'package:pica_comic/pages/picacg/leave_messages_page.dart';
import 'package:pica_comic/pages/picacg/my_comments_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/atomic_file.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/foundation/comment_snapshots/database.dart'
    show commentSnapshotDatabaseName;
import 'package:url_launcher/url_launcher_string.dart';
import '../../comic_source/comic_source.dart';
import '../../foundation/app.dart';
import '../../foundation/interface_font_manager.dart';
import '../../foundation/local_favorites.dart';
import '../../foundation/read_progress_filter.dart';
import '../../foundation/reader_settings.dart';
import '../../network/download.dart';
import '../../tools/download_residue_cleaner.dart';
import '../../tools/network_connectivity_probe.dart';
import 'source_health_panel.dart';
import '../../network/eh_network/eh_main_network.dart';
import '../../network/eh_network/tag_settings.dart';
import '../../network/eh_network/tag_stack.dart';
import '../../network/http_client.dart';
import '../../network/http_proxy.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/native_curl.dart';
import '../../network/network_logging.dart';
import '../../network/nhentai_network/nhentai_main_network.dart';
import '../../network/nhentai_network/tag_query.dart';
import '../../network/nhentai_network/tag_settings.dart';
import '../../network/res.dart';
import '../../network/update.dart';
import '../update_dialog.dart';
import 'translation_library_page.dart';
import 'history_display_style_setting.dart';
import 'mcp_debug_setting.dart';
import 'comment_snapshot_setting.dart';
import 'read_progress_filter_setting.dart';
import 'interface_font_page.dart';
import 'app_files_page.dart';
import '../../foundation/app_files.dart';
import '../history_page.dart';
import '../image_favorites.dart';
import '../local_library_page.dart';
import '../download_page.dart';
import '../reader/translation_display_dialog.dart';
import '../reader/translation_performance_dialog.dart';
import '../../foundation/page_translation/translation_provider.dart';
import '../../network/webdav.dart';
import '../../tools/background_service.dart';
import '../../tools/debug.dart';
import '../welcome_page.dart';
import 'package:pica_comic/tools/translations.dart';

part "reading_settings.dart";
part "picacg_settings.dart";
part "network_setting.dart";
part "multi_pages_filter.dart";
part "local_favorite_settings.dart";
part "jm_settings.dart";
part "hi_settings.dart";
part "ht_settings.dart";
part "explore_settings.dart";
part "eh_settings.dart";
part "nh_settings.dart";
part "comic_source_settings.dart";
part "blocking_keyword_page.dart";
part "app_settings.dart";
part 'components.dart';
part 'settings_search.dart';

class SettingsPage extends StatefulWidget {
  static void open([int initialPage = -1]) {
    App.globalTo(() => SettingsPage(initialPage: initialPage));
  }

  const SettingsPage({this.initialPage = -1, this.embedded = false, super.key});

  final int initialPage;

  /// Renders the page inside the main navigation pane, which already provides
  /// the page title and the top safe area.
  final bool embedded;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int currentPage = -1;

  ColorScheme get colors => Theme.of(context).colorScheme;

  bool get enableTwoViews => !UiMode.m1(context);

  final categories = settingsSearchCategories;

  final icons = <IconData>[
    Icons.explore,
    Icons.source,
    Icons.book,
    Icons.color_lens,
    Icons.collections_bookmark_rounded,
    Icons.storage_outlined,
    Icons.apps,
    Icons.public,
    Icons.info
  ];

  double offset = 0;

  final _settingsSearchController = TextEditingController();
  String _settingsSearchQuery = "";
  int _settingsSearchGeneration = 0;

  late final HorizontalDragGestureRecognizer gestureRecognizer;

  @override
  void initState() {
    ReaderSettings.instance.addListener(_refreshSettingsSearch);
    currentPage = widget.initialPage;
    gestureRecognizer = HorizontalDragGestureRecognizer(debugOwner: this)
      ..onUpdate = ((details) => setState(() => offset += details.delta.dx))
      ..onEnd = (details) async {
        if (details.velocity.pixelsPerSecond.dx.abs() > 1 &&
            details.velocity.pixelsPerSecond.dx >= 0) {
          setState(() {
            Future.delayed(const Duration(milliseconds: 300), () => offset = 0);
            currentPage = -1;
          });
        } else if (offset > MediaQuery.of(context).size.width / 2) {
          setState(() {
            Future.delayed(const Duration(milliseconds: 300), () => offset = 0);
            currentPage = -1;
          });
        } else {
          int i = 10;
          while (offset != 0) {
            setState(() {
              offset -= i;
              i *= 10;
              if (offset < 0) {
                offset = 0;
              }
            });
            await Future.delayed(const Duration(milliseconds: 10));
          }
        }
      }
      ..onCancel = () async {
        int i = 10;
        while (offset != 0) {
          setState(() {
            offset -= i;
            i *= 10;
            if (offset < 0) {
              offset = 0;
            }
          });
          await Future.delayed(const Duration(milliseconds: 10));
        }
      };
    super.initState();
  }

  @override
  void dispose() {
    ReaderSettings.instance.removeListener(_refreshSettingsSearch);
    gestureRecognizer.dispose();
    _settingsSearchController.dispose();
    App.temporaryDisablePopGesture = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // System back returns to the category list first; only a pop from the
    // category list leaves the settings route.
    return PopScope(
      canPop: currentPage == -1,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || currentPage == -1) return;
        setState(() => currentPage = -1);
      },
      child: Material(
        child: buildBody(),
      ),
    );
  }

  Widget buildBody() {
    if (enableTwoViews) {
      return Row(
        children: [
          SizedBox(
            width: 320,
            height: double.infinity,
            child: buildLeft(),
          ),
          Container(
            height: double.infinity,
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: context.colorScheme.outlineVariant,
                  width: 0.6,
                ),
              ),
            ),
          ),
          Expanded(child: buildRight())
        ],
      );
    } else {
      return Stack(
        children: [
          Positioned.fill(child: buildLeft()),
          Positioned(
            left: offset,
            top: 0,
            bottom: 0,
            width: MediaQuery.of(context).size.width,
            child: Listener(
              onPointerDown: handlePointerDown,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                reverseDuration: const Duration(milliseconds: 300),
                switchInCurve: Curves.fastOutSlowIn,
                switchOutCurve: Curves.fastOutSlowIn,
                transitionBuilder: (child, animation) {
                  var tween = Tween<Offset>(
                      begin: const Offset(1, 0), end: const Offset(0, 0));

                  return SlideTransition(
                    position: tween.animate(animation),
                    child: child,
                  );
                },
                child: currentPage == -1
                    ? const SizedBox(
                        key: Key("1"),
                      )
                    : buildRight(),
              ),
            ),
          )
        ],
      );
    }
  }

  void handlePointerDown(PointerDownEvent event) {
    if (event.position.dx < 20) {
      gestureRecognizer.addPointer(event);
    }
  }

  Widget buildLeft() {
    return Material(
      child: Column(
        children: [
          if (widget.embedded)
            const SizedBox(height: 8)
          else ...[
            SizedBox(
              height: MediaQuery.of(context).padding.top,
            ),
            SizedBox(
              height: 56,
              child: Row(children: [
                const SizedBox(
                  width: 8,
                ),
                Tooltip(
                  message: "Back",
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => App.globalBack(),
                  ),
                ),
                const SizedBox(
                  width: 24,
                ),
                Expanded(
                  child: Text(
                    "设置".tl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                )
              ]),
            ),
            const SizedBox(
              height: 4,
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: TextField(
              key: const ValueKey("settings-search-field"),
              controller: _settingsSearchController,
              onChanged: (value) =>
                  setState(() => _settingsSearchQuery = value),
              decoration: InputDecoration(
                hintText: "搜索设置".tl,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _settingsSearchQuery.trim().isEmpty
                    ? null
                    : IconButton(
                        tooltip: "清除".tl,
                        onPressed: () {
                          _settingsSearchController.clear();
                          setState(() => _settingsSearchQuery = "");
                        },
                        icon: const Icon(Icons.close),
                      ),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: _settingsSearchQuery.trim().isEmpty
                ? buildCategories()
                : _buildSettingsSearchResults(
                    context, _settingsSearchQuery, _openSettingsSearchResult),
          )
        ],
      ),
    );
  }

  Widget buildCategories() {
    Widget buildItem(String name, int id) {
      final bool selected = id == currentPage;

      Widget content = AnimatedContainer(
        key: ValueKey(id),
        duration: const Duration(milliseconds: 300),
        width: double.infinity,
        height: 48,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        decoration: BoxDecoration(
            color: selected ? colors.primaryContainer : null,
            borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          Icon(icons[id]),
          const SizedBox(
            width: 16,
          ),
          Expanded(
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (selected) const Icon(Icons.arrow_right)
        ]),
      );

      return Padding(
        padding: enableTwoViews
            ? const EdgeInsets.fromLTRB(16, 0, 16, 0)
            : EdgeInsets.zero,
        child: InkWell(
          onTap: () => setState(() => currentPage = id),
          borderRadius: BorderRadius.circular(16),
          child: content,
        ).paddingVertical(4),
      );
    }

    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: categories.length,
      itemBuilder: (context, index) => buildItem(categories[index].tl, index),
    );
  }

  Widget buildReadingSettings() {
    return const Placeholder();
  }

  Widget buildAppearanceSettings() => Column(
        children: [
          _SettingsGroup(
            '语言与界面',
            [
              ListTile(
                title: Text("语言".tl),
                leading: const Icon(Icons.language),
                trailing: Select(
                  initialValue:
                      ["", "cn", "tw", "en"].indexOf(appdata.settings[50]),
                  values: ["跟随系统".tl, "中文(简体)", "中文(繁體)", "English"],
                  onChange: (value) {
                    appdata.settings[50] = ["", "cn", "tw", "en"][value];
                    appdata.updateSettings();
                    MyApp.updater?.call();
                  },
                ),
              ),
              const HistoryDisplayStyleSetting(),
              AnimatedBuilder(
                animation: InterfaceFontManager.instance,
                builder: (context, _) {
                  final manager = InterfaceFontManager.instance;
                  final name = manager.activeFontName;
                  final unavailable =
                      manager.selectedFontId.isNotEmpty && name == null;
                  return ListTile(
                    key: const ValueKey('settings-interface-font'),
                    leading: const Icon(Icons.font_download_outlined),
                    title: Text("界面字体".tl),
                    subtitle: Text(unavailable
                        ? "所选字体不可用，当前使用系统字体".tl
                        : name ?? "系统字体".tl),
                    trailing: const Icon(Icons.arrow_right),
                    onTap: () => context.to(() => InterfaceFontPage()),
                  );
                },
              ),
            ],
          ),
          _SettingsGroup(
            '主题与显示',
            [
              ListTile(
                leading: const Icon(Icons.color_lens),
                title: Text("主题选择".tl),
                trailing: Select(
                  initialValue: int.parse(appdata.settings[27]),
                  values: const [
                    "dynamic",
                    "red",
                    "pink",
                    "purple",
                    "indigo",
                    "blue",
                    "cyan",
                    "teal",
                    "green",
                    "lime",
                    "yellow",
                    "amber",
                    "orange",
                  ],
                  onChange: (i) {
                    appdata.settings[27] = i.toString();
                    appdata.updateSettings();
                    MyApp.updater?.call();
                  },
                  width: 140,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.dark_mode),
                title: Text("深色模式".tl),
                trailing: Select(
                  initialValue: int.parse(appdata.settings[32]),
                  values: ["跟随系统".tl, "禁用".tl, "启用".tl],
                  onChange: (i) {
                    appdata.settings[32] = i.toString();
                    appdata.updateSettings();
                    MyApp.updater?.call();
                  },
                  width: 140,
                ),
              ),
              if (appdata.settings[32] == "0" || appdata.settings[32] == "2")
                ListTile(
                  leading: const Icon(Icons.remove_red_eye),
                  title: Text("纯黑色模式".tl),
                  trailing: Switch(
                    value: appdata.settings[84] == "1",
                    onChanged: (i) {
                      setState(() {
                        appdata.settings[84] = i ? "1" : "0";
                      });
                      appdata.updateSettings();
                      MyApp.updater?.call();
                    },
                  ),
                ),
              if (App.isAndroid)
                ListTile(
                  leading: const Icon(Icons.smart_screen_outlined),
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: Text("高刷新率模式".tl)),
                      const SizedBox(
                        width: 2,
                      ),
                      InkWell(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(18)),
                        onTap: () => showDialogMessage(context, "高刷新率模式".tl,
                            "${"尝试强制设置高刷新率".tl}\n${"可能不起作用".tl}"),
                        child: const Icon(
                          Icons.info_outline,
                          size: 18,
                        ),
                      )
                    ],
                  ),
                  trailing: Switch(
                    value: appdata.settings[38] == "1",
                    onChanged: (b) {
                      setState(() {
                        appdata.settings[38] = b ? "1" : "0";
                      });
                      appdata.updateSettings();
                      if (b) {
                        try {
                          FlutterDisplayMode.setHighRefreshRate();
                        } catch (e) {
                          // ignore
                        }
                      } else {
                        try {
                          FlutterDisplayMode.setLowRefreshRate();
                        } catch (e) {
                          // ignore
                        }
                      }
                    },
                  ),
                ),
            ],
          ),
        ],
      );

  void _openAppFiles() {
    final downloadPath = DownloadManager.cache?.path;
    void openSettings(int page) {
      context.to(() => SettingsPage(initialPage: page));
    }

    context.to(() => AppFilesManagerPage(
          roots: [
            AppFileRoot(AppFileArea.data, App.dataPath),
            AppFileRoot(AppFileArea.cache, App.cachePath),
            if (downloadPath != null)
              AppFileRoot(AppFileArea.downloads, downloadPath),
          ],
          onManage: (owner) {
            switch (owner) {
              case AppFileOwner.settings:
                openSettings(6);
              case AppFileOwner.cache:
              case AppFileOwner.comments:
                openSettings(5);
              case AppFileOwner.network:
                openSettings(7);
              case AppFileOwner.sources:
                openSettings(1);
              case AppFileOwner.favorites:
                openSettings(4);
              case AppFileOwner.history:
                context.to(() => const HistoryPage());
              case AppFileOwner.localLibrary:
                context.to(() => const LocalLibraryPage());
              case AppFileOwner.translations:
                context.to(() => const TranslationLibraryPage());
              case AppFileOwner.translationTasks:
                if (ReaderTranslationTasks.available) {
                  context.to(() => const ChapterTranslationTasksPage());
                } else {
                  openSettings(2);
                }
              case AppFileOwner.fonts:
                context.to(() => InterfaceFontPage());
              case AppFileOwner.logs:
                context.to(() => const LogsPage());
              case AppFileOwner.images:
                context.to(() => const ImageFavoritesPage());
              case AppFileOwner.downloads:
                context.to(() => const DownloadPage());
            }
          },
        ));
  }

  Widget buildDataManagementSettings() {
    return Column(
      children: [
        _SettingsGroup(
          '备份与同步',
          [
            ListTile(
              leading: const Icon(Icons.cloud_sync_outlined),
              title: Text("WebDAV 数据同步".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => syncDataSettings(context),
            ),
            ListTile(
              leading: const Icon(Icons.sim_card_download),
              title: Text("导出用户数据".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => exportDataSetting(context),
            ),
            ListTile(
              leading: const Icon(Icons.data_object),
              title: Text("导入用户数据".tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => importDataSetting(context),
            ),
          ],
        ),
        _SettingsGroup(
          '文件与缓存',
          [
            const CommentSnapshotSetting(),
            ListTile(
              leading: const Icon(Icons.folder_open),
              title: Text('应用文件'.tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: _openAppFiles,
            ),
            ListTile(
              leading: const Icon(Icons.sd_storage_outlined),
              title: Text("缓存大小限制".tl),
              subtitle: Text(
                  '${bytesLengthToReadableSize(CacheManager().currentSize)}'
                  ' / '
                  '${bytesLengthToReadableSize(CacheManager().limitSize)}'),
              onTap: setCacheLimit,
              trailing: const Icon(Icons.arrow_right),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text("清除缓存".tl),
              onTap: () {
                CacheManager().clear().then((value) {
                  if (mounted) {
                    setState(() {});
                  }
                });
              },
            ),
          ],
        ),
        const DownloadQueuePanel(),
        _SettingsGroup(
            '危险操作',
            [
              ListTile(
                leading: Icon(Icons.delete_forever, color: colors.error),
                title: Text("删除所有数据".tl, style: TextStyle(color: colors.error)),
                trailing: const Icon(Icons.arrow_right),
                onTap: () => clearUserData(context),
              ),
            ],
            danger: true),
      ],
    );
  }

  Widget buildAppSettings() {
    return Column(
      children: [
        _SettingsGroup(
          '应用更新',
          [
            ListTile(
              leading: const Icon(Icons.update),
              title: Text("检查更新".tl),
              subtitle: Text("${"当前:".tl} $appVersion"),
              onTap: () {
                findUpdate(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: Text('版本历史'.tl),
              onTap: () => context.to(() => const ReleaseHistoryPage()),
            ),
            SwitchSetting(
              title: "启动时检查更新".tl,
              settingsIndex: 2,
              icon: const Icon(Icons.security_update),
            ),
          ],
        ),
        _SettingsGroup(
          '隐私与安全',
          [
            if (App.isAndroid)
              ListTile(
                leading: const Icon(Icons.screenshot),
                title: Text("阻止屏幕截图".tl),
                subtitle: Text("需要重启App以应用更改".tl),
                trailing: Switch(
                  value: appdata.settings[12] == "1",
                  onChanged: (b) {
                    b ? appdata.settings[12] = "1" : appdata.settings[12] = "0";
                    setState(() {});
                    appdata.writeData();
                  },
                ),
              ),
            SwitchSetting(
              title: "需要身份验证".tl,
              subTitle: "如果系统中未设置任何认证方法请勿开启".tl,
              settingsIndex: 13,
              icon: const Icon(Icons.security),
            ),
          ],
        ),
        _SettingsGroup(
          '系统集成',
          [
            if (App.isAndroid)
              ListTile(
                title: Text("应用链接".tl),
                subtitle: Text("在系统设置中管理APP支持的链接".tl),
                leading: const Icon(Icons.link),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  const MethodChannel("pica_comic/settings")
                      .invokeMethod("link");
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget buildAbout() {
    return Column(
      children: [
        SizedBox(
          height: 130,
          width: double.infinity,
          child: Center(
            child: Container(
              width: 156,
              height: 156,
              decoration:
                  BoxDecoration(borderRadius: BorderRadius.circular(20)),
              child: const Image(
                image: AssetImage("images/app_icon_no_bg.png"),
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ),
        const Text(
          "V$appVersion",
          style: TextStyle(fontSize: 16),
        ),
        Text("Pica Comic是一个完全免费的漫画阅读APP".tl),
        Text("仅用于学习交流".tl),
        const SizedBox(
          height: 16,
        ),
        _SettingsGroup(
          '项目与反馈',
          [
            ListTile(
              leading: const Icon(Icons.code),
              title: Text("项目地址".tl),
              onTap: () => launchUrlString(
                  "https://github.com/liyw0205/PicaComic",
                  mode: LaunchMode.externalApplication),
              trailing: const Icon(Icons.open_in_new),
            ),
            ListTile(
              leading: const Icon(Icons.comment_outlined),
              title: Text("问题反馈 (Github)".tl),
              onTap: () => launchUrlString(
                  "https://github.com/liyw0205/PicaComic/issues",
                  mode: LaunchMode.externalApplication),
              trailing: const Icon(Icons.open_in_new),
            ),
          ],
        ),
      ],
    );
  }

  void _refreshSettingsSearch() {
    if (mounted) {
      setState(() {});
    }
  }

  void _openSettingsSearchResult(SettingsSearchEntry selected) {
    final candidates = searchSettings(selected.title);
    final entry = candidates
        .where((entry) =>
            entry.category == selected.category &&
            entry.id == selected.id &&
            entry.section == selected.section &&
            entry.title == selected.title &&
            entry.targetKey == selected.targetKey &&
            entry.occurrence == selected.occurrence)
        .firstOrNull;
    if (entry == null) {
      _refreshSettingsSearch();
      return;
    }
    final generation = ++_settingsSearchGeneration;
    FocusScope.of(context).unfocus();
    setState(() => currentPage = entry.category);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _settingsSearchGeneration ||
          currentPage != entry.category ||
          ModalRoute.of(context)?.isActive == false) {
        return;
      }
      final pageKey = ValueKey("settings-page-body-${entry.category}");
      Element? pageElement;
      void findPage(Element element) {
        if (element.widget.key == pageKey) {
          pageElement = element;
          return;
        }
        element.visitChildElements(findPage);
      }

      context.visitChildElements(findPage);
      final root = pageElement;
      if (root == null) {
        showToast(message: "无法定位设置项".tl);
        return;
      }

      final target = findSettingsSearchTarget(root, entry);
      if (target == null) {
        showToast(message: "无法定位设置项".tl);
        return;
      }
      unawaited(Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 250),
        alignment: 0.16,
      ));
    });
  }

  Widget buildRight() {
    final Widget body = switch (currentPage) {
      -1 => const SizedBox(),
      0 => buildExploreSettings(context, false),
      1 => const ComicSourceSettings(),
      2 => const ReadingSettings(false),
      3 => buildAppearanceSettings(),
      4 => const LocalFavoritesSettings(),
      5 => buildDataManagementSettings(),
      6 => buildAppSettings(),
      7 => const NetworkSettings(),
      8 => buildAbout(),
      _ => throw UnimplementedError()
    };

    if (currentPage != -1) {
      return Material(
        child: CustomScrollView(
          primary: false,
          slivers: [
            SliverAppBar(
                title: Text(categories[currentPage].tl),
                automaticallyImplyLeading: false,
                pinned: true,
                scrolledUnderElevation: enableTwoViews ? 0 : null,
                leading: enableTwoViews
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.arrow_back),
                        onPressed: () => setState(() => currentPage = -1),
                      )),
            SliverToBoxAdapter(
              child: KeyedSubtree(
                key: ValueKey("settings-page-body-$currentPage"),
                child: SafeArea(top: false, child: body),
              ),
            )
          ],
        ),
      );
    }

    return body;
  }
}

Future<void> showDownloadQueueSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (_) => const SafeArea(
        child: SingleChildScrollView(child: DownloadQueuePanel())),
  );
}

class DownloadQueuePanel extends StatelessWidget {
  const DownloadQueuePanel({super.key});

  static const choices = ['1', '2', '4', '6', '8', '16'];
  // Multiple panels can be mounted while the manager overlays settings.
  static final _revision = ValueNotifier<int>(0);

  void _save(int index, String value) {
    appdata.settings[index] = value;
    _revision.value++;
    unawaited(appdata.updateSettings());
  }

  Future<void> _cleanDownloadResidues(BuildContext context) async {
    final manager = DownloadManager();
    final downloadPath = manager.path;
    if (downloadPath == null) {
      showToast(message: '下载目录尚未初始化'.tl);
      return;
    }
    final activeDirs = <String>{
      for (final item in manager.downloading)
        if (item.path.isNotEmpty) item.path,
    };
    final report = await DownloadResidueCleaner.scan(
      root: Directory(downloadPath),
      activeTaskDirectories: activeDirs,
    );
    if (!context.mounted) return;
    if (report.isEmpty) {
      showToast(message: '没有可清理的下载残留'.tl);
      return;
    }
    showConfirmDialog(context, '清理下载残留'.tl,
        '发现 ${report.fileCount} 个残留文件，约 ${bytesLengthToReadableSize(report.totalBytes)}。是否清理？',
        () {
      unawaited(DownloadResidueCleaner.clean(report).then((count) {
        showToast(message: '已清理 $count 个残留文件'.tl);
      }));
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: _revision,
        builder: (context, _, __) => _SettingsGroup(
          '下载与队列',
          [
            if (App.isDesktop || App.isAndroid)
              ListTile(
                leading: const Icon(Icons.folder),
                title: Text("设置下载目录".tl),
                trailing: const Icon(Icons.arrow_right),
                onTap: () => unawaited(setDownloadFolder()),
              ),
            ListTile(
              title: Text("下载并行".tl),
              leading: const Icon(Icons.download),
              trailing: Select(
                initialValue: choices.indexOf(appdata.settings[79]),
                values: choices,
                onChange: (value) {
                  _save(79, choices[value]);
                },
              ),
            ),
            SwitchListTile(
              key: const Key('download-wifi-only'),
              title: Text('仅在 Wi-Fi 下下载'.tl),
              subtitle: Text('离开 Wi-Fi 时自动暂停下载队列，回到 Wi-Fi 后手动继续'.tl),
              value:
                  appdata.settings.length > 112 && appdata.settings[112] == '1',
              onChanged: (value) {
                _save(112, value ? '1' : '0');
              },
            ),
            SwitchListTile(
              key: const Key('download-continue-on-item-error'),
              title: Text('单个下载失败不暂停队列'.tl),
              subtitle: Text('某个任务下载失败时跳过它并继续后面的任务'.tl),
              value: appdata.settings.length <= 111 ||
                  appdata.settings[111] != '0',
              onChanged: (value) {
                _save(111, value ? '1' : '0');
              },
            ),
            ListTile(
              key: const Key('clean-download-residue'),
              leading: const Icon(Icons.cleaning_services_outlined),
              title: Text('清理下载残留'.tl),
              subtitle: Text('清理暂停或旧下载遗留的分片和临时文件'.tl),
              onTap: () => unawaited(_cleanDownloadResidues(context)),
            ),
          ],
        ),
      );
}

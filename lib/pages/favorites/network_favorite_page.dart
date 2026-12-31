import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'network_search_page.dart';
import 'random_favorite.dart';

class NetworkFavoritePage extends StatelessWidget {
  const NetworkFavoritePage(this.data,
      {super.key,
      this.initialFolderKey,
      this.initialFolderTitle,
      this.onFolderChanged})
      : _useOverride = true;

  const NetworkFavoritePage.content(this.data,
      {super.key,
      this.initialFolderKey,
      this.initialFolderTitle,
      this.onFolderChanged})
      : _useOverride = false;

  final FavoriteData data;
  final bool _useOverride;

  final String? initialFolderKey;
  final String? initialFolderTitle;
  final void Function(String? key, String? title)? onFolderChanged;

  String get _sourceKey {
    for (final source in ComicSource.sources) {
      if (identical(source.favoriteData, data)) return source.key;
    }
    return data.key;
  }

  @override
  Widget build(BuildContext context) {
    if (_useOverride && data.overridePageBuilder != null) {
      return CloudflareScopeMarker.sources(
        {_sourceKey},
        child: data.overridePageBuilder!(context),
      );
    }
    return CloudflareScopeMarker.sources(
      {_sourceKey},
      child: data.multiFolder
          ? _MultiFolderFavoritesPage(
              data,
              initialFolderKey: initialFolderKey,
              initialFolderTitle: initialFolderTitle,
              onFolderChanged: onFolderChanged,
            )
          : _NormalFavoritePage(data),
    );
  }
}

abstract class _FavoriteComicsPage extends ComicsPage<BaseComic> {
  const _FavoriteComicsPage({super.key});

  @override
  bool get filterReadProgress => false;

  FavoriteData get data;
  String? get folderID => null;

  @override
  Widget buildEmptyView(BuildContext context) => Center(child: Text('暂无收藏'.tl));

  @override
  String get sourceKey {
    for (final source in ComicSource.sources) {
      if (identical(source.favoriteData, data)) return source.key;
    }
    return data.key;
  }

  @override
  Widget get header => SliverToBoxAdapter(
        child: Builder(builder: (context) {
          return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (leading != null)
              Row(mainAxisSize: MainAxisSize.min, children: [
                leading!,
                const SizedBox(width: 4),
                if (headerTitle != null)
                  Text(
                    headerTitle!,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w500),
                  ),
                const SizedBox(width: 8),
              ]),
            const Spacer(),
            ...favoriteHeaderActions(context),
          ]);
        }),
      );

  /// Optional header-leading widget (used by folder pages shown in place).
  Widget? get leading => null;

  /// Folder name shown beside the inline back button.
  String? get headerTitle => null;

  List<Widget> favoriteHeaderActions(BuildContext context) {
    final logic =
        StateController.findOrNull<ComicsPageLogic<BaseComic>>(tag: tag);
    final pages = logic?.dividedComics?.values ?? const <List<BaseComic>>[];
    final loaded = logic?.comics ?? const <BaseComic>[];
    return [
      IconButton(
        tooltip: '搜索当前收藏夹'.tl,
        icon: const Icon(Icons.search),
        onPressed: () => context.to(() => NetworkFavoriteSearchPage(
            data, sourceKey, title ?? data.title,
            folderId: folderID)),
      ),
      IconButton(
        tooltip: '从已加载的收藏随机打开'.tl,
        icon: const Icon(Icons.shuffle),
        onPressed: loaded.isEmpty && !pages.any((page) => page.isNotEmpty)
            ? null
            : () => openRandomFavorite(
                context,
                networkFavoritePicks(sourceKey,
                    loaded.followedBy(pages.expand((page) => page)))),
      ),
    ];
  }
}

class _NormalFavoritePage extends _FavoriteComicsPage {
  const _NormalFavoritePage(this.data);

  @override
  final FavoriteData data;

  @override
  Future<Res<List<BaseComic>>> getComics(int i) {
    return data.loadComic(i);
  }

  @override
  String? get tag => "Network Comics Page: ${data.title}";

  @override
  String? get title => null;

  @override
  List<ComicTileMenuOption>? get addonMenuOptions {
    return [
      if (data.addOrDelFavorite != null)
        ComicTileMenuOption(
          "取消收藏".tl,
          Icons.playlist_remove_outlined,
          (id) {
            if (id == null) return;
            var dialog = showLoadingDialog(App.globalContext!);
            data.addOrDelFavorite!(id, "0", false).then((res) {
              dialog.close();
              if (res.error) {
                showToast(message: res.errorMessage!);
              } else {
                refresh();
              }
            });
          },
        )
    ];
  }
}

class _MultiFolderFavoritesPage extends StatefulWidget {
  const _MultiFolderFavoritesPage(this.data,
      {this.initialFolderKey, this.initialFolderTitle, this.onFolderChanged});

  final FavoriteData data;
  final String? initialFolderKey;
  final String? initialFolderTitle;
  final void Function(String? key, String? title)? onFolderChanged;

  @override
  State<_MultiFolderFavoritesPage> createState() =>
      _MultiFolderFavoritesPageState();
}

class _MultiFolderFavoritesPageState extends State<_MultiFolderFavoritesPage> {
  bool _loading = true;
  bool _loadingRequest = false;

  String? _errorMessage;

  Map<String, String>? folders;

  String? _folderKey;
  String? _folderTitle;

  @override
  void initState() {
    super.initState();
    _folderKey = widget.initialFolderKey;
    _folderTitle = widget.initialFolderTitle;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(loadPage());
    });
  }

  @override
  void didUpdateWidget(covariant _MultiFolderFavoritesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Picking the source again clears its folder selection so the folder list
    // is shown instead of the previously opened folder.
    if (_folderKey != null &&
        widget.initialFolderKey != oldWidget.initialFolderKey &&
        widget.initialFolderKey == null) {
      _folderKey = null;
      _folderTitle = null;
    }
  }

  Future<void> loadPage() async {
    if (_loadingRequest) return;
    _loadingRequest = true;
    try {
      var res = await widget.data.loadFolders!();
      if (!mounted) return;
      if (res.error) {
        setState(() {
          _loading = false;
          _errorMessage = res.errorMessage;
        });
      } else {
        setState(() {
          _loading = false;
          _errorMessage = null;
          folders = res.data;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = safeNetworkError(error);
      });
    } finally {
      _loadingRequest = false;
    }
  }

  void _reloadFolders() {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    unawaited(loadPage());
  }

  void openFolder(String key, String title) {
    setState(() {
      _folderKey = key;
      _folderTitle = title;
    });
    widget.onFolderChanged?.call(key, title);
  }

  void closeFolder() {
    setState(() {
      _folderKey = null;
      _folderTitle = null;
    });
    widget.onFolderChanged?.call(null, null);
  }

  @override
  Widget build(BuildContext context) {
    if (_folderKey != null && _folderTitle != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) closeFolder();
        },
        child: _FavoriteFolder(
          widget.data,
          _folderKey!,
          _folderTitle!,
          key: ValueKey('network-folder-${widget.data.key}-$_folderKey'),
          onBack: closeFolder,
        ),
      );
    }
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    } else if (_errorMessage != null) {
      return NetworkError(
        message: _errorMessage!,
        withAppbar: false,
        retry: _reloadFolders,
      );
    } else {
      var length = folders!.length;
      if (widget.data.allFavoritesId != null) length++;
      final keys = folders!.keys.toList();

      return SmoothCustomScrollView(
        slivers: [
          SliverGridViewWithFixedItemHeight(
            delegate:
                SliverChildBuilderDelegate(childCount: length, (context, i) {
              if (widget.data.allFavoritesId != null) {
                if (i == 0) {
                  return _FolderTile(
                      name: "全部".tl,
                      onTap: () =>
                          openFolder(widget.data.allFavoritesId!, "全部".tl));
                } else {
                  i--;
                  return _FolderTile(
                    name: folders![keys[i]]!,
                    onTap: () => openFolder(keys[i], folders![keys[i]]!),
                    deleteFolder: widget.data.deleteFolder == null
                        ? null
                        : () => widget.data.deleteFolder!(keys[i]),
                    updateState: _reloadFolders,
                  );
                }
              } else {
                return _FolderTile(
                  name: folders![keys[i]]!,
                  onTap: () => openFolder(keys[i], folders![keys[i]]!),
                  deleteFolder: widget.data.deleteFolder == null
                      ? null
                      : () => widget.data.deleteFolder!(keys[i]),
                  updateState: _reloadFolders,
                );
              }
            }),
            maxCrossAxisExtent: 450,
            itemHeight: 64,
          ),
          if (widget.data.addFolder != null)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 60,
                width: double.infinity,
                child: Center(
                  child: TextButton(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text("创建收藏夹".tl),
                        const Icon(
                          Icons.add,
                          size: 18,
                        ),
                      ],
                    ),
                    onPressed: () {
                      showDialog(
                          context: context,
                          builder: (context) {
                            return _CreateFolderDialog(
                                widget.data, _reloadFolders);
                          });
                    },
                  ),
                ),
              ),
            )
        ],
      );
    }
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile(
      {required this.name,
      required this.onTap,
      this.deleteFolder,
      this.updateState});

  final String name;

  final Future<Res<bool>> Function()? deleteFolder;

  final void Function()? updateState;

  final void Function() onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      child: InkWell(
        onTap: onTap,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
          child: Row(
            children: [
              const SizedBox(
                width: 16,
              ),
              Icon(
                Icons.folder,
                size: 35,
                color: Theme.of(context).colorScheme.secondary,
              ),
              const SizedBox(
                width: 16,
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    name,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w500),
                  ),
                ),
              ),
              if (deleteFolder != null)
                IconButton(
                  icon: const Icon(Icons.delete_forever_outlined),
                  onPressed: () => onDeleteFolder(context),
                )
              else
                const Icon(Icons.arrow_right),
              if (deleteFolder == null)
                const SizedBox(
                  width: 8,
                )
            ],
          ),
        ),
      ),
    );
  }

  void onDeleteFolder(BuildContext context) {
    showDialog(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: Text("确认删除".tl),
            content: Text("要删除这个收藏夹吗".tl),
            actions: [
              TextButton(
                  onPressed: () => App.globalBack(), child: Text("取消".tl)),
              TextButton(
                  onPressed: () async {
                    context.pop();
                    showToast(message: "正在删除收藏夹".tl);
                    Res<bool> res;
                    try {
                      res = await deleteFolder!();
                    } catch (error) {
                      showToast(message: safeNetworkError(error));
                      return;
                    }
                    showToast(
                        message: res.error ? res.errorMessage! : "删除成功".tl);
                    if (!res.error) {
                      updateState?.call();
                    } else {
                      showToast(
                          message: res.error ? res.errorMessage! : "删除失败".tl);
                    }
                  },
                  child: Text("确认".tl)),
            ],
          );
        });
  }
}

class _CreateFolderDialog extends StatefulWidget {
  const _CreateFolderDialog(this.data, this.updateState);

  final FavoriteData data;

  final void Function() updateState;

  @override
  State<_CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<_CreateFolderDialog> {
  var controller = TextEditingController();
  var focusNode = FocusNode();
  bool loading = false;

  Future<void> _submit() async {
    if (loading) return;
    setState(() {
      loading = true;
    });
    try {
      final result = await widget.data.addFolder!(controller.text);
      if (!mounted) return;
      if (result.error) {
        showToast(message: result.errorMessage!);
        setState(() {
          loading = false;
        });
      } else {
        context.pop();
        showToast(message: "成功创建".tl);
        widget.updateState();
      }
    } catch (error) {
      if (!mounted) return;
      showToast(message: safeNetworkError(error));
      setState(() {
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    focusNode.requestFocus();
    return SimpleDialog(
      title: Text("创建收藏夹".tl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "名称".tl,
            ),
          ),
        ),
        const SizedBox(
          width: 200,
          height: 10,
        ),
        if (loading)
          const SizedBox(
            child: Center(
              child: CircularProgressIndicator(),
            ),
          )
        else
          SizedBox(
              height: 35,
              child: Center(
                child: TextButton(
                    onPressed: () => unawaited(_submit()),
                    child: Text("提交".tl)),
              ))
      ],
    );
  }
}

class _FavoriteFolder extends _FavoriteComicsPage {
  const _FavoriteFolder(this.data, this.folderID, this.folderTitle,
      {super.key, this.onBack});

  /// Set when the folder is shown inside the favorites tab; the header row
  /// then offers a back arrow that returns to the folder list in place.
  final VoidCallback? onBack;

  @override
  final FavoriteData data;

  @override
  final String folderID;

  final String folderTitle;

  @override
  String? get title => onBack == null ? folderTitle : null;

  @override
  String? get headerTitle => onBack == null ? null : folderTitle;

  @override
  Future<Res<List<BaseComic>>> getComics(int i) {
    return data.loadComic(i, folderID);
  }

  @override
  String? get tag => "Favorites Folder ${data.key} $folderID";

  @override
  Widget? get leading => onBack == null
      ? null
      : IconButton(
          tooltip: '返回收藏夹列表'.tl,
          icon: const Icon(Icons.arrow_back),
          onPressed: onBack,
        );
}

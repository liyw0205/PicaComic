part of pica_settings;

class ComicSourceSettings extends StatefulWidget {
  const ComicSourceSettings({super.key, this.loadCatalog});
  final Future<String> Function()? loadCatalog;

  @override
  State<ComicSourceSettings> createState() => _ComicSourceSettingsState();
}

class _ComicSourceSettingsState extends State<ComicSourceSettings> {
  var url = "";

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        buildCard(context),
        if (ComicSource.customSources.isNotEmpty)
          _SettingsGroup('自定义聚合源', [
            for (final source in ComicSource.customSources) _localRow(source)
          ]),
        const _BuiltInSources(),
        if (const ['nhentai', 'ehentai', 'picacg', 'jm', 'hitomi', 'htmanga']
            .any(appdata.appSettings.isComicSourceEnabled))
          Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                  child: Text('站点配置'.tl,
                      style: Theme.of(context).textTheme.titleMedium))),
        if (appdata.appSettings.isComicSourceEnabled("nhentai"))
          const NhSettings(false),
        if (appdata.appSettings.isComicSourceEnabled("ehentai"))
          const EhSettings(false),
        if (appdata.appSettings.isComicSourceEnabled("picacg"))
          const PicacgSettings(false),
        if (appdata.appSettings.isComicSourceEnabled("jm"))
          const JmSettings(false),
        if (appdata.appSettings.isComicSourceEnabled("hitomi"))
          const HitomiSettings(false),
        if (appdata.appSettings.isComicSourceEnabled("htmanga"))
          const HtSettings(false),
        Padding(
            padding:
                EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom))
      ],
    );
  }

  static const _base =
      'https://raw.githubusercontent.com/liyw0205/pica_configs/master/';
  static final _busy = ValueNotifier<bool>(false);

  Future<void> _change(Future<void> Function() operation) async {
    if (_busy.value) return;
    _busy.value = true;
    try {
      await operation();
    } catch (e) {
      showToast(
          message:
              e is DioException ? '网络请求失败，请稍后重试'.tl : '操作失败，请检查来源和本地文件'.tl);
    } finally {
      _busy.value = false;
      _refreshSourceSettings();
    }
  }

  Widget _localRow(ComicSource source) =>
      Column(key: ValueKey('settings-custom-source-${source.key}'), children: [
        SwitchListTile(
            title: Text(source.name),
            subtitle: Text('${'版本'.tl} ${source.version}'),
            key: Key('custom-toggle-${source.key}'),
            value: ComicSource.find(source.key) != null,
            onChanged: (enabled) => toggle(source, enabled)),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(children: [
                  if (App.isDesktop)
                    IconButton(
                        tooltip: '编辑'.tl,
                        onPressed: () => edit(source),
                        icon: const Icon(Icons.edit_note)),
                  IconButton(
                      tooltip: '更新'.tl,
                      onPressed: () => update(source),
                      icon: const Icon(Icons.update)),
                  IconButton(
                      tooltip: '移除'.tl,
                      onPressed: () => delete(source),
                      icon: const Icon(Icons.delete_outline)),
                ]))),
      ]);

  Future<void> toggle(ComicSource source, bool enabled) => _change(() async {
        final current = await source.setCustomEnabled(enabled);
        if (enabled) {
          await _addAllPagesWithComicSource(current);
        } else {
          await _validatePages();
        }
        MyApp.updater?.call();
      });

  void _refreshSourceSettings() {
    if (!mounted) return;
    setState(() {});
    context
        .findAncestorStateOfType<_SettingsPageState>()
        ?._refreshSettingsSearch();
  }

  Future<void> delete(ComicSource source) async {
    await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: Text('移除聚合源'.tl),
                content: Text('${source.name}\n${'将删除本地脚本，保留账号与收藏数据。'.tl}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: Text('取消'.tl)),
                  FilledButton(
                      onPressed: () {
                        Navigator.pop(dialog);
                        unawaited(_change(() async {
                          await source.removeCustom();
                          await _validatePages();
                          MyApp.updater?.call();
                        }));
                      },
                      child: Text('确认'.tl))
                ]));
  }

  Future<void> edit(ComicSource source) async {
    try {
      await Process.run("code", [source.filePath], runInShell: true);
      await showDialog(
          context: App.globalContext!,
          builder: (context) => AlertDialog(
                title: Text("重新加载配置？".tl),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text("取消".tl)),
                  TextButton(
                      onPressed: () {
                        unawaited(_reloadAfterEdit(context));
                      },
                      child: Text("继续".tl)),
                ],
              ));
    } catch (e) {
      showToast(message: "无法打开 VS Code".tl);
    }
  }

  Future<void> _reloadAfterEdit(BuildContext dialogContext) async {
    try {
      await ComicSource.reload();
      MyApp.updater?.call();
      if (dialogContext.mounted) Navigator.pop(dialogContext);
    } catch (e) {
      showToast(message: e.toString());
    } finally {
      _refreshSourceSettings();
    }
  }

  Future<String> _fetch(String address, [CancelToken? token]) async {
    final response = await logDio()
        .get<String>(address,
            cancelToken: token,
            options: Options(
                responseType: ResponseType.plain,
                receiveTimeout: const Duration(seconds: 20)))
        .timeout(const Duration(seconds: 30), onTimeout: () {
      token?.cancel();
      throw TimeoutException('请求超时');
    });
    if (response.statusCode != 200 || response.data == null) {
      throw const FormatException();
    }
    return response.data!;
  }

  Future<void> update(ComicSource source, {String? address}) =>
      _change(() async {
        final target = address ?? source.url;
        if (!_validUrl(target)) {
          showToast(message: '该来源未提供有效的更新地址'.tl);
          return;
        }
        final token = CancelToken();
        final controller = showLoadingDialog(context,
            onCancel: () => token.cancel(),
            message: '更新中'.tl,
            cancelButtonText: '取消',
            barrierDismissible: false);
        var validating = false;
        try {
          final data =
              ComicSourceParser.normalizeSource(await _fetch(target, token));
          if (controller.closed ||
              !identical(ComicSource.installed(source.key), source)) {
            return;
          }
          // Only detach while validating. Reload the committed script even when
          // parsing or writing fails, so JS and Dart keep the same version.
          validating = true;
          ComicSource.sources.remove(source);
          final replacement = await ComicSourceParser()
              .parse(data, source.filePath, expectedKey: source.key);
          if (controller.closed) return;
          if (compareSemVer(source.version, replacement.version)) {
            showToast(message: '本地版本较新，已取消更新'.tl);
            return;
          }
          await source.replaceCustomScript(replacement, data);
        } catch (_) {
          if (!controller.closed) showToast(message: '更新失败，请检查网络或脚本'.tl);
        } finally {
          try {
            if (validating) {
              await ComicSource.reload();
              MyApp.updater?.call();
            }
          } finally {
            controller.close();
          }
        }
      });

  Widget buildCard(BuildContext context) => _SettingsGroup('添加聚合源', [
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.tonalIcon(
                        icon: const Icon(Icons.cloud_download_outlined),
                        label: Text('在线源'.tl),
                        onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) => _OnlineSources(this))),
                    OutlinedButton.icon(
                        onPressed: chooseFile,
                        icon: const Icon(Icons.folder_open),
                        label: Text('选择文件'.tl)),
                  ]),
                  const SizedBox(height: 12),
                  TextField(
                      decoration: InputDecoration(
                          labelText: '来源地址（URL）'.tl,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                              tooltip: '添加'.tl,
                              onPressed: () => handleAddSource(url),
                              icon: const Icon(Icons.add))),
                      onChanged: (value) => url = value,
                      onSubmitted: (value) => handleAddSource(value)),
                  const SizedBox(height: 8),
                  Text('自定义源不受官方支持，请只添加可信的脚本。'.tl,
                      style: Theme.of(context).textTheme.bodySmall),
                ])),
      ]);

  Future<void> chooseFile() async {
    const XTypeGroup typeGroup = XTypeGroup(
      extensions: <String>['js'],
    );
    final XFile? file =
        await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
    if (file == null) return;
    try {
      var fileName = file.name;
      // file.readAsString 会导致中文乱码
      var bytes = await file.readAsBytes();
      var content = utf8.decode(bytes);
      await _change(() => addSource(content, fileName));
    } catch (e) {
      showToast(message: e.toString());
    }
  }

  bool _validUrl(String address) {
    final uri = Uri.tryParse(address);
    return uri != null &&
        ['http', 'https'].contains(uri.scheme) &&
        uri.host.isNotEmpty;
  }

  Future<void> handleAddSource(String input, {String? expectedKey}) =>
      _change(() async {
        final address = input.trim();
        if (!_validUrl(address)) {
          showToast(message: '请输入有效的来源地址'.tl);
          return;
        }
        final token = CancelToken();
        final controller = showLoadingDialog(context,
            onCancel: () => token.cancel(),
            message: '添加中'.tl,
            cancelButtonText: '取消',
            barrierDismissible: false);
        try {
          final data = await _fetch(address, token);
          if (controller.closed) return;
          final name = Uri.parse(address).pathSegments.lastOrNull;
          await addSource(
              data, name == null || name.isEmpty ? 'source.js' : name,
              expectedKey: expectedKey);
        } catch (_) {
          if (!controller.closed) rethrow;
        } finally {
          controller.close();
        }
      });

  Future<void> addSource(String js, String fileName,
      {String? expectedKey}) async {
    final comicSource = await ComicSourceParser()
        .createAndParse(js, fileName, expectedKey: expectedKey);
    ComicSource.sources.add(comicSource);
    await _addAllPagesWithComicSource(comicSource);
    MyApp.updater?.call();
  }
}

class _OnlineSources extends StatefulWidget {
  const _OnlineSources(this.owner);
  final _ComicSourceSettingsState owner;
  @override
  State<_OnlineSources> createState() => _OnlineSourcesState();
}

typedef _CatalogEntry = ({
  String key,
  String name,
  String version,
  String address
});

class _OnlineSourcesState extends State<_OnlineSources> {
  bool loading = false, failed = false;
  final items = <String, _CatalogEntry>{};
  static const base = _ComicSourceSettingsState._base;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (loading) return;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final body = await (widget.owner.widget.loadCatalog?.call() ??
          widget.owner._fetch('${base}index.json'));
      if (!mounted) return;
      final list = jsonDecode(body) as List;
      items.clear();
      for (final row in list) {
        if (row
            case {
              'key': String key,
              'name': String name,
              'fileName': String file,
              'version': String version
            }) {
          if (key.isEmpty ||
              name.isEmpty ||
              file.contains('..') ||
              !file.endsWith('.js') ||
              !RegExp(r'^[a-zA-Z0-9_./-]+$').hasMatch(file) ||
              ComicSource.builtIn.any((s) => s.key == key)) {
            continue;
          }
          items[key] =
              (key: key, name: name, version: version, address: '$base$file');
        }
      }
      failed = list.isNotEmpty && items.isEmpty;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
          width: 520,
          height: 600,
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                child: Row(children: [
                  Expanded(
                      child: Text('在线源'.tl,
                          style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(
                      tooltip: '刷新'.tl,
                      onPressed: loading ? null : load,
                      icon: const Icon(Icons.refresh)),
                  IconButton(
                      key: const Key('online-sources-close'),
                      tooltip: '关闭'.tl,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close)),
                ])),
            const Divider(height: 1),
            Expanded(
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : failed
                        ? Center(
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                Text('在线源列表加载失败'.tl),
                                TextButton.icon(
                                    onPressed: load,
                                    icon: const Icon(Icons.refresh),
                                    label: Text('重试'.tl))
                              ]))
                        : items.isEmpty
                            ? Center(child: Text('暂无在线源'.tl))
                            : ValueListenableBuilder(
                                valueListenable:
                                    _ComicSourceSettingsState._busy,
                                builder: (_, busy, __) => ListView.separated(
                                    itemCount: items.length,
                                    separatorBuilder: (_, __) =>
                                        const Divider(height: 1, indent: 16),
                                    itemBuilder: (_, index) => row(
                                        items.values.elementAt(index), busy)))),
          ])));

  Widget row(_CatalogEntry item, bool busy) {
    final owner = widget.owner;
    final local = ComicSource.installed(item.key);
    final enabled = ComicSource.find(item.key) != null;
    final same = local?.version == item.version;
    final newer = local != null && compareSemVer(local.version, item.version);
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(item.name, style: Theme.of(context).textTheme.titleMedium),
          Text([
            if (local != null) '${'本地'.tl} ${local.version}',
            '${'在线'.tl} ${item.version}',
            if (same) '已是最新'.tl,
            if (newer) '本地较新'.tl
          ].join(' · ')),
          Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                if (local == null)
                  FilledButton(
                      onPressed: busy
                          ? null
                          : () => owner.handleAddSource(item.address,
                              expectedKey: item.key),
                      child: Text('添加'.tl))
                else ...[
                  Text(enabled ? '已启用'.tl : '已停用'.tl),
                  Switch(
                      value: enabled,
                      onChanged:
                          busy ? null : (value) => owner.toggle(local, value)),
                  TextButton(
                      onPressed: busy ? null : () => owner.delete(local),
                      child: Text('移除'.tl)),
                  if (!same && !newer)
                    FilledButton(
                        onPressed: busy
                            ? null
                            : () => owner.update(local, address: item.address),
                        child: Text('更新'.tl)),
                ],
              ]),
        ]));
  }
}

class _BuiltInSources extends StatefulWidget {
  const _BuiltInSources();

  @override
  State<_BuiltInSources> createState() => _BuiltInSourcesState();
}

class _BuiltInSourcesState extends State<_BuiltInSources> {
  @override
  Widget build(BuildContext context) {
    return _SettingsGroup('内置聚合源', [
      for (final key in builtInSources)
        SwitchListTile(
            key: ValueKey('settings-built-in-source-$key'),
            title: Text(
                ComicSource.builtIn.firstWhere((e) => e.key == key).name.tl),
            secondary: _SourceIcon(key),
            value: appdata.appSettings.isComicSourceEnabled(key),
            onChanged: isLoading ? null : (v) => _setSourceEnabled(key, v)),
    ]);
  }

  bool isLoading = false;
  Future<void> _setSourceEnabled(String key, bool enabled) async {
    isLoading = true;
    if (mounted) setState(() {});
    try {
      appdata.appSettings.setComicSourceEnabled(key, enabled);
      await appdata.updateSettings();
      if (!enabled) {
        ComicSource.sources.removeWhere((e) => e.key == key);
        await _validatePages();
      } else {
        var source = ComicSource.builtIn.firstWhere((e) => e.key == key);
        ComicSource.sources.add(source);
        await source.loadData();
        await _addAllPagesWithComicSource(source);
      }
      if (mounted) {
        setState(() {});
      }
    } catch (e) {
      if (mounted) showToast(message: e.toString());
    } finally {
      isLoading = false;
      if (mounted) {
        setState(() {});
        context
            .findAncestorStateOfType<_ComicSourceSettingsState>()
            ?._refreshSourceSettings();
      }
    }
  }
}

Future<void> _validatePages() async {
  var explorePages = appdata.appSettings.explorePages;
  var categoryPages = appdata.appSettings.categoryPages;
  var networkFavorites = appdata.appSettings.networkFavorites;

  var totalExplorePages = ComicSource.sources
      .map((e) => e.explorePages.map((e) => e.title))
      .expand((element) => element)
      .toList();
  var totalCategoryPages = ComicSource.sources
      .map((e) => e.categoryData?.key)
      .where((element) => element != null)
      .map((e) => e!)
      .toList();
  var totalNetworkFavorites = ComicSource.sources
      .map((e) => e.favoriteData?.key)
      .where((element) => element != null)
      .map((e) => e!)
      .toList();

  for (var page in List.from(explorePages)) {
    if (!totalExplorePages.contains(page)) {
      explorePages.remove(page);
    }
  }
  for (var page in List.from(categoryPages)) {
    if (!totalCategoryPages.contains(page)) {
      categoryPages.remove(page);
    }
  }
  for (var page in List.from(networkFavorites)) {
    if (!totalNetworkFavorites.contains(page)) {
      networkFavorites.remove(page);
    }
  }

  appdata.appSettings.explorePages = explorePages;
  appdata.appSettings.categoryPages = categoryPages;
  appdata.appSettings.networkFavorites = networkFavorites;

  await appdata.updateSettings();
}

Future<void> _addAllPagesWithComicSource(ComicSource source) async {
  var explorePages = appdata.appSettings.explorePages;
  var categoryPages = appdata.appSettings.categoryPages;
  var networkFavorites = appdata.appSettings.networkFavorites;

  if (source.explorePages.isNotEmpty) {
    for (var page in source.explorePages) {
      if (!explorePages.contains(page.title)) {
        explorePages.add(page.title);
      }
    }
  }
  if (source.categoryData != null &&
      !categoryPages.contains(source.categoryData!.key)) {
    categoryPages.add(source.categoryData!.key);
  }
  if (source.favoriteData != null &&
      !networkFavorites.contains(source.favoriteData!.key)) {
    networkFavorites.add(source.favoriteData!.key);
  }

  appdata.appSettings.explorePages = explorePages.toSet().toList();
  appdata.appSettings.categoryPages = categoryPages.toSet().toList();
  appdata.appSettings.networkFavorites = networkFavorites.toSet().toList();

  await appdata.updateSettings();
}

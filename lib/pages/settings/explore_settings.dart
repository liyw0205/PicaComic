part of pica_settings;

Widget buildExploreSettings(BuildContext context, bool popUp) {
  var searchSource = <String>[];
  for (var source in ComicSource.sources) {
    searchSource.add(source.key);
  }

  return Column(
    children: [
      _SettingsGroup(
        '页面与列表',
        [
          SelectSetting(
            leading: const Icon(Icons.home_outlined),
            title: "初始页面".tl,
            values: [for (final tab in MainTab.values) tab.label.tl],
            initialValue: appdata.initialTab.index,
            onChanged: (index) {
              appdata.initialTab = MainTab.values[index];
              unawaited(appdata.updateSettings());
            },
          ),
          NewPageSetting(
            title: "网络收藏页面".tl,
            onTap: () => showPopUpWidget(App.globalContext!,
                MultiPagesFilter("网络收藏页面".tl, 68, networkFavorites())),
            icon: const Icon(Icons.local_activity_outlined),
          ),
          NewPageSetting(
              title: "探索页面".tl,
              onTap: () => setExplorePages(context),
              icon: const Icon(Icons.explore_outlined)),
          NewPageSetting(
              title: "分类页面".tl,
              onTap: () => showPopUpWidget(App.globalContext!,
                  MultiPagesFilter("分类页面".tl, 67, categoryPages())),
              icon: const Icon(Icons.account_tree_outlined)),
          SelectSettingWithAppdata(
            icon: const Icon(Icons.list),
            title: "漫画列表显示方式".tl,
            options: ["连续模式".tl, "分页模式".tl],
            settingsIndex: 25,
          ),
          SwitchSetting(
            title: "启用侧边翻页栏".tl,
            icon: const Icon(Icons.border_right),
            settingsIndex: 64,
          ),
        ],
      ),
      _SettingsGroup(
        '内容筛选',
        [
          NewPageSetting(
              title: "关键词屏蔽".tl,
              onTap: () => showPopUpWidget(
                  context,
                  BlockingKeywordPage(
                    popUp: MediaQuery.of(context).size.width > 600,
                  )),
              icon: const Icon(Icons.block)),
          SwitchSetting(
            title: "屏蔽女性向".tl,
            settingsIndex: 92,
            icon: const Icon(Icons.filter_alt_outlined),
          ),
          SwitchSetting(
            title: "完全隐藏屏蔽的作品".tl,
            settingsIndex: 83,
            icon: const Icon(Icons.visibility_off),
          ),
          const ReadProgressFilterSetting(),
        ],
      ),
      _SettingsGroup(
        '搜索与链接',
        [
          SwitchSetting(
            title: "检查剪切板中的链接".tl,
            settingsIndex: 61,
            icon: const Icon(Icons.image),
          ),
          SelectSetting(
            leading: const Icon(Icons.search),
            title: "默认搜索源".tl,
            values: searchSource,
            initialValue:
                searchSource.indexOf(appdata.appSettings.initialSearchTarget),
            onChanged: (i) {
              appdata.appSettings.initialSearchTarget = searchSource[i];
              appdata.updateSettings();
            },
          ),
          SelectSettingWithAppdata(
            title: "自动添加语言筛选".tl,
            settingsIndex: 69,
            options: ["无".tl, "chinese", "english", "japanese"],
            icon: const Icon(Icons.translate),
            onChanged: () {
              SearchResultPage.updateDefaultLanguage(
                  int.tryParse(appdata.settings[69]) ?? 0);
              MyApp.updater?.call();
            },
          ),
        ],
      ),
      _SettingsGroup(
        '漫画块',
        [
          SelectSetting(
            leading: const Icon(Icons.web),
            title: "漫画块显示模式".tl,
            initialValue: int.parse(appdata.settings[44].split(',').first),
            onChanged: (i) {
              var settings = appdata.settings[44].split(',');
              settings[0] = i.toString();
              if (settings.length == 1) {
                settings.add("1.0");
              }
              appdata.settings[44] = settings.join(',');
              appdata.updateSettings();
              MyApp.updater?.call();
            },
            values: ["详细".tl, "简略".tl],
          ),
          StatefulBuilder(builder: (context, setState) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                width: double.infinity,
                height: 64,
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                    ),
                    const Icon(Icons.crop_free),
                    Expanded(
                      child: Stack(
                        children: [
                          Positioned(
                            top: 0,
                            left: 12,
                            right: 0,
                            child: Text(
                              "漫画块大小".tl,
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                          Positioned(
                            left: -8,
                            right: 0,
                            bottom: 0,
                            child: Slider(
                              max: 1.25,
                              min: 0.75,
                              divisions: 10,
                              value: double.parse(appdata.settings[44]
                                      .split(',')
                                      .elementAtOrNull(1) ??
                                  "1.00"),
                              overlayColor: WidgetStateColor.resolveWith(
                                  (states) => Colors.transparent),
                              onChangeEnd: (v) {
                                appdata.updateSettings();
                              },
                              onChanged: (v) {
                                var settings = appdata.settings[44].split(',');
                                if (settings.length == 1) {
                                  settings.add(v.toStringAsFixed(2));
                                } else {
                                  settings[1] = v.toStringAsFixed(2);
                                }
                                setState(() {
                                  appdata.settings[44] = settings.join(',');
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(appdata.settings[44].split(',').elementAtOrNull(1) ??
                        "1.00"),
                    const SizedBox(
                      width: 32,
                    ),
                  ],
                ),
              ),
            );
          }),
          SelectSettingWithAppdata(
            title: "漫画块缩略图布局".tl,
            settingsIndex: 66,
            options: ["覆盖".tl, "容纳".tl],
            icon: const Icon(Icons.image),
          ),
          SwitchSetting(
            title: "显示收藏状态".tl,
            settingsIndex: 72,
            icon: const Icon(Icons.bookmark),
          ),
          SwitchSetting(
            title: "显示阅读位置".tl,
            settingsIndex: 73,
            icon: const Icon(Icons.history_toggle_off),
          ),
          StatefulBuilder(builder: (context, setState) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                width: double.infinity,
                height: 64,
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                    ),
                    const Icon(Icons.crop_free),
                    Expanded(
                      child: Stack(
                        children: [
                          Positioned(
                            top: 0,
                            left: 12,
                            right: 0,
                            child: Text(
                              "图片收藏大小".tl,
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                          Positioned(
                            left: -8,
                            right: 0,
                            bottom: 0,
                            child: Slider(
                              max: 1.25,
                              min: 0.75,
                              divisions: 10,
                              value: double.parse(appdata.settings[74]),
                              overlayColor: WidgetStateColor.resolveWith(
                                  (states) => Colors.transparent),
                              onChangeEnd: (v) {
                                appdata.updateSettings();
                              },
                              onChanged: (v) {
                                setState(() {
                                  appdata.settings[74] = v.toStringAsFixed(2);
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(appdata.settings[74]),
                    const SizedBox(
                      width: 32,
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
      _SettingsGroup(
        '视频列表',
        [
          SliderSettingWithAppdata(
            title: "视频列表每行数量".tl,
            settingsIndex: videoListColumnsSettingIndex,
            min: 1,
            max: 3,
            defaultValue: 2,
            valueMapper: parseVideoListColumns,
            settingEncoder: (value) => (value - 1).toString(),
            labelBuilder: (value) => "$value 列".tl,
            icon: const Icon(Icons.video_library_outlined),
            onChanged: () {
              MyApp.updater?.call();
            },
          ),
          StatefulBuilder(
            builder: (context, setState) => ListTile(
              leading: const Icon(Icons.science_outlined),
              title: Text("Hanime Dio 优先（实验）".tl),
              subtitle: Text("仅普通列表/详情只读；默认关闭，挑战或异常回退宿主浏览器".tl),
              trailing: Switch(
                value: HanimeDioExperiment.enabled(appdata.implicitData),
                onChanged: (value) {
                  HanimeDioExperiment.setEnabled(appdata.implicitData, value);
                  unawaited(appdata.writeImplicitData());
                  setState(() {});
                },
              ),
            ),
          ),
          StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const ValueKey('subtitle-sites-enabled'),
                  title: Text("在线字幕站搜索".tl),
                  subtitle: Text("站点自带字幕优先；找不到时再去第三方字幕站按番号搜索，非目标语言可用现有 AI 翻译".tl),
                  trailing: Switch(
                    value: appdata.settings.length > subtitleSitesEnabledSettingIndex
                        ? appdata.settings[subtitleSitesEnabledSettingIndex] == '1'
                        : true,
                    onChanged: (value) {
                      if (appdata.settings.length <=
                          subtitleSiteJavzimuSettingIndex) return;
                      setState(() {
                        appdata.settings[subtitleSitesEnabledSettingIndex] =
                            value ? '1' : '0';
                      });
                      unawaited(appdata.updateSettings());
                    },
                  ),
                ),
                if (appdata.settings.length >
                        subtitleSiteJavzimuSettingIndex &&
                    appdata.settings[subtitleSitesEnabledSettingIndex] == '1') ...[
                  SwitchSetting(
                    key: const ValueKey('subtitle-site-subtitlecat'),
                    title: "subtitlecat 字幕站".tl,
                    subTitle: "中文字幕较全，偶尔有 Cloudflare 验证；自动跳过验证页".tl,
                    icon: const Icon(Icons.subtitles_outlined),
                    settingsIndex: subtitleSiteSubtitleCatSettingIndex,
                  ),
                  SwitchSetting(
                    key: const ValueKey('subtitle-site-aiyi1'),
                    title: "aiyi1（爱译网）".tl,
                    subTitle: "搜索中文/双语字幕，直链下载".tl,
                    icon: const Icon(Icons.translate),
                    settingsIndex: subtitleSiteAiyi1SettingIndex,
                  ),
                  SwitchSetting(
                    key: const ValueKey('subtitle-site-javzimu'),
                    title: "javzimu（JAV字幕）".tl,
                    subTitle: "免费额度很少，常要求人机验证；默认关闭，遇到验证直接跳过".tl,
                    icon: const Icon(Icons.subtitles),
                    settingsIndex: subtitleSiteJavzimuSettingIndex,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ],
  );
}

Map<String, String> categoryPages() {
  return {
    for (var source in ComicSource.sources)
      if (source.categoryData != null)
        source.categoryData!.key: source.categoryData!.title.tl
  };
}

Map<String, String> networkFavorites() {
  return {
    for (var source in ComicSource.sources)
      if (source.favoriteData != null) source.key: source.favoriteData!.title.tl
  };
}

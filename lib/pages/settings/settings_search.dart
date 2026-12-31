part of pica_settings;

const settingsSearchCategories = [
  "浏览",
  "聚合源",
  "阅读",
  "外观",
  "本地收藏",
  "数据与下载",
  "应用与安全",
  "网络与调试",
  "关于",
];

class SettingsSearchEntry {
  const SettingsSearchEntry({
    required this.title,
    required this.category,
    this.id,
    this.section,
    this.keywords = const [],
    this.isAvailable,
    this.targetText,
    this.targetKey,
    this.occurrence = 0,
  });

  final String title;
  final int category;
  final String? id;
  final String? section;
  final List<String> keywords;
  final bool Function()? isAvailable;
  final String Function()? targetText;
  final Key? targetKey;

  // Resolved from currently visible entries so disabled sources do not shift it.
  final int occurrence;

  SettingsSearchEntry withOccurrence(int value) => SettingsSearchEntry(
        title: title,
        category: category,
        id: id,
        section: section,
        keywords: keywords,
        isAvailable: isAvailable,
        targetText: targetText,
        targetKey: targetKey,
        occurrence: value,
      );

  String get path => [
        settingsSearchCategories[category].tl,
        if (section != null) section!.tl,
      ].join(" · ");

  bool get available => isAvailable?.call() ?? true;
}

final _settingsSearchIndex = <SettingsSearchEntry>[
  // Browse
  const SettingsSearchEntry(title: "初始页面", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(title: "网络收藏页面", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(title: "探索页面", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(title: "分类页面", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(title: "漫画列表显示方式", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(
      title: "关键词屏蔽", category: 0, section: '内容筛选', keywords: ["过滤"]),
  const SettingsSearchEntry(
      title: "屏蔽女性向", category: 0, section: '内容筛选', keywords: ["女性向标签"]),
  const SettingsSearchEntry(title: "完全隐藏屏蔽的作品", category: 0, section: '内容筛选'),
  const SettingsSearchEntry(
      title: "按阅读进度隐藏", category: 0, section: '内容筛选', keywords: ["已读"]),
  SettingsSearchEntry(
    title: "隐藏阈值",
    category: 0,
    section: '内容筛选',
    keywords: ["阅读进度", "百分比"],
    isAvailable: () => ReadProgressFilter.instance.settings.enabled,
  ),
  const SettingsSearchEntry(
      title: "检查剪切板中的链接", category: 0, section: '搜索与链接', keywords: ["剪贴板"]),
  const SettingsSearchEntry(title: "默认搜索源", category: 0, section: '搜索与链接'),
  const SettingsSearchEntry(title: "启用侧边翻页栏", category: 0, section: '页面与列表'),
  const SettingsSearchEntry(title: "自动添加语言筛选", category: 0, section: '搜索与链接'),
  const SettingsSearchEntry(title: "漫画块显示模式", category: 0, section: '漫画块'),
  const SettingsSearchEntry(title: "漫画块大小", category: 0, section: '漫画块'),
  const SettingsSearchEntry(title: "漫画块缩略图布局", category: 0, section: '漫画块'),
  const SettingsSearchEntry(title: "显示收藏状态", category: 0, section: '漫画块'),
  const SettingsSearchEntry(title: "显示阅读位置", category: 0, section: '漫画块'),
  const SettingsSearchEntry(title: "图片收藏大小", category: 0, section: '漫画块'),
  const SettingsSearchEntry(
      title: "视频列表每行数量",
      category: 0,
      section: '视频列表',
      keywords: [
        "视频",
        "一行一个",
        "一行两个",
        "一行三个",
        "单列",
        "双列",
        "三列",
        "1 列",
        "2 列",
        "3 列",
        "1列",
        "2列",
        "3列"
      ]),
  const SettingsSearchEntry(
      title: "在线字幕站搜索",
      category: 0,
      section: '视频列表',
      keywords: ["字幕", "subtitle", "在线字幕", "字幕站"]),
  SettingsSearchEntry(
      title: "subtitlecat 字幕站",
      category: 0,
      section: '视频列表',
      keywords: const ["字幕", "subtitlecat"],
      isAvailable: () => appdata.settings.length >
              subtitleSiteJavzimuSettingIndex &&
          appdata.settings[subtitleSitesEnabledSettingIndex] == '1'),
  SettingsSearchEntry(
      title: "aiyi1（爱译网）",
      category: 0,
      section: '视频列表',
      keywords: const ["字幕", "aiyi1", "爱译网"],
      isAvailable: () => appdata.settings.length >
              subtitleSiteJavzimuSettingIndex &&
          appdata.settings[subtitleSitesEnabledSettingIndex] == '1'),
  SettingsSearchEntry(
      title: "javzimu（JAV字幕）",
      category: 0,
      section: '视频列表',
      keywords: const ["字幕", "javzimu"],
      isAvailable: () => appdata.settings.length >
              subtitleSiteJavzimuSettingIndex &&
          appdata.settings[subtitleSitesEnabledSettingIndex] == '1'),

  // Source enable switches are always visible; detailed controls follow the
  // source page's own enable conditions.
  const SettingsSearchEntry(
      title: "添加聚合源", category: 1, keywords: ["URL", "导入源"]),
  const SettingsSearchEntry(
      title: "选择文件", category: 1, section: "添加聚合源", keywords: ["导入源", "js"]),
  const SettingsSearchEntry(title: "在线源", category: 1, section: "添加聚合源"),
  for (final source in ComicSource.builtIn)
    SettingsSearchEntry(
      title: source.name,
      category: 1,
      id: source.key,
      section: "内置聚合源",
      keywords: [source.key],
      targetKey: ValueKey("settings-built-in-source-${source.key}"),
    ),
  SettingsSearchEntry(
    title: "留言板",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "我的评论",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "设置分流",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "设置图片质量",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "搜索及分类排序模式",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "收藏夹漫画排序模式",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "显示头像框",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "自动打卡",
    category: 1,
    section: "哔咔漫画",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("picacg"),
  ),
  SettingsSearchEntry(
    title: "画廊站点",
    category: 1,
    section: "E-Hentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "优先加载原图",
    category: 1,
    section: "E-Hentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "点标签时叠加到当前标签",
    category: 1,
    section: "E-Hentai",
    targetKey: const ValueKey("settings-eh-tag-stack"),
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "忽略警告",
    category: 1,
    section: "E-Hentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "优先显示副标题",
    category: 1,
    section: "E-Hentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "配置文件",
    category: 1,
    section: "E-Hentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("ehentai"),
  ),
  SettingsSearchEntry(
    title: "点标签时叠加到当前标签",
    category: 1,
    section: "nhentai",
    targetKey: const ValueKey("settings-nh-tag-stack"),
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("nhentai"),
  ),
  SettingsSearchEntry(
    title: "默认排除标签",
    category: 1,
    section: "nhentai",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("nhentai"),
  ),
  SettingsSearchEntry(
    title: "自动选择域名",
    category: 1,
    section: "禁漫天堂",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "API域名",
    category: 1,
    section: "禁漫天堂",
    keywords: ["API 域名"],
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "图片分流",
    category: 1,
    section: "禁漫天堂",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "收藏夹漫画排序模式",
    category: 1,
    section: "禁漫天堂",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "更新API域名",
    category: 1,
    section: "禁漫天堂",
    keywords: ["更新 API 域名"],
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "自动签到",
    category: 1,
    section: "禁漫天堂",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("jm"),
  ),
  SettingsSearchEntry(
    title: "CDN 域名",
    category: 1,
    section: "Hitomi",
    keywords: ["CDN", "域名"],
    targetText: () => "CDN ${"域名".tl}",
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("hitomi"),
  ),
  SettingsSearchEntry(
    title: "域名",
    category: 1,
    section: "绅士漫画",
    keywords: ["站点", "网址"],
    isAvailable: () => appdata.appSettings.isComicSourceEnabled("htmanga"),
  ),

  // Reader
  const SettingsSearchEntry(
      title: "图片翻译设置",
      category: 2,
      section: '图片翻译',
      keywords: ["AI 翻译", "OCR"]),
  const SettingsSearchEntry(
      title: "翻译库", category: 2, section: '图片翻译', keywords: ["译文", "术语"]),
  const SettingsSearchEntry(title: "译文显示", category: 2, section: '图片翻译'),
  SettingsSearchEntry(
    title: "翻译性能",
    category: 2,
    section: '图片翻译',
    isAvailable: () => ReaderTranslationTasks.available,
  ),
  SettingsSearchEntry(
    title: "翻译任务",
    category: 2,
    section: '图片翻译',
    isAvailable: () => ReaderTranslationTasks.available,
  ),
  const SettingsSearchEntry(
      title: "阅读模式", category: 2, section: '翻页与手势', keywords: ["翻页"]),
  const SettingsSearchEntry(
      title: "点按翻页", category: 2, section: '翻页与手势', keywords: ["手势"]),
  const SettingsSearchEntry(
      title: "反转点按翻页", category: 2, section: '翻页与手势', keywords: ["手势"]),
  SettingsSearchEntry(
    title: "使用音量键翻页",
    category: 2,
    section: '翻页与手势',
    keywords: ["音量键", "volume"],
    isAvailable: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
      title: "自动翻页时间间隔", category: 2, section: '翻页与手势', keywords: ["自动翻页"]),
  const SettingsSearchEntry(title: "宽屏时显示控制按钮", category: 2, section: '翻页与手势'),
  SettingsSearchEntry(
    title: "保持屏幕常亮",
    category: 2,
    section: '屏幕与图片',
    keywords: ["屏幕", "awake"],
    isAvailable: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
      title: "深色模式下降低图片亮度", category: 2, section: '屏幕与图片'),
  SettingsSearchEntry(
    title: "固定屏幕方向",
    category: 2,
    section: '屏幕与图片',
    keywords: ["横屏", "竖屏", "旋转"],
    isAvailable: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
      title: "图片预加载", category: 2, section: '屏幕与图片', keywords: ["缓存", "预读"]),
  const SettingsSearchEntry(
      title: "双击缩放",
      category: 2,
      section: '翻页与手势',
      keywords: ["double tap", "zoom"]),
  const SettingsSearchEntry(
      title: "长按缩放",
      category: 2,
      section: '翻页与手势',
      keywords: ["long press", "zoom"]),
  const SettingsSearchEntry(
      title: "显示页面信息", category: 2, section: '屏幕与图片', keywords: ["页码", "页数"]),
  const SettingsSearchEntry(title: "使用深色背景", category: 2, section: '屏幕与图片'),

  // Appearance
  const SettingsSearchEntry(
      title: "语言", category: 3, section: '语言与界面', keywords: ["language"]),
  const SettingsSearchEntry(
      title: "首页历史样式", category: 3, section: '语言与界面', keywords: ["历史记录"]),
  const SettingsSearchEntry(
    title: "界面字体",
    category: 3,
    section: '语言与界面',
    keywords: ["字体", "字型"],
    targetKey: ValueKey("settings-interface-font"),
  ),
  const SettingsSearchEntry(
      title: "主题选择", category: 3, section: '主题与显示', keywords: ["颜色"]),
  const SettingsSearchEntry(
      title: "深色模式", category: 3, section: '主题与显示', keywords: ["夜间模式"]),
  SettingsSearchEntry(
    title: "纯黑色模式",
    category: 3,
    section: '主题与显示',
    isAvailable: () =>
        appdata.settings[32] == "0" || appdata.settings[32] == "2",
  ),
  SettingsSearchEntry(
    title: "高刷新率模式",
    category: 3,
    section: '主题与显示',
    keywords: ["刷新率"],
    isAvailable: () => App.isAndroid,
  ),

  // Local favorites
  const SettingsSearchEntry(title: "快速收藏", category: 4, section: '收藏与排序'),
  const SettingsSearchEntry(
      title: "新收藏添加至", category: 4, section: '收藏与排序', keywords: ["收藏排序"]),
  const SettingsSearchEntry(title: "阅读后移动本地收藏至", category: 4, section: '收藏与排序'),
  const SettingsSearchEntry(title: "点击漫画时", category: 4, section: '打开与更新'),
  const SettingsSearchEntry(title: "下拉更新拉取页数", category: 4, section: '打开与更新'),

  // Data and downloads
  const SettingsSearchEntry(
      title: "WebDAV 数据同步",
      category: 5,
      section: '备份与同步',
      keywords: ["数据同步", "WebDAV", "备份"]),
  const SettingsSearchEntry(title: "导出用户数据", category: 5, section: '备份与同步'),
  const SettingsSearchEntry(title: "导入用户数据", category: 5, section: '备份与同步'),
  const SettingsSearchEntry(
    title: '应用文件',
    category: 5,
    section: '文件与缓存',
    keywords: ['文件管理', '目录', '占用统计', '存储', 'files', 'storage'],
  ),
  const SettingsSearchEntry(
    title: "自动保存评论",
    category: 5,
    section: '文件与缓存',
    keywords: ["已加载评论", "离线评论", "评论快照"],
  ),
  const SettingsSearchEntry(
      title: "缓存大小限制", category: 5, section: '文件与缓存', keywords: ["缓存"]),
  const SettingsSearchEntry(title: "清除缓存", category: 5, section: '文件与缓存'),
  SettingsSearchEntry(
    title: "设置下载目录",
    category: 5,
    section: '下载与队列',
    isAvailable: () => App.isDesktop || App.isAndroid,
  ),
  const SettingsSearchEntry(
      title: "下载并行", category: 5, section: '下载与队列', keywords: ["并发", "线程"]),
  const SettingsSearchEntry(
      title: "仅在 Wi-Fi 下下载",
      category: 5,
      section: '下载与队列',
      keywords: ["Wi-Fi", "流量", "网络"]),
  const SettingsSearchEntry(
      title: "单个下载失败不暂停队列",
      category: 5,
      section: '下载与队列',
      keywords: ["下载失败", "继续下载", "队列"]),
  const SettingsSearchEntry(
      title: "清理下载残留",
      category: 5,
      section: '下载与队列',
      keywords: ["分片", "临时文件", "残留"]),
  const SettingsSearchEntry(title: "删除所有数据", category: 5, section: '危险操作'),

  // App and security
  const SettingsSearchEntry(
      title: "检查更新", category: 6, section: '应用更新', keywords: ["版本"]),
  const SettingsSearchEntry(
      title: "版本历史", category: 6, section: '应用更新', keywords: ["更新日志"]),
  const SettingsSearchEntry(title: "启动时检查更新", category: 6, section: '应用更新'),
  SettingsSearchEntry(
    title: "阻止屏幕截图",
    category: 6,
    section: '隐私与安全',
    isAvailable: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
      title: "需要身份验证", category: 6, section: '隐私与安全', keywords: ["生物识别", "密码"]),
  SettingsSearchEntry(
    title: "应用链接",
    category: 6,
    section: '系统集成',
    isAvailable: () => App.isAndroid,
  ),

  // Network
  const SettingsSearchEntry(
      title: "设置代理",
      category: 7,
      section: '网络代理',
      keywords: ["HTTP", "SOCKS5"]),
  const SettingsSearchEntry(
      title: "VPN自动切换", category: 7, section: '网络代理', keywords: ["代理", "VPN"]),
  const SettingsSearchEntry(
      title: "启用", category: 7, section: '域名映射', keywords: ["hosts"]),
  const SettingsSearchEntry(
      title: "规则", category: 7, section: '域名映射', keywords: ["hosts", "rule"]),
  const SettingsSearchEntry(
      title: "源健康自检", category: 7, section: '诊断与调试', keywords: ["检测", "视频源"]),
  const SettingsSearchEntry(
      title: "应用日志", category: 7, section: '诊断与调试', keywords: ["日志", "log"]),
  const SettingsSearchEntry(
    title: "MCP 调试",
    category: 7,
    section: '诊断与调试',
    keywords: ["mcp", "webview", "调试", "开发者"],
    targetKey: Key("mcp-debug-setting"),
  ),
  SettingsSearchEntry(
    title: "开发者工具",
    category: 7,
    section: '诊断与调试',
    keywords: ["调试", "debug"],
    isAvailable: () => kDebugMode,
  ),

  // About
  const SettingsSearchEntry(
      title: "项目地址", category: 8, section: '项目与反馈', keywords: ["GitHub", "源码"]),
  const SettingsSearchEntry(
      title: "问题反馈 (Github)",
      category: 8,
      section: '项目与反馈',
      keywords: ["issue", "反馈"]),
];

@visibleForTesting
List<SettingsSearchEntry> searchSettings(
  String query, {
  Iterable<SettingsSearchEntry>? entries,
}) {
  final normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) return const [];

  final availableEntries =
      (entries ?? settingsSearchEntries).where((entry) => entry.available);
  final occurrences = <String, int>{};
  final results = <SettingsSearchEntry>[];
  for (final entry in availableEntries) {
    final occurrenceKey = "${entry.category}\u0000${entry.title.tl}";
    final occurrence = occurrences.update(
      occurrenceKey,
      (value) => value + 1,
      ifAbsent: () => 0,
    );
    final resolved = entry.withOccurrence(occurrence);
    final terms = [
      resolved.title,
      settingsSearchCategories[resolved.category],
      if (resolved.section != null) resolved.section!,
      ...resolved.keywords
    ];
    final searchable = [
      for (final term in terms) ...[
        term,
        term.tl,
        for (final locale in AppTranslation.translations.values)
          if (locale[term] != null) locale[term]!,
      ]
    ];
    if (searchable.any((value) => value.toLowerCase().contains(normalized))) {
      results.add(resolved);
    }
  }
  return results;
}

@visibleForTesting
List<SettingsSearchEntry> get settingsSearchIndexForTesting =>
    List.unmodifiable(_settingsSearchIndex);

List<SettingsSearchEntry> get settingsSearchEntries =>
    [..._settingsSearchIndex, ..._customSourceSearchEntries()];

@visibleForTesting
BuildContext? findSettingsSearchTarget(
  BuildContext pageContext,
  SettingsSearchEntry entry,
) {
  if (entry.targetKey != null) {
    Element? target;
    void findKeyedTarget(Element element) {
      if (element.widget.key == entry.targetKey) {
        target = element;
        return;
      }
      element.visitChildElements(findKeyedTarget);
    }

    pageContext.visitChildElements(findKeyedTarget);
    return target;
  }

  final matches = <BuildContext>[];
  void findTitle(Element element) {
    final widget = element.widget;
    if (widget is Text &&
        widget.data == (entry.targetText?.call() ?? entry.title.tl)) {
      matches.add(element);
    }
    element.visitChildElements(findTitle);
  }

  pageContext.visitChildElements(findTitle);
  if (entry.occurrence >= matches.length) return null;
  return matches[entry.occurrence];
}

List<SettingsSearchEntry> _customSourceSearchEntries() => [
      for (final source in ComicSource.customSources)
        SettingsSearchEntry(
          title: source.name,
          category: 1,
          id: source.key,
          section: "自定义聚合源",
          keywords: [source.key, source.version],
          targetKey: ValueKey("settings-custom-source-${source.key}"),
          isAvailable: () =>
              identical(ComicSource.installed(source.key), source),
        ),
    ];

Widget _buildSettingsSearchResults(
  BuildContext context,
  String query,
  void Function(SettingsSearchEntry entry) onOpen,
) {
  final results = searchSettings(query);
  if (results.isEmpty) {
    return Center(child: Text("没有匹配的设置".tl));
  }
  return ListView.builder(
    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
    itemCount: results.length,
    itemBuilder: (context, index) {
      final entry = results[index];
      return ListTile(
        key: ValueKey(
            "settings-search-${entry.category}-${entry.id ?? entry.section}-${entry.title}-${entry.occurrence}"),
        leading: Icon(Icons.tune, color: Theme.of(context).colorScheme.primary),
        title: Text(entry.title.tl),
        subtitle: Text(entry.path),
        onTap: () => onOpen(entry),
      );
    },
  );
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'comic_source/video_source_entries.dart';
import 'foundation/page_translation/page_translation.dart';
import 'foundation/page_translation/translation_provider.dart';
import 'pages/reader/comic_reading_page.dart' show ReaderTranslationTasks;
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/foundation/secret_store.dart';

import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'foundation/def.dart';
import 'foundation/reader_settings.dart';
import 'foundation/reader_settings_data.dart';
import 'foundation/image_enhancement_settings.dart';
import 'foundation/local_library/library.dart';
import 'foundation/comment_snapshots/store.dart';
import 'foundation/interface_font_settings.dart';
import 'foundation/interface_font_manager.dart';
export 'foundation/def.dart';

String get pathSep => Platform.pathSeparator;

var downloadManager = DownloadManager();

// Enum order matches the bottom navigation bar order. Stored IDs (.id) keep
// the legacy settings[23] meaning: 0=我, 1=收藏, 2=探索, 3=分类, 4=设置.
enum MainTab {
  me('0', '我'),
  favorites('1', '收藏'),
  explore('2', '探索'),
  category('3', '分类'),
  settings('4', '设置');

  const MainTab(this.id, this.label);
  final String id;
  final String label;
}

class Appdata {
  Future<void> _settingsWriteQueue = Future<void>.value();
  Future<void> _settingsWriteResult = Future<void>.value();
  Timer? _settingsSyncTimer;
  late final List<String> _defaultSettings;

  Appdata() {
    _defaultSettings = List<String>.unmodifiable(settings);
  }

  MainTab get initialTab => MainTab.values
      .firstWhere((tab) => tab.id == settings[23], orElse: () => MainTab.me);

  set initialTab(MainTab tab) => settings[23] = tab.id;

  ///搜索历史
  List<String> searchHistory = [];
  Set<String> favoriteTags = {};

  ///历史记录管理器, 可以通过factory构造函数访问, 也可以通过这里访问
  var history = HistoryManager();

  ///设置
  List<String> settings = [
    "1", //0 点击屏幕左右区域翻页
    "dd", //1 排序方式
    "1", //2 启动时检查更新
    "0", //3 Api请求地址, 为0时表示使用哔咔官方Api, 为1表示使用转发服务器
    "1", //4 宽屏时显示前进后退关闭按钮
    "1", //5 是否显示头像框
    "1", //6 启动时签到
    "1", //7 使用音量键翻页
    "0", //8 代理设置, 0代表使用系统代理
    "1", //9 翻页方式: 1从左向右,2从右向左,3从上至下,4从上至下(连续)
    "0", //10 是否第一次使用
    "0", //11 收藏夹浏览方式, 0为正常浏览, 1为分页浏览
    "0", //12 阻止屏幕截图
    "0", //13 需要生物识别
    "1", //14 阅读器中保持屏幕常亮
    "1", //15 Jm自动选择域名
    "0", //16 Jm分类漫画排序模式, 值为 ComicsOrder 的索引
    "0", //17 Jm分流
    "0", //18 夜间模式降低图片亮度
    "0", //19 Jm搜索漫画排序模式, 值为 ComicsOrder 的索引
    "0", //20 Eh画廊站点, 1表示e-hentai, 2表示exhentai
    "111111", //21 启用的漫画源
    "", //22 下载目录, 仅Windows端, 为空表示使用App数据目录
    MainTab.explore.id, //23 初始页面
    "1111111111", //24 [废弃]分类页面
    "0", //25 漫画列表显示模式
    "00", //26 已下载页面排序模式: 时间, 漫画名, 作者名, 大小
    "0", //27 颜色
    "2", //28 预加载页数
    "0", //29 eh优先加载原图
    "1", //30 picacg收藏夹新到旧
    "https://www.wnacg.com", //31 绅士漫画域名
    "0", //32  深色模式: 0-跟随系统, 1-禁用, 2-启用
    "5", //33 自动翻页时间
    "1000", //34 缓存数量限制
    "500", //35 缓存大小限制
    "1", //36 翻页动画
    "0", //37 禁漫图片分流
    "0", //38 高刷新率
    "0", //39 nhentai搜索排序
    "25", //40 点按翻页识别范围(0-50),
    "0", //41 阅读器图片布局方式, 0-contain, 1-fitWidth, 2-fitHeight
    "0", //42 禁漫收藏夹排序模式, 0-最新收藏, 1-最新更新
    "1", //43 限制图片宽度
    "0,1.0", //44 comic display type
    "", //45 webdav
    "0", //46 webdav version
    "0", //47 eh warning
    "https://nhentai.net", //48 nhentai domain (deprecated)
    "1", //49 阅读器中双击放缩
    "", //50 language, empty=system
    "", //51 默认收藏夹
    "1", //52 favorites
    "0", //53 本地收藏添加位置(尾/首)
    "0", //54 阅读后移动本地收藏(否/尾/首)
    "1", //55 长按缩放
    "https://jmcomicgo.org", //56 jm domain
    "1", //57 show page info in reader
    "0", //58 hosts
    "012345678", //59 explore page(废弃)
    "0", //60 action when local favorite is tapped
    "0", //61 check link in clipboard
    "10000", //62 漫画信息页面工具栏: "快速收藏".tl, "复制标题".tl, "复制链接".tl, "分享".tl, "搜索相似".tl
    "0", //63 初始搜索目标
    "0", //64 启用侧边翻页
    "0", //65 本地收藏显示数量
    "0", //66 缩略图布局: 覆盖, 容纳
    "nhentai,ehentai,jm,htmanga,picacg", //67 分类页面
    "nhentai,ehentai,jm,htmanga,picacg", //68 收藏页面
    "0", //69 自动添加语言筛选
    "0", //70 反转点按识别
    "1", // 71 关联网络收藏夹后每次刷新拉取几页
    "1", //72 漫画块显示收藏状态
    "0", //73 漫画块显示阅读位置
    "1.0", //74 图片收藏大小
    "", //75 eh profile
    "0", //76 阅读器内固定屏幕方向: 0-禁用, 1-横屏, 2-竖屏
    "nhentai,Eh主页,Eh热门,禁漫主页,禁漫最新,hitomi,绅士漫画,picacg", //77 探索页面
    "0", //78 已下载的eh漫画优先显示副标题
    "6", //79 下载并行
    "1", //80 启动时检查自定义漫画源的更新
    "0", //81 使用深色背景
    "111111", //82 内置漫画源启用状态,
    "1", //83 完全隐藏屏蔽的作品
    "0", //84 纯黑色模式
    "www.cdnhjk.net,www.cdngwc.cc,www.cdngwc.net,www.cdngwc.club,www.cdnutc.me", //85 jm api domains
    "https://cdn-msp.jmapinodeudzn.net", //86 jm image url
    "gold-usergeneratedcontent.net", //87 hitomi cdn url
    "0", //88 jm auto checkin
    "2.0.26", //89 jm app version
    "", //90 上次手动代理配置
    "0", //91 VPN 自动切换代理
    "0", //92 屏蔽女性向作品
    "", //93 译文字体、字号与色块样式
    "1", //94 翻译请求并发
    "", //95 单书阅读设置
    "", //96 双页首页单张，空值沿用旧隐式设置
    "0", //97 阅读器时间和电量
    "", //98 阅读器图片增强
    "0", //99 首页历史样式：封面/文字
    "", //100 按阅读进度隐藏
    "0", //101 自动保存已加载的评论
    "", //102 界面字体文件 ID，仅引用本机已导入字体
    "1", //103 内置源显示顺序迁移版本
    "0", //104 Rule34Video 启用状态，默认关闭
    "0", //105 MissAV 启用状态，默认关闭
    "0", //106 Hanime 启用状态，默认关闭
    "0", //107 Jable 启用状态，默认关闭
    "0", //108 Iwara 启用状态，默认关闭
    "0", //109 本地 MCP 调试服务器，默认关闭
    "0", //110 MCP 调试局域网访问，默认仅监听 127.0.0.1
    "1", //111 下载队列中单个任务失败后继续下一个（默认开启）
    "0", //112 仅在 Wi-Fi 下自动下载（默认关闭）
    "1", //113 视频列表列数：0 一行一个，1 一行两个，2 一行三个
    "1", //114 在线字幕站搜索总开关（默认开启，站点自带字幕优先）
    "1", //115 subtitlecat 字幕站（默认开启）
    "1", //116 aiyi1 爱译网字幕站（默认开启）
    "0", //117 javzimu 字幕站（易触发验证码，默认关闭）
  ];

  /// 隐式数据, 用于存储一些不需要用户设置的数据, 此数据通常为某些组件的状态, 此设置不应当被同步
  List<String> implicitData = [
    "1;;", //收藏夹状态
    "0", // 双页模式下第一页显示单页
    "0", // 点击关闭按钮时不显示提示
    webUA, // UA
    "0", //3 Hanime Dio 优先只读试验，默认关闭
  ];

  Future<void> writeImplicitData() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("implicitData", implicitData);
  }

  Future<void> readImplicitData() async {
    var s = await SharedPreferences.getInstance();
    var data = s.getStringList("implicitData");
    if (data == null) {
      await writeImplicitData();
      return;
    }
    for (int i = 0; i < data.length && i < implicitData.length; i++) {
      implicitData[i] = data[i];
    }
  }

  ///屏蔽的关键词
  List<String> blockingKeyword = [];

  ///是否第一次使用的判定, 用于显示提示
  List<String> firstUse = [
    "1", //屏蔽关键词1
    "1", //屏蔽关键词2(已废弃)
    "1", //漫画详情页
    "0", //是否进入过app
    "1", //显示本地收藏夹的管理提示
  ];

  int getSearchMode() {
    var modes = ["dd", "da", "ld", "vd"];
    return modes.indexOf(settings[1]);
  }

  Future<void> setSearchMode(int mode) async {
    var modes = ["dd", "da", "ld", "vd"];
    settings[1] = modes[mode];
    await updateSettings();
  }

  Future<void> readSettings(SharedPreferences s) async {
    var settingsFile = File("${App.dataPath}/settings");
    final backupFile = File("${settingsFile.path}.bak");
    final primary = await _readSettingsFile(settingsFile);
    final backup = primary == null ? await _readSettingsFile(backupFile) : null;
    final shared = _validSettingsList(s.getStringList("settings"));
    final st = primary ?? backup ?? shared ?? <String>[];
    for (int i = 0; i < st.length && i < settings.length; i++) {
      settings[i] = st[i];
    }
    if (primary == null && backup != null) {
      // Restore the primary file from the known-good backup before the next
      // write rotates it again.
      try {
        await backupFile.copy(settingsFile.path);
      } catch (e, s) {
        LogManager.addLog(LogLevel.warning, "Settings",
            "Failed to restore settings backup.\n${safeNetworkError(e)}\n$s");
      }
    }
    if (settings[26].length < 2) {
      settings[26] += "0";
    }
    var settingsChanged = _migrateExpiredDomains();
    if (_migrateSourceOrder(settings, st)) {
      settingsChanged = true;
    }
    if (settingsChanged) {
      await updateSettings(false);
    }
    ReaderSettings.instance.restored();
  }

  bool _migrateExpiredDomains() {
    var changed = false;
    const oldJmApiDomains = [
      "www.cdntwice.org",
      "www.cdnsha.org",
      "www.cdnaspa.cc",
      "www.cdnntr.cc",
    ];
    if (_sameDomains(settings[85], oldJmApiDomains)) {
      settings[85] = JmNetwork.builtInApiDomains.join(",");
      changed = true;
    }
    const oldJmImgUrls = {
      "https://cdn-msp3.jmapiproxy1.cc",
      "https://cdn-msp.jmapiproxy3.cc",
      "https://cdn-msp3.jmapiproxy3.cc",
    };
    if (oldJmImgUrls.contains(settings[86].trim())) {
      settings[86] = "https://cdn-msp.jmapinodeudzn.net";
      changed = true;
    }
    if (settings[56] == "https://18comic.vip") {
      settings[56] = "https://jmcomicgo.org";
      changed = true;
    }
    if (settings[89] == "2.0.11") {
      settings[89] = "2.0.26";
      changed = true;
    }
    return changed;
  }

  bool _sameDomains(String value, List<String> domains) {
    var current = value
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (current.length != domains.length) {
      return false;
    }
    for (var i = 0; i < domains.length; i++) {
      if (current[i] != domains[i]) {
        return false;
      }
    }
    return true;
  }

  Future<void> updateSettings([bool syncData = true]) async {
    final snapshot = List<String>.unmodifiable(settings);
    // Serialize only the local file writes so two overlapping snapshots cannot
    // interleave on disk. Do not route local writes through DataMaintenance.run:
    // that global lock is also held by WebDAV sync for its whole network round
    // trip, which would make settings disk writes wait on a slow remote server.
    final operation =
        _settingsWriteQueue.then((_) => _writeSettingsAtomically(snapshot));
    _settingsWriteQueue = operation.then<void>((_) {}, onError: (_, __) {});
    _settingsWriteResult = operation;
    await operation;
    if (identical(this, appdata)) ReaderSettings.instance.restored();
    if (syncData) {
      DataMaintenance.recordSyncRequest();
      if (!DataMaintenance.syncSuppressed) scheduleSettingsSync();
    }
  }

  /// Wait until settings writes already requested by an import or UI update
  /// have reached disk before a dependent sync operation proceeds.
  Future<void> waitForSettingsWrites() => _settingsWriteResult;

  /// Debounce remote uploads so rapid setting toggles trigger one background
  /// sync after the local writes have landed.
  void scheduleSettingsSync(
      {Duration delay = const Duration(seconds: 2),
      Duration timeout = const Duration(seconds: 30)}) {
    if (!identical(this, appdata) || DataMaintenance.syncSuppressed) return;
    _settingsSyncTimer?.cancel();
    _settingsSyncTimer = Timer(delay, () {
      _settingsSyncTimer = null;
      unawaited(_syncSettingsToWebdav(timeout));
    });
  }

  Future<void> _syncSettingsToWebdav(Duration timeout) async {
    try {
      await waitForSettingsWrites();
      await Webdav.uploadData().timeout(timeout);
    } catch (e, s) {
      Log.warning('Settings',
          'Background WebDAV sync failed: ${safeNetworkError(e)}\n$s');
    }
  }

  Future<List<String>?> _readSettingsFile(File file) async {
    if (!await file.exists()) {
      return null;
    }
    try {
      return _validSettingsList(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  List<String>? _validSettingsList(Object? value) {
    try {
      SettingsSchema.decode(value, _defaultSettings, strict: true);
      // Retain the saved length so migrations do not change newly added defaults.
      return List<String>.from(value as List);
    } on FormatException {
      return null;
    }
  }

  bool _migrateSourceOrder(List<String> target, List<String> storedSettings) {
    const migrationVersionIndex = 103;
    if (storedSettings.isEmpty ||
        (storedSettings.length > migrationVersionIndex &&
            storedSettings[migrationVersionIndex] == "1")) {
      return false;
    }
    for (final index in [67, 68, 77]) {
      if (storedSettings.length > index) {
        target[index] = _swapSourcePositions(target[index]);
      }
    }
    target[migrationVersionIndex] = "1";
    return true;
  }

  String _swapSourcePositions(String setting) {
    final values = setting.split(',');
    final picacgIndex = values.indexOf('picacg');
    final nhentaiIndex = values.indexOf('nhentai');
    if (picacgIndex >= 0 && nhentaiIndex >= 0) {
      final picacgValue = values[picacgIndex];
      values[picacgIndex] = values[nhentaiIndex];
      values[nhentaiIndex] = picacgValue;
    }
    return values.join(',');
  }

  /// Unique per write. Two writers must never share a temporary file name:
  /// a cold start can overlap with the previous process that is still saving,
  /// and with a fixed name one writer renames or deletes the other's pending
  /// file, so the loser failed with `PathNotFoundException` and the app showed
  /// a startup error that only went away on 重试.
  static int _settingsTempSequence = 0;
  static bool _staleSettingsTempsChecked = false;

  Future<void> _writeSettingsAtomically(List<String> snapshot) async {
    final settingsFile = File("${App.dataPath}/settings");
    final tempFile =
        File("${settingsFile.path}.tmp.$pid.${_settingsTempSequence++}");
    final backupFile = File("${settingsFile.path}.bak");
    await settingsFile.parent.create(recursive: true);
    try {
      Object? lastError;
      StackTrace? lastStackTrace;
      // A cleanup from another process can still remove the pending file
      // between the write and the rename. Rewriting once is enough, so the
      // user no longer has to press 重试.
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await _replaceSettingsFromTemp(
              settingsFile, tempFile, backupFile, snapshot);
          return;
        } catch (error, stack) {
          lastError = error;
          lastStackTrace = stack;
        }
      }
      Error.throwWithStackTrace(
          lastError!, lastStackTrace ?? StackTrace.current);
    } finally {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (e, s) {
          // Cleanup must not hide a write or replacement error.
          LogManager.addLog(LogLevel.warning, "Settings",
              "Failed to remove temporary settings file.\n${safeNetworkError(e)}\n$s");
        }
      }
      _removeStaleSettingsTemps(settingsFile);
    }
  }

  Future<void> _replaceSettingsFromTemp(File settingsFile, File tempFile,
      File backupFile, List<String> snapshot) async {
    final sink = tempFile.openWrite();
    try {
      sink.write(jsonEncode(snapshot));
      await sink.flush();
    } finally {
      await sink.close();
    }

    // Keep the last known-good file until the complete replacement is
    // ready. A failed write therefore leaves both the original and backup
    // readable.
    // Never replace a known-good backup with a truncated or malformed
    // primary file left by an earlier interrupted write.
    if (await _readSettingsFile(settingsFile) != null) {
      await settingsFile.copy(backupFile.path);
    }
    if (Platform.isWindows && await settingsFile.exists()) {
      await settingsFile.delete();
    }
    await tempFile.rename(settingsFile.path);
  }

  /// Removes temporary files left by a process that died mid-write. Only files
  /// older than the grace period are touched, so a concurrent writer's pending
  /// temporary file is never removed.
  void _removeStaleSettingsTemps(File settingsFile) {
    if (_staleSettingsTempsChecked) return;
    _staleSettingsTempsChecked = true;
    try {
      final fileName = settingsFile.uri.pathSegments.last;
      final prefix = "$fileName.tmp.";
      final now = DateTime.now();
      for (final entity in settingsFile.parent.listSync()) {
        if (entity is! File) continue;
        if (!entity.uri.pathSegments.last.startsWith(prefix)) {
          continue;
        }
        Duration age;
        try {
          age = now.difference(entity.statSync().modified);
        } catch (_) {
          continue;
        }
        if (age.inMinutes < 10) continue;
        try {
          entity.deleteSync();
        } catch (_) {
          // Another process may already have removed it.
        }
      }
    } catch (_) {
      // Stale cleanup is best effort and must never fail a settings write.
    }
  }

  Future<void> writeFirstUse() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("firstUse", firstUse);
  }

  Future<void> writeHistory() async {
    var s = await SharedPreferences.getInstance();
    await s.setStringList("search", searchHistory);
    await s.setStringList("favoriteTags", favoriteTags.toList());
  }

  Future<void> writeData([bool sync = true]) async {
    var s = await SharedPreferences.getInstance();
    for (final entry in {
      'blockingKeyword': List<String>.from(blockingKeyword),
      'firstUse': List<String>.from(firstUse),
      'favoriteTags': favoriteTags.toList(),
    }.entries) {
      if (!await s.setStringList(entry.key, entry.value)) {
        throw FileSystemException('Failed to persist ${entry.key}');
      }
    }
    await updateSettings(false);
    if (sync) {
      DataMaintenance.recordSyncRequest();
      if (!DataMaintenance.syncSuppressed) scheduleSettingsSync();
    }
  }

  Future<bool> readData({bool throwOnError = false}) async {
    var s = await SharedPreferences.getInstance();
    try {
      await readSettings(s);
      searchHistory = s.getStringList("search") ?? [];
      favoriteTags = (s.getStringList("favoriteTags") ?? []).toSet();
      blockingKeyword = s.getStringList("blockingKeyword") ?? [];
      if (s.getStringList("firstUse") != null) {
        var st = s.getStringList("firstUse")!;
        for (int i = 0; i < st.length && i < firstUse.length; i++) {
          firstUse[i] = st[i];
        }
      }
      await readImplicitData();
      return firstUse[3] == "1";
    } catch (e) {
      if (throwOnError) rethrow;
      return false;
    }
  }

  List<String> _exportSettings(bool includeSensitive) {
    final values = List<String>.from(settings);
    // Interface fonts are local files, not portable settings or sync assets.
    values[interfaceFontSettingIndex] = '';
    if (values[ReaderSettingsData.firstPageIndex].isEmpty) {
      values[ReaderSettingsData.firstPageIndex] =
          implicitData[1] == '1' ? '1' : '0';
    }
    return includeSensitive ? values : redactSettingsForExport(values);
  }

  Map<String, dynamic> toJson({bool includeSensitive = false}) => {
        "schemaVersion": SettingsSchema.version,
        // User exports redact credentials. Sync can opt in because it is an
        // authenticated, explicitly configured transport.
        "settings": _exportSettings(includeSensitive),
        "firstUse": firstUse,
        "blockingKeywords": blockingKeyword,
        "favoriteTags": favoriteTags.toList(),
      };

  Future<void> readDataFromJson(Map<String, dynamic> json,
          {bool importHistory = true, bool persist = true}) =>
      DataMaintenance.run(() async {
        if (json['schemaVersion'] != null &&
            json['schemaVersion'] != SettingsSchema.version) {
          throw const FormatException('Unsupported settings schema');
        }
        final rawSettings = json['settings'];
        if (rawSettings is List &&
            rawSettings.length > ReaderSettingsData.index) {
          final raw = rawSettings[ReaderSettingsData.index];
          if (raw is! String)
            throw const FormatException('Invalid book reader settings');
          ReaderSettingsData.decode(raw);
        }
        if (rawSettings is List &&
            rawSettings.length > ImageEnhancementSettings.index) {
          final raw = rawSettings[ImageEnhancementSettings.index];
          if (raw is! String) {
            throw const FormatException('Invalid image enhancement settings');
          }
          ImageEnhancementSettings.decode(raw);
        }
        var newSettings =
            SettingsSchema.decode(json["settings"], _defaultSettings);
        _migrateSourceOrder(
            newSettings, List<String>.from(rawSettings as List));
        var newFirstUse = List<String>.from(json["firstUse"] ?? firstUse);
        final keywords =
            List<String>.from(json['blockingKeywords'] ?? const []);
        final tags = List<String>.from(json['favoriteTags'] ?? const []);
        var downloadPath = settings[22];
        var authRequired = settings[13];
        var interfaceFontId = settings[interfaceFontSettingIndex];
        for (var i = 0; i < settings.length && i < newSettings.length; i++) {
          settings[i] = newSettings[i];
        }
        settings[22] = downloadPath;
        settings[13] = authRequired;
        settings[interfaceFontSettingIndex] = interfaceFontId;
        for (var i = 0; i < firstUse.length && i < newFirstUse.length; i++) {
          firstUse[i] = newFirstUse[i];
        }
        if (importHistory && json["history"] != null) {
          await history.readDataFromJson(json["history"]);
        }
        // Merge imported values with local values, then await the complete
        // settings/database persistence chain before reporting success.
        blockingKeyword = {...keywords, ...blockingKeyword}.toList();
        favoriteTags = {...tags, ...favoriteTags};
        if (persist) await writeData(false);
      }, suppressSync: true, operationName: 'data-import');

  final appSettings = _Settings();
}

var appdata = Appdata();
var notifications = Notifications();

/// clear all data
Future<void> clearAppdata() async {
  return DataMaintenance.run(() async {
    // Do not delete the files while a serialized settings write is still
    // pending; otherwise that write can resurrect the data just cleared.
    final oldAppdata = appdata;
    oldAppdata._settingsSyncTimer?.cancel();
    oldAppdata._settingsSyncTimer = null;
    await oldAppdata._settingsWriteQueue;
    if (Platform.isAndroid) {
      if (await File(ReaderTranslationTasks.path).exists()) {
        await ReaderTranslationTasks.queue.clear();
      }
      await SecretStoreRegistry.instance.delete(TranslationConfig.storageKey);
    }
    if (await File('${App.dataPath}/page_translation.db').exists()) {
      await PageTranslation.instance.clearResults(clearGlossaries: true);
    }
    if (await File('${App.dataPath}/$commentSnapshotDatabaseName').exists()) {
      await CommentSnapshotStore.instance.clearAll();
    }
    if (await File('${App.dataPath}/local_library.db').exists()) {
      final library = LocalLibrary.instance;
      await library.beginRestore();
      try {
        await library.index.clearAll();
      } finally {
        library.finishRestore();
      }
    }
    var s = await SharedPreferences.getInstance();
    await s.clear();
    // Credentials live outside ordinary settings and must follow the same
    // explicit "clear all data" action.
    try {
      await SecretStoreRegistry.instance.delete(webdavUsernameSecret);
      await SecretStoreRegistry.instance.delete(webdavPasswordSecret);
    } catch (error, stack) {
      Log.warning('Settings',
          'Failed to clear WebDAV credentials.\n${safeNetworkError(error)}\n$stack');
    }
    var settingsFile = File("${App.dataPath}/settings");
    if (await settingsFile.exists()) {
      await settingsFile.delete();
    }
    for (final file in [
      File("${settingsFile.path}.bak"),
      ...settingsFile.parent.listSync().whereType<File>().where(
          (file) => file.uri.pathSegments.last.startsWith('settings.tmp')),
    ]) {
      if (await file.exists()) {
        await file.delete();
      }
    }
    await oldAppdata.history.clearHistory();
    await oldAppdata.history.clearBrowsingHistory();
    await InterfaceFontManager.instance.clearLocalFiles();
    appdata = Appdata();
    await appdata.readData();
    await eraseCache();
    await JmNetwork().cookieJar.deleteAll();
    await LocalFavoritesManager().clearAll();
  }, suppressSync: true);
}

class _Settings {
  List<String> get _settings => appdata.settings;

  /// Theme color, index of [colors] (lib/foundation/def.dart)
  int get theme => int.parse(_settings[27]);

  set theme(int value) {
    appdata.settings[27] = value.toString();
  }

  /// Dark Mode, 0/1/2 (system/disabled/enable)
  int get darkMode => int.parse(appdata.settings[32]);

  set darkMode(int value) {
    appdata.settings[32] = value.toString();
  }

  /// 0/1 (detailed/brief)
  int get comicTileDisplayType =>
      int.parse(appdata.settings[44].split(',').first);

  set comicTileDisplayType(int v) {
    var values = appdata.settings[44].split(',');
    if (values.length != 2) {
      values = ['0', '1.0'];
    }
    values[0] = v.toString();
    appdata.settings[44] = values.join(',');
  }

  /// 0/1 (Continuous mode/Paging mode)
  int get comicsListDisplayType => int.parse(appdata.settings[25]);

  set comicsListDisplayType(int value) {
    appdata.settings[25] = value.toString();
  }

  /// build-in comic sources
  bool isComicSourceEnabled(String key) {
    if (key == 'hanime') {
      return appdata.settings[hanimeEnabledSettingIndex] == '1';
    }
    if (key == 'missav') {
      return appdata.settings[missavEnabledSettingIndex] == '1';
    }
    if (key == 'rule34video') {
      return appdata.settings[rule34videoEnabledSettingIndex] == '1';
    }
    if (key == 'jable') {
      return appdata.settings[jableEnabledSettingIndex] == '1';
    }
    if (key == 'iwara') {
      return appdata.settings[iwaraEnabledSettingIndex] == '1';
    }
    var index = builtInSourceSettingsOrder.indexOf(key);
    if (index == -1) {
      throw "Not Found";
    }
    return appdata.settings[82][index] == '1';
  }

  void setComicSourceEnabled(String key, bool enabled) {
    if (isComicSourceEnabled(key) == enabled) return;
    final source =
        ComicSource.builtIn.firstWhere((source) => source.key == key);
    source.invalidateRequests();
    if (key == 'hanime') {
      appdata.settings[hanimeEnabledSettingIndex] = enabled ? '1' : '0';
    } else if (key == 'missav') {
      appdata.settings[missavEnabledSettingIndex] = enabled ? '1' : '0';
    } else if (key == 'rule34video') {
      appdata.settings[rule34videoEnabledSettingIndex] = enabled ? '1' : '0';
    } else if (key == 'jable') {
      appdata.settings[jableEnabledSettingIndex] = enabled ? '1' : '0';
    } else if (key == 'iwara') {
      appdata.settings[iwaraEnabledSettingIndex] = enabled ? '1' : '0';
    } else {
      var index = builtInSourceSettingsOrder.indexOf(key);
      if (index == -1) {
        throw "Not Found";
      }
      appdata.settings[82] =
          appdata.settings[82].setValueAt(enabled ? '1' : '0', index);
    }
    if (enabled) addVideoSourcePageEntries(source);
  }

  List<String> get jmApiDomains => appdata.settings[85]
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  set jmApiDomains(List<String> domains) {
    appdata.settings[85] =
        domains.map((e) => e.trim()).where((e) => e.isNotEmpty).join(',');
  }

  String get jmImgUrlIndex {
    var index = int.tryParse(appdata.settings[37]) ?? 0;
    return index >= 0 && index < JmNetwork.builtInImgUrls.length
        ? appdata.settings[37]
        : "0";
  }

  List<String> get explorePages => appdata.settings[77].split(',');

  set explorePages(List<String> pages) {
    appdata.settings[77] = pages.join(',');
  }

  List<String> get categoryPages => appdata.settings[67].split(',');

  set categoryPages(List<String> pages) {
    appdata.settings[67] = pages.join(',');
  }

  String get initialSearchTarget => appdata.settings[63];

  set initialSearchTarget(String value) {
    appdata.settings[63] = value;
  }

  bool get reduceBrightnessInDarkMode => appdata.settings[18] == "1";

  set reduceBrightnessInDarkMode(bool value) {
    appdata.settings[18] = value ? "1" : "0";
  }

  bool get showPageInfoInReader => appdata.settings[57] == "1";

  set showPageInfoInReader(bool value) {
    appdata.settings[57] = value ? "1" : "0";
  }

  bool get showButtonsInReader => appdata.settings[4] == "1";

  set showButtonsInReader(bool value) {
    appdata.settings[4] = value ? "1" : "0";
  }

  bool get flipPageWithClick => appdata.settings[0] == "1";

  set flipPageWithClick(bool value) {
    appdata.settings[0] = value ? "1" : "0";
  }

  bool get useDarkBackground => appdata.settings[81] == "1";

  set useDarkBackground(bool value) {
    appdata.settings[81] = value ? "1" : "0";
  }

  bool get fullyHideBlockedWorks => appdata.settings[83] == "1";

  set fullyHideBlockedWorks(bool value) {
    appdata.settings[83] = value ? "1" : "0";
  }

  bool get blockFemaleOrientedWorks => appdata.settings[92] == "1";

  set blockFemaleOrientedWorks(bool value) {
    appdata.settings[92] = value ? "1" : "0";
  }

  /// cache size limit in MB
  int get cacheLimit => int.tryParse(appdata.settings[35]) ?? 500;

  set cacheLimit(int value) {
    appdata.settings[35] = value.toString();
  }

  List<String> get networkFavorites => appdata.settings[68].split(',');

  set networkFavorites(List<String> pages) {
    appdata.settings[68] = pages.join(',');
  }
}

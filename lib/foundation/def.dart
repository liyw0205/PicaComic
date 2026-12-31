import 'package:flutter/material.dart';

typedef ActionFunc = void Function();

enum ComicType {
  picacg,
  ehentai,
  jm,
  hitomi,
  htManga,
  htFavorite,
  nhentai,
  other,
  localFolder;

  @override
  toString() => name;
}

const String webUA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36";

//App版本
const appVersion = "5.0.14";

//定义宽屏设备的临界值
const changePoint = 600;
const changePoint2 = 1300;

List<MaterialAccentColor> get colors => [
      Colors.redAccent,
      Colors.pinkAccent,
      Colors.purpleAccent,
      Colors.indigoAccent,
      Colors.blueAccent,
      Colors.cyanAccent,
      Colors.tealAccent,
      Colors.greenAccent,
      Colors.limeAccent,
      Colors.yellowAccent,
      Colors.amberAccent,
      Colors.orangeAccent,
    ];

const builtInSources = [
  "nhentai",
  "ehentai",
  "jm",
  "hitomi",
  "htmanga",
  "picacg",
  "hanime",
  "rule34video",
  "iwara",
  "missav",
  "jable",
];

const rule34videoEnabledSettingIndex = 104;
const missavEnabledSettingIndex = 105;
const hanimeEnabledSettingIndex = 106;
const jableEnabledSettingIndex = 107;
const iwaraEnabledSettingIndex = 108;
const mcpDebugSettingIndex = 109;
const mcpDebugLanSettingIndex = 110;
const videoListColumnsSettingIndex = 113;
const subtitleSitesEnabledSettingIndex = 114;
const subtitleSiteSubtitleCatSettingIndex = 115;
const subtitleSiteAiyi1SettingIndex = 116;
const subtitleSiteJavzimuSettingIndex = 117;

// Keep settings[82] mapped to its historical source slots when display order changes.
const builtInSourceSettingsOrder = [
  "picacg",
  "ehentai",
  "jm",
  "hitomi",
  "htmanga",
  "nhentai"
];

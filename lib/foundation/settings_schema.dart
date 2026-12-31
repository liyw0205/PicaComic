import 'page_translation/translation_style.dart';
import 'reader_settings_data.dart';
import 'image_enhancement_settings.dart';
import 'read_progress_filter_settings.dart';
import 'interface_font_settings.dart';
import 'def.dart';

class SettingsSchema {
  static const version = 1;

  static List<String> decode(Object? value, List<String> defaults,
      {bool strict = false}) {
    if (value is! List || value.isEmpty || value.any((e) => e is! String)) {
      throw const FormatException('Invalid settings list');
    }
    final result = List<String>.from(defaults);
    for (var i = 0; i < value.length && i < result.length; i++) {
      result[i] = value[i] as String;
    }
    void check(int index, bool valid) {
      if (valid) return;
      if (strict) throw FormatException('Invalid setting at index $index');
      result[index] = defaults[index];
    }

    void range(int index, int min, int max) {
      final n = int.tryParse(result[index]);
      check(index, n != null && n >= min && n <= max);
    }

    for (final i in [
      0,
      2,
      3,
      4,
      5,
      6,
      7,
      10,
      11,
      12,
      13,
      14,
      15,
      18,
      20,
      25,
      29,
      30,
      36,
      38,
      42,
      43,
      47,
      49,
      52,
      53,
      55,
      57,
      60,
      61,
      64,
      66,
      70,
      72,
      73,
      78,
      80,
      81,
      83,
      84,
      88,
      91,
      92,
      101,
      103,
      rule34videoEnabledSettingIndex,
      missavEnabledSettingIndex,
      hanimeEnabledSettingIndex,
      jableEnabledSettingIndex,
      iwaraEnabledSettingIndex,
      mcpDebugSettingIndex,
      mcpDebugLanSettingIndex,
      subtitleSitesEnabledSettingIndex,
      subtitleSiteSubtitleCatSettingIndex,
      subtitleSiteAiyi1SettingIndex,
      subtitleSiteJavzimuSettingIndex,
      ReaderSettingsData.statusIndex,
    ]) {
      range(i, 0, 1);
    }
    range(videoListColumnsSettingIndex, 0, 2);
    check(1, const ['dd', 'da', 'ld', 'vd'].contains(result[1]));
    range(9, 1, 6);
    range(16, 0, 10);
    range(17, 0, 99);
    range(19, 0, 10);
    range(23, 0, 4);
    range(27, 0, 12);
    check(26, RegExp(r'^[0-3][01]$').hasMatch(result[26]));
    check(28,
        const ['0', '1', '2', '3', '4', '5', '10', '15'].contains(result[28]));
    range(32, 0, 2);
    range(33, 1, 60);
    range(34, 0, 1000000);
    range(35, 0, 1048576);
    range(37, 0, 99);
    range(39, 0, 10);
    range(40, 0, 50);
    range(41, 0, 2);
    range(46, 0, 9007199254740991);
    range(54, 0, 2);
    range(63, 0, 10000);
    range(65, 0, 10000);
    range(69, 0, 2);
    range(71, 1, 99);
    range(76, 0, 2);
    check(79, const ['1', '2', '4', '6', '8', '16'].contains(result[79]));
    check(50, const ['', 'cn', 'tw', 'en'].contains(result[50]));
    check(82, RegExp(r'^[01]{6}$').hasMatch(result[82]));
    check(99, const ['0', '1'].contains(result[99]));
    final size = double.tryParse(result[74]);
    check(74, size != null && size.isFinite && size >= 0.5 && size <= 3);
    final tile = result[44].split(',');
    final scale = tile.length == 2 ? double.tryParse(tile[1]) : null;
    check(
        44,
        tile.length == 2 &&
            const ['0', '1'].contains(tile[0]) &&
            scale != null &&
            scale.isFinite &&
            scale >= 0.5 &&
            scale <= 3);
    try {
      TranslationStyle.decode(result[93]);
    } on FormatException {
      check(93, false);
    }
    try {
      ReaderSettingsData.decode(result[ReaderSettingsData.index]);
    } on FormatException {
      check(ReaderSettingsData.index, false);
    }
    try {
      ImageEnhancementSettings.decode(result[ImageEnhancementSettings.index]);
    } on FormatException {
      check(ImageEnhancementSettings.index, false);
    }
    try {
      ReadProgressFilterSettings.decode(
          result[ReadProgressFilterSettings.index]);
    } on FormatException {
      check(ReadProgressFilterSettings.index, false);
    }
    check(
        ReaderSettingsData.firstPageIndex,
        const ['', '0', '1']
            .contains(result[ReaderSettingsData.firstPageIndex]));
    check(
        interfaceFontSettingIndex,
        result[interfaceFontSettingIndex].isEmpty ||
            RegExp(r'^[a-f0-9]{64}$')
                .hasMatch(result[interfaceFontSettingIndex]));
    return result;
  }
}

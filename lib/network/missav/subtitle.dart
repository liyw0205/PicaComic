import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;

class MissAvSubtitleCue {
  const MissAvSubtitleCue(this.startMs, this.endMs, this.text);

  final int startMs;
  final int endMs;
  final String text;
}

class MissAvSubtitle {
  const MissAvSubtitle(this.name, this.cues);

  final String name;
  final List<MissAvSubtitleCue> cues;

  static const maxBytes = 2 * 1024 * 1024;
  static const maxCues = 20000;
  static const maxCueTextLength = 2000;

  static MissAvSubtitle parse(Uint8List bytes, String fileName) {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw const FormatException('字幕文件为空或超过 2 MiB');
    }
    final extension = fileName.toLowerCase().split('.').last;
    if (!{'srt', 'vtt'}.contains(extension)) {
      throw const FormatException('仅支持 SRT 和 WebVTT 字幕');
    }
    final text = _decode(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final blocks = text.split(RegExp(r'\n[ \t]*\n+'));
    final cues = <MissAvSubtitleCue>[];
    for (final block in blocks) {
      final lines = block.split('\n');
      final header = lines.first.trim();
      if (RegExp(r'^NOTE(?:\s|$)').hasMatch(header) ||
          header == 'STYLE' ||
          header == 'REGION') {
        continue;
      }
      final timingIndex = lines.indexWhere((line) => line.contains('-->'));
      if (timingIndex < 0) continue;
      final timing = lines[timingIndex].split('-->');
      if (timing.length != 2) continue;
      final start = _timeMs(timing.first.trim());
      final end = _timeMs(timing.last.trim().split(RegExp(r'\s+')).first);
      if (start == null || end == null || end <= start) continue;
      final content = lines.skip(timingIndex + 1).join('\n').trim();
      final safe = _plainText(content);
      if (safe.isEmpty || safe.length > maxCueTextLength) continue;
      cues.add(MissAvSubtitleCue(start, end, safe));
      if (cues.length > maxCues) {
        throw const FormatException('字幕条目过多');
      }
    }
    if (cues.isEmpty) throw const FormatException('没有找到有效字幕');
    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    return MissAvSubtitle(fileName, List.unmodifiable(cues));
  }

  static String _decode(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
      return _decodeUtf16(bytes.sublist(2), Endian.little);
    }
    if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
      return _decodeUtf16(bytes.sublist(2), Endian.big);
    }
    final payload = bytes.length >= 3 &&
            bytes[0] == 0xef &&
            bytes[1] == 0xbb &&
            bytes[2] == 0xbf
        ? bytes.sublist(3)
        : bytes;
    try {
      return utf8.decode(payload);
    } on FormatException {
      throw const FormatException('仅支持 UTF-8 和带 BOM 的 UTF-16 字幕');
    }
  }

  static String _decodeUtf16(Uint8List bytes, Endian endian) {
    if (bytes.length.isOdd) throw const FormatException('无效的 UTF-16 字幕');
    final units = <int>[];
    for (var index = 0; index < bytes.length; index += 2) {
      units.add(endian == Endian.little
          ? bytes[index] | bytes[index + 1] << 8
          : bytes[index] << 8 | bytes[index + 1]);
    }
    return String.fromCharCodes(units);
  }

  static int? _timeMs(String value) {
    final match =
        RegExp(r'^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:[.,](\d{1,3}))?$')
            .firstMatch(value);
    if (match == null) return null;
    final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
    final minutes = int.tryParse(match.group(2)!) ?? 0;
    final seconds = int.tryParse(match.group(3)!) ?? 0;
    if (minutes > 59 || seconds > 59) return null;
    final fraction = (match.group(4) ?? '').padRight(3, '0');
    final milliseconds = int.tryParse(fraction) ?? 0;
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 + milliseconds;
  }

  static String _plainText(String value) =>
      html
          .parseFragment(value.replaceAll(
              RegExp(r'<br\s*/?>', caseSensitive: false), '\n'))
          .text
          ?.trim() ??
      '';
}

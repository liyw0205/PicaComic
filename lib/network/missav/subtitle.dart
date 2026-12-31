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
    if (!{'srt', 'vtt', 'ass', 'ssa'}.contains(extension)) {
      throw const FormatException('仅支持 SRT、WebVTT 和 ASS/SSA 字幕');
    }
    final text = _decode(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (extension == 'ass' || extension == 'ssa' || text.contains('[Events]')) {
      return _parseAss(fileName, text);
    }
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

  static MissAvSubtitle _parseAss(String fileName, String text) {
    var format = const <String>[
      'Layer', 'Start', 'End', 'Style', 'Name', 'MarginL', 'MarginR',
      'MarginV', 'Effect', 'Text',
    ];
    var inEvents = false;
    final cues = <MissAvSubtitleCue>[];
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.startsWith('[')) {
        inEvents = line.toLowerCase() == '[events]';
        continue;
      }
      if (!inEvents || line.isEmpty || line.startsWith(';')) continue;
      if (line.toLowerCase().startsWith('format:')) {
        format = [
          for (final part in line.substring(7).split(',')) part.trim().toLowerCase()
        ];
        continue;
      }
      if (!line.toLowerCase().startsWith('dialogue:')) continue;
      final parts = line.substring(9).trimLeft().split(',');
      if (parts.length < format.length && format.last == 'text') {
        // Text is the final field; preserve commas inside dialogue text.
      }
      final startIdx = format.indexOf('start');
      final endIdx = format.indexOf('end');
      final textIdx = format.indexOf('text');
      if (startIdx < 0 || endIdx < 0 || textIdx < 0) continue;
      if (parts.length <= textIdx || textIdx < 0) continue;
      final start = _assTimeMs(parts[startIdx].trim());
      final end = _assTimeMs(parts[endIdx].trim());
      if (start == null || end == null || end <= start) continue;
      final rawText = textIdx == format.length - 1
          ? parts.sublist(textIdx).join(',')
          : parts[textIdx];
      // Drop override blocks ({\an8} etc.), keep position of \N line breaks,
      // and ignore comment lines (marked with Comment: rather than Dialogue:).
      final plain = rawText
          .replaceAll(RegExp(r'\{[^}]*\}'), '')
          .replaceAll(RegExp(r'\\[Nnh]'), '\n')
          .replaceAll('\\"', '"');
      final safe = _plainText(plain).trim();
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

  static int? _assTimeMs(String value) {
    final match =
        RegExp(r'^(\d{1,3}):(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?$')
            .firstMatch(value);
    if (match == null) return null;
    final hours = int.tryParse(match.group(1)!) ?? 0;
    final minutes = int.tryParse(match.group(2)!) ?? 0;
    final seconds = int.tryParse(match.group(3)!) ?? 0;
    if (minutes > 59 || seconds > 59) return null;
    final fraction = (match.group(4) ?? '').padRight(3, '0');
    final milliseconds = int.tryParse(fraction) ?? 0;
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 + milliseconds;
  }

  /// Builds a subtitle from raw cue seconds/text, e.g. WebVTT cues read from
  /// the page's text tracks. Invalid/empty cues are skipped; the same limits
  /// as file parsing apply, so untrusted page data stays bounded.
  static MissAvSubtitle? fromSeconds(String name, Iterable<Object?> rawCues) {
    final cues = <MissAvSubtitleCue>[];
    for (final raw in rawCues) {
      if (raw is! Map) continue;
      final start = raw['start'], end = raw['end'], text = raw['text'];
      if (start is! num ||
          end is! num ||
          text is! String ||
          !start.isFinite ||
          !end.isFinite) {
        continue;
      }
      final startMs = (start * 1000).round();
      final endMs = (end * 1000).round();
      if (startMs < 0 ||
          endMs <= startMs ||
          endMs > 7 * 24 * 60 * 60 * 1000) {
        continue;
      }
      final safe = _plainText(
              text.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n'))
          .trim();
      if (safe.isEmpty || safe.length > maxCueTextLength) continue;
      cues.add(MissAvSubtitleCue(startMs, endMs, safe));
      if (cues.length > maxCues) return null;
    }
    if (cues.isEmpty) return null;
    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    return MissAvSubtitle(name, List.unmodifiable(cues));
  }

  /// Decodes raw subtitle bytes (UTF-8 / UTF-16 BOM, single-byte fallback)
  /// before timing normalization and re-encoding to UTF-8.
  static String decodeTextForNormalize(Uint8List bytes) => _decode(bytes);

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
      // Best-effort single-byte fallback for legacy non-BOM files so subtitle
      // loading degrades to partially garbled text rather than failing outright.
      return latin1.decode(payload);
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

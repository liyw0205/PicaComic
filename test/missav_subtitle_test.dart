import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/subtitle.dart';

void main() {
  test('parses SRT timestamps, multiline text and overlapping cues', () {
    final subtitle = MissAvSubtitle.parse(Uint8List.fromList(utf8.encode('''
2
00:00:02,500 --> 00:00:04,000
Second <i>line</i>

1
00:00:01,050 --> 00:00:03,000
First<br>line &amp; more
''')), 'captions.srt');

    expect(subtitle.cues.map((cue) => cue.startMs), [1050, 2500]);
    expect(subtitle.cues.first.text, 'First\nline & more');
    expect(subtitle.cues.last.text, 'Second line');
  });

  test('parses WebVTT headers, cue settings and short timestamps', () {
    final subtitle =
        MissAvSubtitle.parse(Uint8List.fromList(utf8.encode('''WEBVTT

00:01.5 --> 00:03.250 align:start
Hello

00:01:03.010 --> 00:01:04.000
Later
''')), 'captions.vtt');

    expect(subtitle.cues.map((cue) => cue.startMs), [1500, 63010]);
    expect(subtitle.cues.first.endMs, 3250);
  });

  test('decodes UTF-16 little endian and UTF-8 BOM', () {
    const text = 'WEBVTT\n\n00:00.000 --> 00:01.000\n你好';
    final utf16 = Uint8List.fromList([
      0xff,
      0xfe,
      for (final unit in text.codeUnits) ...[unit & 0xff, unit >> 8]
    ]);
    final subtitle = MissAvSubtitle.parse(utf16, 'unicode.vtt');
    expect(subtitle.cues.single.text, '你好');
    expect(
        MissAvSubtitle.parse(
                Uint8List.fromList([0xef, 0xbb, 0xbf, ...utf8.encode(text)]),
                'unicode.vtt')
            .cues
            .single
            .text,
        '你好');
    final utf16be = Uint8List.fromList([
      0xfe,
      0xff,
      for (final unit in text.codeUnits) ...[unit >> 8, unit & 0xff]
    ]);
    expect(MissAvSubtitle.parse(utf16be, 'unicode.vtt').cues.single.text, '你好');
  });

  test('rejects unsupported, empty, malformed and oversized subtitle files',
      () {
    expect(() => MissAvSubtitle.parse(Uint8List(0), 'captions.srt'),
        throwsFormatException);
    expect(
        () => MissAvSubtitle.parse(
            Uint8List.fromList(utf8.encode('00:00:00 --> 00:00:01\nText')),
            'captions.ass'),
        throwsFormatException);
    expect(
        () => MissAvSubtitle.parse(
            Uint8List.fromList(utf8.encode('not a subtitle')), 'captions.srt'),
        throwsFormatException);
    expect(
        () => MissAvSubtitle.parse(
            Uint8List.fromList([0xff, 0x00, 0x80]), 'invalid.srt'),
        throwsFormatException);
    expect(
        () => MissAvSubtitle.parse(
            Uint8List(MissAvSubtitle.maxBytes + 1), 'captions.srt'),
        throwsFormatException);
  });

  test('bounds subtitle cue count and per-cue text size', () {
    final large = StringBuffer();
    for (var index = 0; index <= MissAvSubtitle.maxCues; index++) {
      large
        ..writeln()
        ..writeln('00:00:00,000 --> 00:00:01,000')
        ..writeln('cue $index');
    }
    expect(
        () => MissAvSubtitle.parse(
            Uint8List.fromList(utf8.encode(large.toString())), 'many.srt'),
        throwsFormatException);

    final longCue = '00:00:00,000 --> 00:00:01,000\n'
        '${List.filled(MissAvSubtitle.maxCueTextLength + 1, 'x').join()}';
    expect(
        () => MissAvSubtitle.parse(
            Uint8List.fromList(utf8.encode(longCue)), 'long.srt'),
        throwsFormatException);
  });

  test('ignores WebVTT comments and rejects trailing timestamp junk', () {
    final subtitle =
        MissAvSubtitle.parse(Uint8List.fromList(utf8.encode('''WEBVTT

NOTE example cue that must not be displayed
00:00.000 --> 00:01.000
Comment

00:00:02,1234 --> 00:00:04,000
Invalid fraction

00:00:02,000junk --> 00:00:04,000
Invalid timestamp

00:00:05.000 --> 00:00:06.000 align:start
Valid &#39;subtitle&#39;
''')), 'captions.vtt');
    expect(subtitle.cues, hasLength(1));
    expect(subtitle.cues.single.text, "Valid 'subtitle'");
  });
}

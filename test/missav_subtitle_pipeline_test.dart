import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/network/missav/subtitle.dart';
import 'package:pica_comic/network/missav/subtitle_cache.dart';
import 'package:pica_comic/network/missav/subtitle_source.dart';
import 'package:pica_comic/network/missav/subtitle_translation.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object? value, {int status = 200}) =>
    ResponseBody.fromBytes(utf8.encode(jsonEncode(value)), status, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType]
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('subtitle code strip and track preference', () {
    expect(missAvSubtitleCode('SSIS-001-Chinese-Subtitle'), 'SSIS-001');
    expect(missAvSubtitleCode('https://missav.ai/cn/sone-543-uncensored-leak'),
        'sone-543');
    final tracks = [
      {'index': 0, 'label': 'English', 'language': 'en', 'fromEngine': false},
      {'index': 1, 'label': '简体中文', 'language': 'zh-CN', 'fromEngine': false},
    ];
    expect(pickMissAvSubtitleTrack(tracks, target: '简体中文')?.index, 1);
    expect(pickMissAvSubtitleTrack(tracks, target: 'English')?.index, 0);
    expect(pickMissAvSubtitleTrack(tracks)?.language, 'zh-CN');
  });

  test('language matching distinguishes traditional and simplified', () {
    expect(subtitleLanguageMatchesTarget('zh-CN', '', '简体中文'), isTrue);
    expect(subtitleLanguageMatchesTarget('zh-TW', '', '简体中文'), isFalse);
    expect(subtitleLanguageMatchesTarget('zh-TW', '', '繁體中文'), isTrue);
    expect(subtitleLanguageMatchesTarget('en', 'English', '简体中文'), isFalse);
    expect(subtitleLanguageMatchesTarget('en', 'English', 'English'), isTrue);
    expect(subtitleLanguageMatchesTarget('zh-TW', '繁體中文', '繁體中文'), isTrue);
    expect(subtitleLanguageMatchesTarget('zh-CN', '简体中文', '繁體中文'), isFalse);
  });

  test('raw page cues are bounded and sanitized', () {
    final subtitle = MissAvSubtitle.fromSeconds('Online', [
      {'start': 1.25, 'end': 2.5, 'text': '<b>Hello</b><br>world'},
      {'start': 3.0, 'end': 2.0, 'text': 'invalid'},
      {'start': 3.0, 'end': 4.0, 'text': '  '},
      {'start': 4.0, 'end': 5.0, 'text': 'Next'},
    ]);
    expect(subtitle, isNotNull);
    expect(subtitle!.cues.length, 2);
    expect(subtitle.cues.first.startMs, 1250);
    expect(subtitle.cues.first.text, 'Hello\nworld');
    expect(subtitle.cues.last.text, 'Next');
  });

  test('cache roundtrip keeps original and translated cues', () async {
    final dir = await Directory.systemTemp.createTemp('pica_sub_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = MissAvSubtitleCache(dir.path);
    final original = [
      const MissAvSubtitleCue(0, 1000, 'Hello'),
      const MissAvSubtitleCue(1000, 2000, 'World'),
    ];
    final translated = [
      const MissAvSubtitleCue(0, 1000, '你好'),
      const MissAvSubtitleCue(1000, 2000, '世界'),
    ];
    await cache.save(
        'missav:SSIS-001',
        MissAvSubtitleCacheRecord(
            name: 'English',
            language: 'en',
            original: original,
            translated: translated,
            translationDigest: 'digest',
            translationTarget: '简体中文',
            updatedAt: DateTime.utc(2026, 1, 2)));
    final loaded = await cache.load('missav:SSIS-001');
    expect(loaded, isNotNull);
    expect(loaded!.name, 'English');
    expect(loaded.original.map((c) => c.text), ['Hello', 'World']);
    expect(loaded.translated!.map((c) => c.text), ['你好', '世界']);
    expect(loaded.matchesTranslation('digest', '简体中文'), isTrue);
    expect(loaded.matchesTranslation('other', '简体中文'), isFalse);
    expect(await cache.load('missav:missing'), isNull);
  });

  test('translation batches preserve cue timing and order', () async {
    final adapter = _Adapter((options) {
      final request = options.data as Map;
      final lines =
          ((request['messages'] as List).last['content'] as String);
      final decoded = jsonDecode(lines) as Map;
      final input = (decoded['lines'] as List).cast<String>();
      return _json({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'translations': [for (final line in input) '译:$line']
              })
            }
          }
        ]
      });
    });
    final client = Dio()..httpClientAdapter = adapter;
    addTearDown(() => client.close(force: true));
    final config = TranslationConfig(
        'https://example.test/v1', 'model', 'key', '简体中文');
    final cues = [
      for (var i = 0; i < 45; i++)
        MissAvSubtitleCue(i * 1000, i * 1000 + 900, 'line $i')
    ];
    final result = await translateMissAvSubtitle(
        cues: cues, config: config, client: client);
    expect(result.length, 45);
    expect(result.first.startMs, 0);
    expect(result.first.endMs, 900);
    expect(result.first.text, '译:line 0');
    expect(result.last.startMs, 44000);
    expect(result.last.text, '译:line 44');
    expect(adapter.requests.length, 2,
        reason: '45 cues split into the 40-line batch and the remainder');
  });

  test('getav fetch validates code, host pin, and parses VTT', () async {
    var apiHits = 0, fileHits = 0;
    final adapter = _Adapter((options) {
      if (options.uri.host == 'getav.net') {
        apiHits++;
        return _json({
          'id': 'ssis-001',
          'title': 'SSIS-001 title',
          'videoSources': [
            {'url': 'https://cdn.surrit.com/video/ssis-001/master.m3u8'}
          ],
          'subtitles': [
            {
              'language': 'zh',
              'format': 'vtt',
              'filePath': 'https://cdn.surrit.com/subs/ssis-001.vtt',
              'isVerified': true,
              'qualityScore': 100
            }
          ]
        });
      }
      fileHits++;
      return ResponseBody.fromBytes(
          utf8.encode('WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n你好\n'), 200);
    });
    final client = Dio()..httpClientAdapter = adapter;
    addTearDown(() => client.close(force: true));
    final source = MissAvSubtitleSource(dioFactory: (base) => client);
    final fetched = await source.fetchFromGetav('ssis-001',
        target: '简体中文');
    expect(fetched, isNotNull);
    expect(fetched!.subtitle.cues.single.text, '你好');
    expect(apiHits, 1);
    expect(fileHits, 1);
    expect(adapter.requests.last.uri.host, 'cdn.surrit.com');
  });

  test('getav fetch rejects a code mismatch and a foreign subtitle host',
      () async {
    final adapter = _Adapter((options) => _json({
          'id': 'ssis-999',
          'title': 'SSIS-999 other',
          'videoSources': [
            {'url': 'https://cdn.surrit.com/video/ssis-999/master.m3u8'}
          ],
          'subtitles': [
            {'language': 'zh', 'format': 'vtt', 'filePath': 'https://evil.test/x.vtt'}
          ]
        }));
    final client = Dio()..httpClientAdapter = adapter;
    addTearDown(() => client.close(force: true));
    final source = MissAvSubtitleSource(dioFactory: (base) => client);
    expect(await source.fetchFromGetav('ssis-001', target: '简体中文'), isNull);
  });

  test('getav picks the subtitle in the requested language first', () async {
    final used = <String>[];
    final adapter = _Adapter((options) {
      if (options.uri.host == 'getav.net') {
        return _json({
          'id': 'ssis-001',
          'title': 'SSIS-001 title',
          'videoSources': [
            {'url': 'https://cdn.surrit.com/video/ssis-001/master.m3u8'}
          ],
          // The API lists English first; the target language must still win.
          'subtitles': [
            {
              'language': 'en',
              'format': 'vtt',
              'filePath': 'https://cdn.surrit.com/subs/ssis-001.en.vtt',
              'isVerified': true,
              'qualityScore': 500
            },
            {
              'language': 'zh',
              'format': 'vtt',
              'filePath': 'https://cdn.surrit.com/subs/ssis-001.zh.vtt',
              'isVerified': true,
              'qualityScore': 100
            }
          ]
        });
      }
      used.add(options.uri.path);
      return ResponseBody.fromBytes(
          utf8.encode('WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n文本\n'), 200);
    });
    final client = Dio()..httpClientAdapter = adapter;
    addTearDown(() => client.close(force: true));
    final source = MissAvSubtitleSource(dioFactory: (base) => client);

    final fetched =
        await source.fetchFromGetav('ssis-001', target: '简体中文');
    expect(fetched, isNotNull);
    expect(fetched!.language, 'zh');
    expect(used, ['/subs/ssis-001.zh.vtt']);

    used.clear();
    final english = await source.fetchFromGetav('ssis-001', target: 'English');
    expect(english!.language, 'en');
    expect(used, ['/subs/ssis-001.en.vtt']);
  });
}
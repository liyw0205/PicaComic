import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/subtitle.dart';
import 'package:pica_comic/network/missav/subtitle_sites.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

Dio Function(BaseOptions) _factory(Map<String, dynamic> Function(String host, String path, Map<String, dynamic> query) routes) {
  return (base) {
    final dio = Dio(base);
    dio.httpClientAdapter = _FakeAdapter((options) async {
      final result = routes(
          options.uri.host, options.uri.path, options.uri.queryParameters);
      final status = result['status'] as int? ?? 200;
      final body = result['body'];
      final bytes = body is List<int>
          ? Uint8List.fromList(body)
          : Uint8List.fromList(utf8.encode('$body'));
      return ResponseBody.fromBytes(bytes, status, headers: {
        'content-type': ['application/octet-stream'],
      });
    });
    return dio;
  };
}

const _settingsAll = SubtitleSiteSettings(
    enabled: true, subtitleCat: true, aiyi1: true, javzimu: true);

void main() {
  test('code extraction and relevance filter reject unrelated results', () {
    expect(extractSubtitleSearchCode('SSIS-001-chinese-subtitle'), 'SSIS-001');
    expect(extractSubtitleSearchCode('https://missav.ai/cn/ssis-001'),
        'SSIS-001');
    expect(extractSubtitleSearchCode('42/fixture', 'SSIS-001 中文字幕'),
        'SSIS-001');
    expect(extractSubtitleSearchCode('FC2-PPV-123456'), 'FC2-PPV-123456');
    expect(extractSubtitleSearchCode('42/fixture', '普通标题'), isNull);
    expect(subtitleTitleMatchesCode('SSIS-001 T (translated)', 'SSIS-001'), isTrue);
    expect(subtitleTitleMatchesCode('SSIS001.FHD-zh-CN.srt', 'SSIS-001'), isTrue);
    expect(subtitleTitleMatchesCode('UFD-725 (translated)', 'SSIS-001'), isFalse);
  });

  test('ASS/SSA parses dialogue, strips overrides, handles commas and BOM', () {
    const ass = '''
[Script Info]
Title: Fixture
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Comment: 0,0:00:00.00,0:00:09.00,Default,,0,0,0,,comment must be ignored
Dialogue: 0,0:00:01.50,0:00:04.25,Default,,0,0,0,,{\\an8}第一行\\N第二行,含逗号
Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\\i1}斜体{\\i0}
Dialogue: 0,0:00:06.50,0:00:06.10,Default,,0,0,0,,反向时间丢弃
''';
    final sub = MissAvSubtitle.parse(utf8.encode(ass), 'clip.ASS');
    expect(sub.cues, hasLength(2));
    expect(sub.cues.first.startMs, 1500);
    expect(sub.cues.first.endMs, 4250);
    expect(sub.cues.first.text, '第一行\n第二行,含逗号');
    expect(sub.cues.last.text, '斜体');
    final withBom = utf8.encode('﻿$ass');
    expect(MissAvSubtitle.parse(withBom, 'a.ssa').cues, hasLength(2));
  });

  test('candidate ranking prefers target language then Chinese variants', () {
    final items = [
      const SubtitleSiteCandidate(
          site: 's', siteLabel: 's', title: 'en', detailUrl: 'https://www.subtitlecat.com/a.html', downloadUrl: '', language: 'en'),
      const SubtitleSiteCandidate(
          site: 's', siteLabel: 's', title: 'tw', detailUrl: 'https://www.subtitlecat.com/b.html', downloadUrl: '', language: 'zh-hant'),
      const SubtitleSiteCandidate(
          site: 's', siteLabel: 's', title: 'cn', detailUrl: 'https://www.subtitlecat.com/c.html', downloadUrl: '', language: 'zh-hans'),
    ];
    expect(rankSubtitleSiteCandidates(items, '简体中文').first.title, 'cn');
    expect(rankSubtitleSiteCandidates(items, 'English').first.title, 'en');
    expect(rankSubtitleSiteCandidates(items, '繁體中文').first.title, 'tw');
  });

  test('timing normalization fixes fullwidth colons, arrows and long ms', () {
    const raw = '1\r\n00：00：01,1234 —> 00：00：02：500 extra\r\n你好 00:11:22\r\n';
    final norm = normalizeSubtitleTimingText(raw);
    expect(norm, contains('00:00:01,123 --> 00:00:02,500 extra'));
    expect(norm, contains('你好 00:11:22'));
    final sub = MissAvSubtitle.parse(utf8.encode(norm), 'norm.srt');
    expect(sub.cues.single.text, '你好 00:11:22');
  });

  test('subtitlecat search, detail resolution and fallback to second link',
      () async {
    final requested = <String>[];
    final service = SubtitleSiteSearchService(dioFactory: _factory((host, path, q) {
      requested.add('$host$path');
      if (path == '/index.php') {
        return {
          'body': '''
<html><body><table>
<tr><td>1</td><td><a href="subs/1707/ssis-001.html">ssis-001-zh</a></td><td>Size 50 KB</td></tr>
<tr><td>2</td><td><a href="subs/1708/ufd-725.html">ufd-725</a></td><td>Size 99 KB</td></tr>
</table></body></html>'''
        };
      }
      if (path == '/subs/1707/ssis-001.html') {
        return {
          'body': '''
<html><body>
<div id="download_zh-CN_wrap"><a id="download_zh-CN" href="/subs/266/ssis-001-zh-CN.srt" class="green-link">Download</a></div>
<div id="download_en_wrap"><a id="download_en" href="/subs/256/ssis-001-en.srt" class="green-link">Download</a></div>
</body></html>'''
        };
      }
      if (path == '/subs/266/ssis-001-zh-CN.srt') {
        // First preferred candidate fails -> service falls back to English
        // and returns it (then AI translation can run on non-Chinese).
        return {'status': 404, 'body': 'not found'};
      }
      if (path == '/subs/256/ssis-001-en.srt') {
        return {
          'body':
              '1\n00:00:00,500 --> 00:00:02,000\nHello world\n\n2\n00:00:02,500 --> 00:00:04,000\nSecond line\n'
        };
      }
      return {'status': 404, 'body': ''};
    }));

    final results = await service.search('SSIS-001',
        target: '简体中文', settings: _settingsAll);
    expect(results, hasLength(1));
    expect(results.single.detailUrl,
        'https://www.subtitlecat.com/subs/1707/ssis-001.html');

    final fetched = await service.download(results.single, target: '简体中文');
    expect(fetched, isNotNull);
    expect(fetched!.language, 'en');
    expect(fetched.subtitle.cues, hasLength(2));
    expect(fetched.subtitle.cues.first.text, 'Hello world');
    expect(requested.where((u) => u.contains('ufd-725')), isEmpty);
  });

  test('subtitlecat language falls back to row text before ranking',
      () async {
    final service =
        SubtitleSiteSearchService(dioFactory: _factory((host, path, q) {
      if (host.contains('subtitlecat') && path == '/index.php') {
        return {
          'body': '''
<html><body><table>
<tr><td>1</td><td><a href="subs/1875/cawb-086-c.html">CAWB-086-C(Transub.cc)</a></td>
<td>CAWB-086-C(Transub.cc) (translated from Chinese) Size 40 KB</td></tr>
<tr><td>2</td><td><a href="subs/1876/cawb-086-ja.html">CAWB-086-ja(Banas.cc)</a></td>
<td>CAWB-086-ja(Banas.cc) (translated from Japanese) Size 44 KB</td></tr>
</table></body></html>'''
        };
      }
      return {'status': 404, 'body': ''};
    }));

    final results = await service.search('CAWB-086',
        target: '简体中文', settings: _settingsAll);
    expect(results, isNotEmpty);
    // The Chinese-origin entry has no language token in its anchor text; the
    // row text still identifies it, otherwise the Japanese entry wins.
    expect(results.first.detailUrl, contains('/subs/1875/'));
    expect(results.first.language, 'zh');
    expect(results.map((c) => c.language), contains('ja'));
  });

  test('aiyi1 search resolves direct CDN .srt and rejects external links',
      () async {
    final service = SubtitleSiteSearchService(dioFactory: _factory((host, path, q) {
      if (path == '/') {
        return {
          'body': '''
<html><body>
<article class="post-wrapper"><h2><a href="https://www.aiyi1.com/6098.html">SSIS-001 (中文)</a></h2>
<p class="excerpt">字幕格式：SRT 字幕语种：中文简体 匹配视频：SSIS-001</p></article>
<article class="post-wrapper"><h2><a href="https://www.aiyi1.com/12147.html">UFD-725 (中文)</a></h2>
<p class="excerpt">字幕格式：SRT 字幕语种：中文简体</p></article>
</body></html>'''
        };
      }
      if (path == '/6098.html') {
        return {
          'body': '''
<html><body><h1>SSIS-001</h1>
<p><a href="https://pan.baidu.com/s/xxxx">百度网盘下载</a></p>
<p><a href="https://a.hinimg.com/aiyi-files/2026/02/SSIS001-zh-CN.srt">下载字幕 | 61KB</a></p>
</body></html>'''
        };
      }
      if (host == 'a.hinimg.com' && path.endsWith('.srt')) {
        return {
          'body':
              '1\n00:00:01,000 --> 00:00:03,000\n简体中文字幕\n'
        };
      }
      return {'status': 404, 'body': ''};
    }));

    final fetched = await service.fetchBest('SSIS-001',
        target: '简体中文', settings: _settingsAll);
    expect(fetched, isNotNull);
    expect(fetched!.language, 'zh-hans');
    expect(fetched.subtitle.cues.single.text, '简体中文字幕');
  });

  test('javzimu captcha_required is skipped without throwing', () async {
    final service = SubtitleSiteSearchService(dioFactory: _factory((host, path, q) {
      if (host.contains('javzimu')) {
        return {
          'status': 403,
          'body': jsonEncode({
            'error': 'Search verification required.',
            'captcha_required': true,
            'remaining': 0,
          })
        };
      }
      return {'status': 404, 'body': ''};
    }));
    final results = await service.search('SSIS-001',
        settings: const SubtitleSiteSettings(
            enabled: true, subtitleCat: false, aiyi1: false, javzimu: true));
    expect(results, isEmpty);
  });

  test('disabled master switch performs zero network requests', () async {
    var called = 0;
    final service = SubtitleSiteSearchService(dioFactory: (base) {
      called++;
      return Dio(base);
    });
    final fetched = await service.fetchBest('SSIS-001',
        settings: const SubtitleSiteSettings(
            enabled: false, subtitleCat: true, aiyi1: true, javzimu: false));
    expect(fetched, isNull);
    expect(called, 0);
  });
}

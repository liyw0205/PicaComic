import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/built_in/missav.dart' show missav;
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';

void main() {
  test('parses video cards and pagination from MissAV markup', () {
    const page = '''
      <main>
        <div><a class="thumbnail group" href="/dm26/en/ssis-001/" title="Sample title">
          <img data-src="https://cdn.example/ssis-001.jpg">
          <span class="duration">01:20:00</span>
        </a><a href="/dm26/en/ssis-001/">Sample title</a></div>
        <a href="/dm26/en/new?page=4">4</a>
      </main>
    ''';

    final videos = MissAvParser.videoList(page,
        pageUrl: 'https://missav.ai/dm26/en/new?page=1');
    expect(videos, hasLength(1));
    expect(videos.single.id, 'ssis-001');
    expect(videos.single.title, 'Sample title');
    expect(videos.single.cover, 'https://cdn.example/ssis-001.jpg');
    expect(videos.single.duration, '01:20:00');
    expect(videos.single.url, 'https://missav.ai/dm26/en/ssis-001/');
    expect(
        MissAvParser.lastPage(page,
            pageUrl: 'https://missav.ai/dm26/en/new?page=1'),
        4);
  });

  test('rejects non-video routes and off-site IDs', () {
    expect(MissAvParser.idOf('/dm26/en/genres/drama'), isNull);
    expect(MissAvParser.idOf('https://example.org/ja/ssis-001'), isNull);
    expect(MissAvParser.idOf('/dm26/en/ssis-001/'), 'ssis-001');
    expect(missav.idMatcher!.hasMatch('https://missav.ai/cn/chinese-subtitle'),
        false);
  });

  test('builds canonical video URLs from slug IDs', () {
    expect(MissAvVideoUrl.urlFor('ssis-001'), 'https://missav.ai/cn/ssis-001');
  });

  test('normalizes bare and canonical MissAV download targets', () {
    final matcher = RegExp(missav.matchBriefIdReg!);
    expect(matcher.firstMatch('ssis-001')?.group(1), 'ssis-001');
    expect(matcher.firstMatch('https://missav.ai/dm26/en/ssis-001/')?.group(1),
        'ssis-001');
    expect(matcher.firstMatch('https://example.org/ssis-001'), isNull);
  });

  test('parses real item ID, relation links and safe detail metadata', () {
    const page = '''
      <meta property="og:title" content="Sample title">
      <meta property="og:image" content="https://cdn.example/cover.jpg">
      <meta property="og:video:duration" content="3600">
      <meta property="og:video:release_date" content="2026-12-01">
      <meta name="description" content="Description">
      <meta name="csrf-token" content="fixture-csrf">
      <div x-data="{ url: '/api/items/opaque-123/view' }"></div>
      <a href="/dm26/en/genres/Creampie">Creampie</a>
      <a href="https://other.example/genres/ignored">Ignored</a>
      <h1>Fallback</h1>
    ''';
    final video =
        MissAvParser.detail(page, 'https://missav.ai/dm26/en/ymym-003');
    expect(video.brief.id, 'ymym-003');
    expect(video.itemId, 'opaque-123');
    expect(video.brief.title, 'Sample title');
    expect(video.brief.cover, 'https://cdn.example/cover.jpg');
    expect(video.releaseDate, '2026-12-01');
    expect(video.links.single.url, 'https://missav.ai/dm26/en/genres/Creampie');
    expect(MissAvParser.csrf(page), 'fixture-csrf');
  });

  test('rejects foreign and malformed image metadata', () {
    expect(MissAvParser.imageUrl('', pageUrl: 'https://missav.ai/en/ssis-001'),
        isEmpty);
    expect(MissAvParser.imageUrl('javascript:alert(1)'), isEmpty);
    expect(
        MissAvParser.imageUrl('https://user:pass@cdn.example/a.jpg'), isEmpty);
    expect(MissAvParser.siteUrl('https://other.example/en/ssis-001'), isNull);
  });
}

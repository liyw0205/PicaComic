import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

void main() {
  const list = '''
    <div><a class="thumbnail group" href="/dm26/en/ssis-001/" title="Fixture title">
      <img data-src="https://cdn.example/cover.jpg"><span class="duration">01:20:00</span>
    </a><a href="/dm26/en/ssis-001/">Fixture title</a></div>
    <a href="/dm26/en/new?page=4">4</a>
  ''';
  final videos = MissAvParser.videoList(list,
      pageUrl: 'https://missav.ai/dm26/en/new?page=1');
  check(videos.length == 1, 'video card count');
  check(videos.single.id == 'ssis-001', 'video slug');
  check(videos.single.url == 'https://missav.ai/dm26/en/ssis-001/',
      'preserved href');
  check(
      MissAvParser.lastPage(list,
              pageUrl: 'https://missav.ai/dm26/en/new?page=1') ==
          4,
      'pagination');

  const detail = '''
    <meta property="og:title" content="Fixture title">
    <meta property="og:image" content="https://cdn.example/cover.jpg">
    <meta property="og:video:release_date" content="2026-12-01">
    <meta name="csrf-token" content="fixture-token">
    <div x-data="{ url: '/api/items/item-123/view' }"></div>
    <a href="/dm26/en/genres/Creampie">Creampie</a>
  ''';
  final video =
      MissAvParser.detail(detail, 'https://missav.ai/dm26/en/ymym-003');
  check(video.brief.id == 'ymym-003', 'detail slug');
  check(video.itemId == 'item-123', 'opaque item ID');
  check(video.links.single.url == 'https://missav.ai/dm26/en/genres/Creampie',
      'category href');
  check(MissAvParser.csrf(detail) == 'fixture-token', 'csrf meta');
  check(MissAvVideoUrl.urlFor('ssis-001') == 'https://missav.ai/en/ssis-001',
      'slug fallback');
  check(MissAvParser.siteUrl('https://other.example/en/ssis-001') == null,
      'foreign URL rejected');
  print('MissAV parser regression passed.');
}

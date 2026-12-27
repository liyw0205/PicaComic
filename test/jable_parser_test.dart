import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/jable/parser.dart';

const _listPage = '''
<div id="list_videos_latest_videos_items">
  <div class="video-img-box">
    <div class="img-box"><img data-src="https://jable.tv/img/1/320x180/1.jpg"/></div>
    <div class="detail">
      <h6 class="title"><a href="/videos/abc-123/">ABC-123 Sample &amp; title</a></h6>
      <div class="absolute-bottom-right"><span class="label">12:34</span></div>
    </div>
  </div>
  <div class="video-img-box">
    <div class="img-box"><img data-src="https://jable.tv/img/2/320x180/1.jpg"/></div>
    <div class="detail">
      <h6 class="title"><a href="/videos/abc-123/">Duplicate</a></h6>
    </div>
  </div>
</div>
<div class="pagination"><a class="page-link" href="/latest-updates/3/">3</a></div>
''';

const _videoPage = '''
<div class="header-left"><h4>ABC-123 Sample title</h4>
  <div class="models"><a class="model" data-original-title="Actor One" href="/models/actor-one/"><span>Actor One</span></a></div>
</div>
<div class="header-right"><span class="inactive-color">2026-01-02</span></div>
<h5 class="tags"><a href="/tags/sample/">Sample</a></h5>
<video id="player" poster="https://jable.tv/img/1/preview.jpg"></video>
<script>var hlsUrl = 'https://cdn.example.test/hls/master.m3u8';</script>
<div class="video-img-box"><div class="detail"><h6 class="title"><a href="/videos/xyz-9/">Related</a></h6></div></div>
''';

void main() {
  test('list parsing normalises ids and keeps pagination', () {
    final (videos, pages) = JableParser.list(_listPage, 1);
    expect(videos.single.id, 'abc-123');
    expect(videos.single.title, 'ABC-123 Sample & title');
    expect(videos.single.duration, '12:34');
    expect(pages, 3);
  });

  test('video parsing extracts stream, poster, cast, tags and related', () {
    final video = JableParser.video(_videoPage, 'abc-123');
    expect(video.id, 'abc-123');
    expect(video.title, 'ABC-123 Sample title');
    expect(video.poster, 'https://jable.tv/img/1/preview.jpg');
    expect(
        video.sources.single.url, 'https://cdn.example.test/hls/master.m3u8');
    expect(video.performers.single.name, 'Actor One');
    expect(video.tags.single.name, 'Sample');
    expect(video.related.single.id, 'xyz-9');
    expect(video.added, '2026-01-02');
  });

  test('unexpected markup and challenge pages raise instead of empty', () {
    expect(() => JableParser.list('<h1>Checking your browser</h1>', 1),
        throwsFormatException);
    expect(() => JableParser.video('<h1>Checking your browser</h1>', 'abc-123'),
        throwsFormatException);
    // Without either a declared hlsUrl or a literal m3u8 URL the page cannot
    // be played, even though its title and poster parse fine.
    final noStream = _videoPage
        .replaceAll(
            "var hlsUrl = 'https://cdn.example.test/hls/master.m3u8';", '')
        .replaceAll('master.m3u8', 'master.mp4');
    expect(() => JableParser.video(noStream, 'abc-123'), throwsFormatException);
  });

  test('ids accept only the local site and normalise casing', () {
    expect(jableIdOf('https://jable.tv/videos/ABC-123/'), 'abc-123');
    expect(jableIdOf('/videos/abc-123/'), 'abc-123');
    expect(jableIdOf('abc-123'), 'abc-123');
    expect(jableIdOf('https://mirror.example/videos/abc-123/'), isNull);
    expect(jableIdOf('https://jable.tv.evil.test/videos/abc-123/'), isNull);
    expect(jableIdOf('https://jable.tv/videos/abc-123/extra/'), isNull);
    expect(jableHistoryId('jable:Abc-123'), 'abc-123');
    expect(jableHistoryId('other:abc-123'), isNull);
  });

  test('normal Jable page with CF beacon scripts is not mistaken for a challenge',
      () {
    const withBeacon = '<html><head><title>Jable</title>'
        '<script src="https://jable.tv/cdn-cgi/challenge-platform/scripts/jsd/main.js"></script>'
        '</head><body>$_listPage</body></html>';
    expect(JableParser.isChallengePage(withBeacon), isFalse);
    expect(() => JableParser.list(withBeacon, 1), returnsNormally);

    const realChallenge = '<html><head><title>Just a moment...</title></head>'
        '<body><form id="challenge-form"></form></body></html>';
    expect(JableParser.isChallengePage(realChallenge), isTrue);
  });
}

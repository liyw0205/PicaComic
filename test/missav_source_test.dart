import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';

void main() {
  test('parses video cards and pagination from MissAV markup', () {
    const page = '''
      <main>
        <div class="group video-card">
          <a href="/ja/ssis-001/">
            <img data-src="//cdn.example/ssis-001.jpg">
            <h2 class="video-title">Sample title</h2>
            <span class="duration">01:20:00</span>
          </a>
        </div>
        <a href="/ja/new-releases?page=4">4</a>
      </main>
    ''';

    final videos = MissAvParser.videoList(page);
    expect(videos, hasLength(1));
    expect(videos.single.id, 'ssis-001');
    expect(videos.single.title, 'Sample title');
    expect(videos.single.cover, 'https://cdn.example/ssis-001.jpg');
    expect(videos.single.duration, '01:20:00');
    expect(MissAvParser.lastPage(page), 4);
  });

  test('rejects non-video routes and off-site IDs', () {
    expect(MissAvParser.idOf('/ja/genres/drama'), isNull);
    expect(MissAvParser.idOf('https://example.org/ja/ssis-001'), isNull);
    expect(MissAvParser.idOf('/ja/ssis-001/'), 'ssis-001');
  });

  test('builds canonical video URLs from slug IDs', () {
    expect(MissAvVideoUrl.urlFor('ssis-001'), 'https://missav.ai/ja/ssis-001/');
  });
}

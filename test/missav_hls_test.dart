import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/hls.dart';

void main() {
  final base = Uri.parse('https://cdn.example/video/master.m3u8?token=private');
  test('master variants resolve relative paths against the selected playlist',
      () {
    final variants = hlsVariants('''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080
1080/playlist.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1280x720
../720/playlist.m3u8?token=fresh
''', base);
    expect(variants.map((v) => v.height), [720, 1080]);
    expect(variants.first.url.toString(),
        'https://cdn.example/720/playlist.m3u8?token=fresh');
  });
  test('local VOD retains sequence, AES key, IV, init map and discontinuity',
      () {
    final plan = MissAvHlsPlan('''#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:30
#EXT-X-KEY:METHOD=AES-128,URI="../key.bin",IV=0x0000000000000000000000000000001e
#EXT-X-MAP:URI="init.mp4",BYTERANGE="1024@0"
#EXTINF:6.0,
#EXT-X-BYTERANGE:2000@1024
content.mp4
#EXT-X-DISCONTINUITY
#EXTINF:6.0,
#EXT-X-BYTERANGE:2000
content.mp4
#EXT-X-ENDLIST
''', base);
    expect(plan.segments, 2);
    expect(plan.resources.length, 3);
    expect(plan.resources.first.key, isTrue);
    expect(plan.resources.first.url.toString(), 'https://cdn.example/key.bin');
    expect(plan.playlist, contains('#EXT-X-MEDIA-SEQUENCE:30'));
    expect(plan.playlist, contains('IV=0x0000000000000000000000000000001e'));
    expect(plan.playlist, contains('#EXT-X-DISCONTINUITY'));
    expect(plan.playlist, contains('#EXT-X-BYTERANGE:2000'));
    expect(plan.playlist, isNot(contains('https://')));
    expect(plan.fingerprint.length, 64);
  });
  test('a changed segment or playlist cannot adopt another cache', () {
    MissAvHlsPlan plan(String name) =>
        MissAvHlsPlan('#EXTM3U\n#EXTINF:6,\n$name\n#EXT-X-ENDLIST\n', base);
    expect(plan('one.ts').fingerprint, isNot(plan('two.ts').fingerprint));
    expect(plan('one.ts').fingerprint, plan('one.ts').fingerprint);
  });
  for (final body in [
    '<html>Just a moment</html>',
    '#EXTM3U\n#EXTINF:6,\na.ts\n',
    '#EXTM3U\n#EXTINF:6,\nhttp://other.test/a.ts\n#EXT-X-ENDLIST',
    '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key"\n#EXTINF:6,\na.ts\n#EXT-X-ENDLIST',
  ]) {
    test('invalid, live or unsupported HLS is rejected: ${body.length}', () {
      expect(() => MissAvHlsPlan(body, base), throwsFormatException);
    });
  }
}

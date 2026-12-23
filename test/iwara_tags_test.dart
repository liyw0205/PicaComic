import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/tags.dart';

void main() {
  test('Iwara tag list URL uses the documented paging shape', () {
    final uri = IwaraNetwork.tagsUri(2, filter: 'C');
    expect(uri.host, 'apiq.iwara.tv');
    expect(uri.path, '/tags');
    expect(uri.queryParameters['page'], '1');
    expect(uri.queryParameters['limit'], '50');
    expect(uri.queryParameters['filter'], 'C');
    expect(() => IwaraNetwork.tagsUri(1, filter: 'A-Z0-9'),
        throwsArgumentError);
    expect(() => IwaraNetwork.tagsUri(1, filter: 'a'), throwsArgumentError);
  });

  test('Iwara tag parser handles paged results and dedupes ids', () {
    final (tags, next) = IwaraTagParser.parse(
      '{"count":120,"results":['
      '{"id":"1080p","type":"general","sensitive":false},'
      '{"id":"1080p","type":"general"},'
      '{"id":"1_girl","type":"general"}]}',
      1,
    );
    expect(tags.map((tag) => tag.id), ['1080p', '1_girl']);
    expect(tags.last.label, '1 girl');
    expect(next, 1);
  });

  test('Iwara tag parser rejects malformed payloads', () {
    expect(() => IwaraTagParser.parse('[]', 1), throwsFormatException);
    expect(() => IwaraTagParser.parse('{"count":1}', 1), throwsFormatException);
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/iwara/parser.dart';

Map<String, dynamic> _videoJson({
  String id = 'k2ayoueezfkx6gvq',
  String? fileId = '581d12b5-46f4-4f15-beb2-cfe2cde5d13d',
}) =>
    {
      'id': id,
      'title': ' Sample  video ',
      'body': ' Description ',
      'rating': 'ecchi',
      'numViews': 1050343,
      'numLikes': 6133,
      'createdAt': '2026-01-02T10:11:12Z',
      'user': {'name': 'Uploader', 'username': 'up_loader'},
      'file': {'id': fileId, 'duration': 83},
      'tags': [
        {'id': 'sample'},
        {'id': 'sample'},
      ],
      'fileUrl':
          'https://filesq.iwara.tv/file/703f6909-71cd-4562-90d8-d03641ad4706?expires=1776910833478',
    };

String _listJson({int count = 1, int limit = 32}) => jsonEncode({
      'count': count,
      'limit': limit,
      'page': 0,
      'results': [_videoJson()],
    });

void main() {
  test('listing parses the documented envelope and reports the next page', () {
    final (videos, pages) = IwaraParser.list(_listJson(), 1);
    expect(videos.single.id, 'k2ayoueezfkx6gvq');
    expect(videos.single.title, 'Sample video');
    expect(videos.single.cover,
        'https://files.iwara.tv/image/thumbnail/581d12b5-46f4-4f15-beb2-cfe2cde5d13d/thumbnail-00.jpg');
    expect(videos.single.duration, '1:23');
    expect(videos.single.author, 'Uploader');
    expect(videos.single.authorPath, '/profile/up_loader');
    expect(pages, 1);
  });

  test('a short page ends the listing even when count is a moving bound', () {
    final (videos, pages) = IwaraParser.list(_listJson(count: 999), 1);
    expect(videos, hasLength(1));
    expect(pages, 1);
  });

  test('media signatures use file id, expires and the documented salt', () {
    final version = IwaraParser.mediaVersion(
        'https://filesq.iwara.tv/file/703f6909-71cd-4562-90d8-d03641ad4706?expires=1776910833478');
    expect(RegExp(r'^[0-9a-f]{40}$').hasMatch(version!), isTrue);
    expect(IwaraParser.mediaVersion('https://filesq.iwara.tv/file/x'), isNull);
    expect(IwaraParser.mediaVersion('https://filesq.iwara.tv/file/x?expires='),
        isNull);
  });

  test('same input yields a stable signature and different expires differ', () {
    const url =
        'https://filesq.iwara.tv/file/abc?expires=1234567890';
    final first = IwaraParser.mediaVersion(url);
    final second = IwaraParser.mediaVersion(url);
    expect(first, second);
    expect(
        IwaraParser.mediaVersion(
            'https://filesq.iwara.tv/file/abc?expires=1234567891'),
        isNot(first));
  });

  test('streams keep the server order and resolve relative media URLs', () {
    final streams = IwaraParser.streams(jsonEncode([
      {
        'name': '360',
        'src': {'view': '//files.iwara.tv/v/360.mp4', 'download': '//x/1.mp4'}
      },
      {
        'name': 'Source',
        'src': {'view': 'https://files.iwara.tv/v/src.mp4'}
      },
    ]));
    expect(streams.map((stream) => stream.label), ['360', 'Source']);
    expect(streams.first.url, 'https://files.iwara.tv/v/360.mp4');
    expect(streams.last.url, 'https://files.iwara.tv/v/src.mp4');
    expect(() => IwaraParser.streams('[]'), throwsFormatException);
  });

  test('documented error codes become readable failures', () {
    expect(() => IwaraParser.list('{"message": "errors.notFound"}', 1),
        throwsFormatException);
    expect(IwaraParser.describeError('errors.privateVideo'),
        contains('私密'));
    expect(() => IwaraParser.list('<html>challenge</html>', 1),
        throwsFormatException);
  });

  test('video detail keeps identity and rejects a mismatched id', () {
    final streams = IwaraParser.streams(jsonEncode([
      {
        'name': 'Source',
        'src': {'view': 'https://files.iwara.tv/v/src.mp4'}
      },
    ]));
    final video =
        IwaraParser.video(jsonEncode(_videoJson()), 'k2ayoueezfkx6gvq', streams);
    expect(video.title, 'Sample video');
    expect(video.description, 'Description');
    expect(video.views, '1.1M');
    expect(video.likes, '6.1K');
    expect(video.tags.single.name, 'sample');
    expect(video.added, isNotEmpty);
    expect(
        () => IwaraParser.video(
            jsonEncode(_videoJson()), 'differentid123', streams),
        throwsFormatException);
  });

  test('ids accept only the iwara video routes', () {
    expect(iwaraIdOf('https://www.iwara.tv/video/k2ayoueezfkx6gvq'),
        'k2ayoueezfkx6gvq');
    expect(iwaraIdOf('https://iwara.tv/videos/k2ayoueezfkx6gvq/'),
        'k2ayoueezfkx6gvq');
    expect(iwaraIdOf('k2ayoueezfkx6gvq'), 'k2ayoueezfkx6gvq');
    expect(iwaraIdOf('https://evil.test/video/k2ayoueezfkx6gvq'), isNull);
    expect(iwaraIdOf('https://www.iwara.tv/profile/name'), isNull);
    expect(iwaraHistoryId('iwara:k2ayoueezfkx6gvq'), 'k2ayoueezfkx6gvq');
  });
}

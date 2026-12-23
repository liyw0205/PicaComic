import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/network/video_extra_download.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/pages/iwara/video_page.dart' show IwaraVideoPage;
import 'package:pica_comic/pages/jable/video_page.dart' show JableVideoPage;
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/translations.dart';

Uint8List _fixtureMp4(int length) {
  final bytes = Uint8List.fromList(
      List.generate(length, (index) => (index * 13 + 5) & 255));
  bytes.setRange(
      0, 16, [0, 0, 0, 16, 102, 116, 121, 112, 105, 115, 111, 109, 0, 0, 0, 0]);
  return bytes;
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('Fixture stalled');
}

class _Task extends ExtraVideoDownloadingItem {
  _Task(PlayableVideo video,
      {DownloadProgressCallback? finish,
      DownloadProgressCallback? error,
      DownloadProgressCallbackAsync? update})
      : super(
          sourceKey: video.sourceKey,
          videoId: video.id,
          title: video.title,
          subtitle: video.subTitle ?? '',
          poster: video.cover,
          tags: const [],
          quality: defaultExtraVideoQuality(video.sourceKey, video.sources),
          onFinish: finish,
          onError: error,
          updateInfo: update,
        );

  PlayableVideo? video;
  String master =
      '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080\n1080/index.m3u8\n'
      '#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720\n720/index.m3u8\n';
  String media =
      '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\none.ts\n#EXTINF:6,\ntwo.ts\n#EXT-X-ENDLIST\n';

  @override
  Future<Res<PlayableVideo>> loadVideo(CancelToken token) async =>
      video == null ? const Res.error('Missing fixture video') : Res(video!);

  @override
  Future<String?> loadProxy() async => null;

  @override
  Future<String> loadPlaylist(Uri url, CancelToken token) async =>
      url.path.endsWith('master.m3u8') ? master : media;

  @override
  FileDownloader createDownloader(
      String url, String destination, String? proxy, String resumeKey) {
    return _SegmentDownloader(destination);
  }
}

class _SegmentDownloader extends FileDownloader {
  _SegmentDownloader(String path)
      : super('https://cdn.example.test/segment', path, null);

  @override
  Stream<DownloadingStatus> start() async* {
    const length = 188;
    await File(savePath).writeAsBytes(List.filled(length, 0x47));
    yield const DownloadingStatus(188, 188, 188, true);
  }

  @override
  Future<void> stop() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late DownloadManager manager;
  late String oldPath;
  late Notifications oldNotifications;
  late HttpServer server;

  setUp(() async {
    oldNotifications = notifications;
    notifications = Notifications(enabled: false);
    manager = DownloadManager();
    await manager.dispose();
    manager.downloading.clear();
    root = await Directory.systemTemp.createTemp('extra-video-download-');
    oldPath = appdata.settings[22];
    appdata.settings[22] = root.path;
    await manager.init();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    await server.close(force: true);
    await manager.dispose();
    manager.path = null;
    manager.downloading.clear();
    appdata.settings[22] = oldPath;
    notifications = oldNotifications;
    await root.delete(recursive: true);
  });

  test('Hanime and Iwara MP4 downloads persist safe metadata and local media',
      () async {
    final bytes = _fixtureMp4(2048);
    server.listen((request) async {
      final response = request.response;
      response.headers.set('etag', '"fixture"');
      if (request.method == 'HEAD') {
        response.contentLength = bytes.length;
      } else {
        final range = request.headers.value('range');
        if (range == null) {
          response.contentLength = bytes.length;
          response.add(bytes);
        } else {
          final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range)!;
          final start = int.parse(match[1]!);
          final end =
              match[2]!.isEmpty ? bytes.length - 1 : int.parse(match[2]!);
          response.statusCode = 206;
          response.headers
              .set('content-range', 'bytes $start-$end/${bytes.length}');
          response.contentLength = end - start + 1;
          response.add(Uint8List.sublistView(bytes, start, end + 1));
        }
      }
      await response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/video.mp4?token=secret';
    for (final source in [
      HanimeVideo(
          brief: const HanimeVideoBrief(
              id: '42', title: 'Hanime fixture', cover: ''),
          sources: [
            VideoStream('1080p', url),
            VideoStream('720p', url),
          ]),
      IwaraVideo(
          id: 'Fixture42',
          title: 'Iwara fixture',
          poster: '',
          sources: [VideoStream('Source', url)]),
    ]) {
      var finished = false;
      final task = _Task(source,
          finish: () => finished = true,
          error: () => fail('Download failed: ${source.sourceKey}'));
      task.video = source;
      expect(task.quality, source.sourceKey == hanimeKey ? '1080p' : 'Source');
      manager.downloading.add(task);
      manager.start();
      await _until(() => finished);
      final downloaded = await task.toDownloadedItem();
      expect(downloaded, isA<ExtraVideoDownloadedItem>());
      final item = downloaded as ExtraVideoDownloadedItem;
      item.directory = task.directory;
      expect(item.type, extraVideoType(source.sourceKey));
      expect(item.id, '${source.sourceKey}-${source.id}');
      expect(await File(item.filePath(root.path)).readAsBytes(), bytes);
      expect(await File('${task.path}/cover.jpg').exists(), isFalse);

      final map = task.toMap();
      expect(map.toString(), isNot(contains(url)));
      expect(map.toString(), isNot(contains('secret')));
      final restored = downloadingItemFromMap(map, () {}, () {}, () async {});
      expect(restored, isA<ExtraVideoDownloadingItem>());
      expect(restored.id, task.id);
      expect(restored.type, task.type);
      expect(
          ExtraVideoDownloadedItem.fromJson(item.toJson()).videoId, source.id);
      manager.downloading.clear();
      manager.isDownloading = false;
    }
    expect(DownloadType.hanime.index, 10);
    expect(DownloadType.iwara.index, 11);
    expect(DownloadType.jable.index, 12);
    expect(DownloadType.hanime.isVideo, isTrue);
  });

  test('Jable HLS downloads all resources and publishes a relative manifest',
      () async {
    var finished = false;
    final task = _Task(
        const JableVideo(
            id: 'AbC-12',
            title: 'Jable fixture',
            poster: '',
            sources: [
              VideoStream('HLS', 'https://cdn.example.test/hls/master.m3u8'),
            ]),
        finish: () => finished = true,
        error: () => fail('HLS download failed'))
      ..video = const JableVideo(
          id: 'AbC-12',
          title: 'Jable fixture',
          poster: '',
          sources: [
            VideoStream('HLS', 'https://cdn.example.test/hls/master.m3u8'),
          ]);
    manager.downloading.add(task);
    manager.start();
    await _until(() => finished);
    final item = await task.toDownloadedItem() as ExtraVideoDownloadedItem;
    item.directory = task.directory;
    expect(item.id, 'jable-abc-12');
    expect(item.quality, '1080p');
    final manifest = await File(item.filePath(root.path)).readAsString();
    expect(manifest, contains('#EXT-X-ENDLIST'));
    expect(manifest, isNot(contains('https://')));
    for (final line in manifest
        .split('\n')
        .where((line) => line.isNotEmpty && !line.startsWith('#'))) {
      expect(await File('${task.path}/$line').length(), 188);
    }
    expect(task.toMap().toString(), isNot(contains('cdn.example')));
    final restored =
        downloadingItemFromMap(task.toMap(), () {}, () {}, () async {});
    expect(restored, isA<ExtraVideoDownloadingItem>());
    expect(restored.id, 'jable-abc-12');
    expect(restored.type, DownloadType.jable);
    expect(ExtraVideoDownloadedItem.fromJson(item.toJson()).isHls, isTrue);
  });

  test('completed extra video clone rejects unsafe metadata', () {
    expect(
        () => ExtraVideoDownloadedItem.fromJson({
              'sourceKey': hanimeKey,
              'videoId': '../secret',
              'title': 'x',
              'subtitle': '',
              'poster': '',
              'tags': const <String>[],
              'quality': '720p',
            }),
        throwsFormatException);
    expect(() => extraVideoDownloadId('unknown', '42'), throwsFormatException);
  });

  test('queue accepts the three video sources with their stable types', () {
    manager.isDownloading = true;
    final videos = <PlayableVideo>[
      HanimeVideo(
          brief: const HanimeVideoBrief(
              id: '42', title: 'Hanime fixture', cover: ''),
          sources: const [VideoStream('1080p', 'https://cdn/h.mp4')]),
      const IwaraVideo(
          id: 'Fixture42',
          title: 'Iwara fixture',
          poster: '',
          sources: [VideoStream('Source', 'https://cdn/i.mp4')]),
      const JableVideo(
          id: 'AbC-12',
          title: 'Jable fixture',
          poster: '',
          sources: [VideoStream('HLS', 'https://cdn/j/master.m3u8')]),
    ];
    for (final video in videos) {
      expect(manager.addExtraVideoDownload(video), isTrue);
    }
    expect(manager.downloading.map((item) => item.id).toList(), [
      'hanime-42',
      'iwara-Fixture42',
      'jable-abc-12',
    ]);
    expect(manager.downloading.map((item) => item.type).toList(), [
      DownloadType.hanime,
      DownloadType.iwara,
      DownloadType.jable,
    ]);
    expect(manager.downloading.map((item) => item.totalPages).toList(),
        hasLength(3));
    expect(
        FavoriteItem(
                target: '42',
                name: 'Hanime',
                coverPath: '',
                author: '',
                tags: const [],
                type: const FavoriteType(hanimeSourceId))
            .toDownloadId(),
        'hanime-42');
    expect(
        FavoriteItem(
                target: 'AbC-12',
                name: 'Jable',
                coverPath: '',
                author: '',
                tags: const [],
                type: const FavoriteType(jableSourceId))
            .toDownloadId(),
        'jable-abc-12');
  });

  testWidgets('Jable and Iwara details expose enabled download actions',
      (tester) async {
    final jable = JableNetwork.withLoader((uri, token) async => const Res('''
<html><head><meta property="og:title" content="Jable fixture"></head>
<body><video id="player"></video>
<script>var hlsUrl = 'https://cdn.example.test/hls/master.m3u8';</script>
</body></html>'''));
    await tester.pumpWidget(
        MaterialApp(home: JableVideoPage(id: 'abc-12', network: jable)));
    await tester.pumpAndSettle();
    final jableButton =
        tester.widget<IconButton>(find.byKey(const Key('jable-download')));
    expect(jableButton.onPressed, isNotNull);

    final iwara = IwaraNetwork.withLoader((uri, headers, token) async {
      if (uri.path == '/video/Fixture42') {
        return const Res(
            '{"id":"Fixture42","title":"Iwara fixture","file":{"duration":60},'
            '"tags":[{"id":"dance"}],'
            '"fileUrl":"https://filesq.iwara.tv/file/fid?expires=123"}');
      }
      if (uri.host == 'filesq.iwara.tv') {
        return const Res(
            '[{"name":"Source","src":{"view":"https://files.iwara.tv/a.mp4"}}]');
      }
      return const Res('{"results":[]}');
    });
    await tester.pumpWidget(
        MaterialApp(home: IwaraVideoPage(id: 'Fixture42', network: iwara)));
    await tester.pumpAndSettle();
    final iwaraButton =
        tester.widget<IconButton>(find.byKey(const Key('iwara-download')));
    expect(iwaraButton.onPressed, isNotNull);
  });
}

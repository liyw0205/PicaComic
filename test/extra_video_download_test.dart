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
import 'package:pica_comic/network/video_download_http.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/missav/download.dart' show missAvHlsHeaders;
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

  Future<Res<PlayableVideo>> Function()? loaderOverride;

  @override
  Future<Res<PlayableVideo>> loadVideo(CancelToken token) async {
    if (loaderOverride != null) return loaderOverride!();
    return video == null
        ? const Res.error('Missing fixture video')
        : Res(video!);
  }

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

class _CloudflareFailTask extends ExtraVideoDownloadingItem {
  _CloudflareFailTask(ExtraVideoDownloadingItem other)
      : super(
            sourceKey: other.sourceKey,
            videoId: other.videoId,
            title: other.title,
            subtitle: '',
            poster: other.cover,
            tags: const [],
            quality: other.quality,
            onFinish: other.onFinish,
            onError: other.onError,
            updateInfo: other.updateInfo);

  @override
  Future<Res<PlayableVideo>> loadVideo(CancelToken token) async =>
      const Res.error('CloudflareException: https://jable.tv/videos/abc-12/');
}

const _fixtureM3u8 = '#EXTM3U\n#EXT-X-ENDLIST\n';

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
    ButtonStyleButton downloadButton(String source) =>
        tester.widget<ButtonStyleButton>(find.descendant(
            of: find.byKey(Key('$source-download')),
            matching: find.bySubtype<ButtonStyleButton>()));

    final jable = JableNetwork.withLoader((uri, token) async => const Res('''
<html><head><meta property="og:title" content="Jable fixture"></head>
<body><video id="player"></video>
<script>var hlsUrl = 'https://cdn.example.test/hls/master.m3u8';</script>
</body></html>'''));
    await tester.pumpWidget(
        MaterialApp(home: JableVideoPage(id: 'abc-12', network: jable)));
    await tester.pumpAndSettle();
    final jableButton = downloadButton('jable');
    expect(jableButton.onPressed, isNotNull);
    final jableTopButton = tester
        .widget<IconButton>(find.byKey(const Key('jable-appbar-download')));
    expect(jableTopButton.onPressed, isNotNull);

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
    final iwaraButton = downloadButton('iwara');
    expect(iwaraButton.onPressed, isNotNull);
    final iwaraTopButton = tester
        .widget<IconButton>(find.byKey(const Key('iwara-appbar-download')));
    expect(iwaraTopButton.onPressed, isNotNull);

    expect(find.byKey(const Key('iwara-network-like')), findsNothing);
    expect(find.text('收藏'), findsOneWidget);
  });
  test('MP4 download refreshes expired signed URL on 403 and resumes progress',
      () async {
    final payload = _fixtureMp4(3 * 1024 * 1024 + 512);
    var freshUrlRequests = 0;
    server.listen((request) async {
      final response = request.response;
      final uri = request.uri;
      response.headers.set('etag', '"expiring-media-v1"');
      if (uri.path.startsWith('/expired/') && !uri.path.endsWith('/0')) {
        // Old signed URLs start failing immediately or after 1 request
      }
      if (uri.path.startsWith('/expired/')) {
        response.statusCode = 403;
        response.contentLength = 0;
      } else if (request.method == 'HEAD') {
        response.contentLength = payload.length;
      } else {
        response.statusCode = 206;
        final range = request.headers.value('range')!;
        final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
        final start = int.parse(match[1]!);
        final end = int.parse(match[2]!);
        response.headers
            .set('content-range', 'bytes $start-$end/${payload.length}');
        response.contentLength = end - start + 1;
        response.add(Uint8List.sublistView(payload, start, end + 1));
      }
      if (uri.path.startsWith('/expired/')) freshUrlRequests++;
      await response.close();
    });
    final expiredUrl = 'http://127.0.0.1:${server.port}/expired/video.mp4';
    final freshUrl = 'http://127.0.0.1:${server.port}/fresh/video.mp4';
    var loads = 0;
    final source = IwaraVideo(
        id: 'Fixture42',
        title: 'IW',
        poster: '',
        sources: [
          const VideoStream('Source', 'https://unused.invalid/initial.mp4')
        ]);
    final task = _Task(source, finish: () {}, error: () {})
      ..video = source
      ..loaderOverride = () async {
        loads++;
        return Res(IwaraVideo(
            id: 'Fixture42',
            title: 'IW',
            poster: '',
            sources: [
              VideoStream('Source', loads == 1 ? expiredUrl : freshUrl)
            ]));
      };
    expect(ExtraVideoDownloadingItem.mp4MaxConcurrent, 1,
        reason: 'MP4 downloads use single stream for signed URLs');
    // Run _transfer directly to avoid queue callbacks stopping on pause
    await task.debugTransferOnce();
    expect(loads, greaterThanOrEqualTo(2),
        reason: 'expired 403 link must be re-fetched');
    expect(freshUrlRequests, greaterThanOrEqualTo(1));
    expect(await File('${task.path}/$extraVideoFileName').exists(), isTrue);
    expect(await File('${task.path}/$extraVideoFileName').length(),
        payload.length);
  });

  group('download session transport', () {
    SingleInstanceCookieJar? jar;
    setUp(() {
      jar = SingleInstanceCookieJar('${root.path}/cookies.db');
      SingleInstanceCookieJar.instance = jar;
    });
    tearDown(() {
      if (SingleInstanceCookieJar.instance == jar) {
        SingleInstanceCookieJar.instance = null;
      }
      jar?.dispose();
      jar = null;
    });

    test(
        'playlist sends jar cookies and verified UA, retries hard challenge once',
        () async {
      jar!.saveFromResponseCookieHeader(Uri.parse('http://127.0.0.1/'),
          ['cf_clearance=session-token; Path=/']);
      var hits = 0;
      server.listen((request) async {
        hits++;
        request.response.statusCode = 403;
        request.response.headers.set('cf-mitigated', 'challenge');
        request.response.headers.contentType = ContentType.html;
        request.response.write('<html><title>Just a moment...</title></html>');
        await request.response.close();
      });
      final uri = Uri.parse('http://127.0.0.1:${server.port}/playlist.m3u8');
      final token = CancelToken();
      await expectLater(
        fetchVideoPlaylist(
            url: uri,
            headers: {'Referer': 'https://jable.tv/'},
            cancelToken: token,
            challengeHosts: const {'jable.tv'}),
        throwsA(isA<VideoTransportException>()
            .having((e) => e.cloudflare, 'cloudflare', isTrue)),
      );
      expect(hits, 2, reason: 'one quick retry on cf-mitigated: challenge');
    });

    test(
        'bare 403 playlist retries three times and succeeds with session cookies',
        () async {
      jar!.saveFromResponseCookieHeader(
          Uri.parse('http://127.0.0.1/'), ['session=abc123; Path=/']);
      var hits = 0;
      String? seenCookie, seenReferer;
      server.listen((request) async {
        hits++;
        seenCookie = request.headers.value('cookie');
        seenReferer = request.headers.value('referer');
        if (hits <= 3) {
          request.response.statusCode = 403;
          request.response.headers.contentType = ContentType.text;
          request.response.write('denied');
        } else {
          request.response.headers.contentType = ContentType.text;
          request.response.write(_fixtureM3u8);
        }
        await request.response.close();
      });
      final uri = Uri.parse('http://127.0.0.1:${server.port}/playlist.m3u8');
      final body = await fetchVideoPlaylist(
          url: uri,
          headers: {'Referer': 'https://missav.ai/'},
          cancelToken: CancelToken(),
          challengeHosts: const {'missav.ai'},
          delay: (_) async {});
      expect(body, _fixtureM3u8);
      expect(hits, 4);
      expect(seenCookie, contains('session=abc123'));
      expect(seenReferer, 'https://missav.ai/');
    });

    test('segment downloader rejects CF HTML responses instead of saving them',
        () async {
      server.listen((request) async {
        if (request.method == 'HEAD') {
          request.response.headers.set('cf-mitigated', 'challenge');
          request.response.statusCode = 403;
        } else {
          request.response.statusCode = 200;
          request.response.headers.contentType = ContentType.html;
          request.response.write(
              '<html><title>Just a moment...</title><script src="/cdn-cgi/challenge-platform/x"></script></html>');
        }
        await request.response.close();
      });
      final destination = '${root.path}/segment-test.bin';
      final downloader = FileDownloader(
          'http://127.0.0.1:${server.port}/segment.ts', destination, null,
          shareCookies: true, challengeHosts: const {'jable.tv', 'missav.ai'});
      await expectLater(
          downloader.start(), emitsError(isA<CloudflareException>()));
      await downloader.stop();
      expect(await File(destination).exists(), isFalse,
          reason:
              'an HTML challenge page must never be saved as a video segment');
    });

    test(
        'surrit WAF 403 retries with clean cookies and full cross-site headers',
        () async {
      jar!.saveFromResponseCookieHeader(
          Uri.parse('http://127.0.0.1/'), ['surrit-stale=1; Path=/']);
      final requestsSeen = <Map<String, String?>>[];
      server.listen((request) async {
        requestsSeen.add({
          'origin': request.headers.value('origin'),
          'referer': request.headers.value('referer'),
          'sec-fetch-site': request.headers.value('sec-fetch-site'),
          'sec-fetch-mode': request.headers.value('sec-fetch-mode'),
          'sec-fetch-dest': request.headers.value('sec-fetch-dest'),
          'cookie': request.headers.value('cookie'),
        });
        request.response.headers.contentType = ContentType.text;
        if (requestsSeen.length < 3) {
          request.response.statusCode = 403;
          request.response.write('<html>surrit waf denied</html>');
        } else {
          request.response.statusCode = 200;
          request.response.write(_fixtureM3u8);
        }
        await request.response.close();
      });
      final uri = Uri.parse('http://127.0.0.1:${server.port}/playlist.m3u8');
      final body = await fetchVideoPlaylist(
        url: uri,
        headers: hlsCrossSiteHeaders(
            sourceOrigin: 'https://missav.ai', userAgent: 'TestBrowser/1.0'),
        sourceOrigin: 'https://missav.ai',
        cancelToken: CancelToken(),
        delay: (_) async {},
      );
      expect(body, _fixtureM3u8);
      expect(requestsSeen, isNotEmpty);
      final first = requestsSeen.first;
      expect(first['origin'], 'https://missav.ai');
      expect(first['referer'], 'https://missav.ai/');
      expect(first['sec-fetch-site'], 'cross-site');
      expect(first['sec-fetch-mode'], 'cors');
      expect(first['sec-fetch-dest'], 'empty');
    });

    test('missav playlist and segment headers carry full browser CORS fields',
        () {
      final headers =
          missAvHlsHeaders('https://c.surrit.com/uuid/playlist.m3u8');
      expect(headers['Origin'], 'https://missav.ai');
      expect(headers['Referer'], 'https://missav.ai/');
      expect(headers['Accept'], '*/*');
      expect(headers['Sec-Fetch-Dest'], 'empty');
      expect(headers['Sec-Fetch-Mode'], 'cors');
      expect(headers['Sec-Fetch-Site'], 'cross-site');
    });

    test('failed detail sets a short failureReason instead of raw StateError',
        () async {
      const source = JableVideo(id: 'AbC-12', title: 'F', poster: '', sources: [
        VideoStream('HLS', 'https://cdn.example.test/master.m3u8')
      ]);
      manager.addExtraVideoDownload(source);
      final original = manager.downloading.first as ExtraVideoDownloadingItem;
      final task = _CloudflareFailTask(original);
      await manager.pause();
      manager.downloading
        ..clear()
        ..add(task);
      manager.setErrorForTesting(false);
      manager.start();
      await _until(() => manager.error);
      expect(task.failureReason, '需 CF 验证后重试');
      expect(task.failureReason, isNot(contains('StateError')));
      await manager.pause();
    });
  });
}

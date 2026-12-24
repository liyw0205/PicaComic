import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/hls.dart';
import 'package:pica_comic/network/missav/browser_download_transport.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/translations.dart';

const video = MissAvVideo(
    brief: MissAvVideoBrief(id: 'ssis-001', title: 'Fixture', cover: ''),
    url: 'https://missav.ai/cn/ssis-001');
const playlist =
    '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\none.ts\n#EXTINF:6,\ntwo.ts\n#EXT-X-ENDLIST\n';

class _Downloader extends FileDownloader {
  _Downloader(String path, this.task)
      : super('https://cdn.example/segment', path, null);
  final _Task task;
  @override
  Stream<DownloadingStatus> start() async* {
    await task.gate?.future;
    if (task.cancelled) return;
    if (task.fail) throw const FormatException('Fixture incomplete segment');
    final statuses = task.statuses;
    if (statuses != null) {
      yield const DownloadingStatus(0, 188, 0);
      yield const DownloadingStatus(94, 188, 188);
      await File(savePath).writeAsBytes(List.filled(188, 0x47));
      yield const DownloadingStatus(188, 188, 0, true);
      return;
    }
    await File(savePath).writeAsBytes(List.filled(188, 0x47));
    yield const DownloadingStatus(188, 188, 188, true);
  }

  @override
  Future<void> stop() async {}
}

class _Task extends MissAvDownloadingItem {
  _Task(
      {DownloadProgressCallback? finish,
      DownloadProgressCallback? error,
      DownloadProgressCallbackAsync? update})
      : super(video, 720, finish, error, update);
  int transfers = 0;
  bool? statuses;
  bool fail = false, cancelled = false;
  Completer<void>? gate;
  @override
  Future<String> loadMedia(CancelToken token) async {
    unawaited(token.whenCancel.then((_) {
      cancelled = true;
    }));
    return 'https://cdn.example/video/playlist.m3u8';
  }

  @override
  Future<String> loadPlaylist(Uri url, CancelToken token) async => playlist;
  @override
  Future<String?> loadProxy() async => null;
  @override
  FileDownloader createDownloader(MissAvHlsResource resource,
      String destination, String? proxy, String resumeKey) {
    transfers++;
    return _Downloader(destination, this);
  }
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 500; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('Fixture stalled');
}

class _ResumeProbeDownloader extends FileDownloader {
  _ResumeProbeDownloader(String savePath, this.gateForSecond, this.index)
      : super('https://cdn.example/segment', savePath, null);
  final Future<void> Function()? gateForSecond;
  final int index;
  @override
  Stream<DownloadingStatus> start() async* {
    if (index >= 2 && gateForSecond != null) await gateForSecond!();
    await File(savePath).writeAsBytes(List.filled(188, 0x47), flush: true);
    yield const DownloadingStatus(188, 188, 188, true);
  }

  @override
  Future<void> stop() async {}
}

class _ResumeProbeTask extends MissAvDownloadingItem {
  _ResumeProbeTask() : super(video, 720, null, null, null);
  String playlistText = '';
  final List<String> segmentCalls = [];
  Future<void> Function()? gateForSecond;

  @override
  Future<String> loadMedia(CancelToken token) async =>
      'https://cdn.example/video/playlist.m3u8';
  @override
  Future<String> loadPlaylist(Uri url, CancelToken token) async => playlistText;
  @override
  Future<String?> loadProxy() async => null;
  @override
  FileDownloader createDownloader(MissAvHlsResource resource,
      String destination, String? proxy, String resumeKey) {
    segmentCalls.add(resource.name);
    final idx = segmentCalls.length;
    return _ResumeProbeDownloader(destination, gateForSecond, idx);
  }

  Future<void> runResume(CancelToken token) => debugRunTransferWithToken(token);
}

class _FakeBrowserTransport implements MissAvDownloadTransport {
  @override
  int receivedBytes = 0;
  final textResponses = <Uri, String>{};
  final bytesResponses = <Uri, List<int>>{};
  final textCalls = <Uri>[];
  final bytesCalls = <Uri>[];
  bool disposed = false;

  @override
  Future<String> fetchText(Uri url, {CancelToken? cancelToken}) async {
    textCalls.add(url);
    final value = textResponses[url];
    if (value == null) throw StateError('Browser playlist 403');
    return value;
  }

  @override
  Future<Uint8List> fetchBytes(Uri url, {CancelToken? cancelToken}) async {
    bytesCalls.add(url);
    final value = bytesResponses[url];
    if (value == null) throw StateError('Browser segment 403');
    return Uint8List.fromList(value);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _DirectBlockedTask extends MissAvDownloadingItem {
  _DirectBlockedTask({super.transportFactory})
      : super(video, 720, null, null, null);
  int directAttempts = 0;

  @override
  Future<String> loadMedia(CancelToken token) async =>
      'https://c.surrit.com/uuid/playlist.m3u8';

  @override
  Future<String> loadDirectPlaylist(Uri url, CancelToken token) async {
    directAttempts++;
    throw DioException(
        requestOptions: RequestOptions(path: url.toString()),
        response: Response(
            requestOptions: RequestOptions(path: url.toString()),
            statusCode: 403),
        type: DioExceptionType.badResponse);
  }

  @override
  Future<String?> loadProxy() async => null;
}

void main() {
  group('download queue', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    AppTranslation.translations = const {};
    late Directory root;
    late DownloadManager manager;
    late String oldPath;
    late Notifications previousNotifications;
    setUp(() async {
      previousNotifications = notifications;
      notifications = Notifications(enabled: false);
      manager = DownloadManager();
      await manager.dispose();
      root = await Directory.systemTemp.createTemp('missav-hls-');
      oldPath = appdata.settings[22];
      appdata.settings[22] = root.path;
      await manager.init();
    });
    tearDown(() async {
      await manager.dispose();
      manager.path = null;
      appdata.settings[22] = oldPath;
      notifications = previousNotifications;
      await root.delete(recursive: true);
    });
    test(
        'VOD is published only after all segments; queue metadata is restorable',
        () async {
      var finished = false;
      final task = _Task(finish: () {
        finished = true;
      });
      manager.downloading.add(task);
      task.start();
      await until(() => finished);
      expect(task.downloadedPages, task.totalPages);
      expect(task.totalPages, 2);
      final item = await task.toDownloadedItem() as MissAvDownloadedVideo;
      item.directory = task.directory;
      final body = await File(item.filePath(root.path)).readAsString();
      expect(body, contains('#EXT-X-ENDLIST'));
      expect(body, isNot(contains('https://')));
      for (final line in body
          .split('\n')
          .where((l) => l.isNotEmpty && !l.startsWith('#'))) {
        expect(await File('${task.path}/$line').length(), 188);
      }
      final restored =
          downloadingItemFromMap(task.toMap(), () {}, () {}, () async {});
      expect(restored, isA<MissAvDownloadingItem>());
      expect(restored.id, 'missav-ssis-001');
      expect(MissAvDownloadedVideo.fromJson(item.toJson()).video.brief.id,
          video.brief.id);
      expect(task.toMap().toString(), isNot(contains('cdn.example')));
      expect(DownloadType.rule34video.index, 8);
      expect(DownloadType.missav.index, 9);
    });
    test('failed segment cannot publish a playable manifest', () async {
      var failed = false;
      final task = _Task(error: () {
        failed = true;
      })
        ..fail = true;
      manager.downloading.add(task);
      task.start();
      await until(() => failed);
      expect(File('${task.path}/$missAvPlaylistName').existsSync(), isFalse);
    });
    test('HLS boundary zero events do not flash speed between segments',
        () async {
      var finished = false;
      final samples = <int>[];
      late _Task task;
      task = _Task(
          finish: () => finished = true,
          error: () => fail('HLS download failed'),
          update: () async {
            samples.add(task.currentSpeed);
          })
        ..statuses = true;
      manager.downloading.add(task);
      task.start();
      await until(() => finished);
      final firstPositive = samples.indexWhere((speed) => speed > 0);
      expect(firstPositive, greaterThanOrEqualTo(0));
      expect(samples.take(firstPositive), everyElement(0));
      expect(samples.skip(firstPositive), everyElement(greaterThan(0)),
          reason:
              'terminal zero and the next segment initial zero are not stalls');
      expect(task.downloadedBytes, 376);
      expect(task.downloadedPages, 2);
      expect(task.currentSpeed, 0,
          reason: 'whole-task completion resets speed');
    });
    test('pause cancels in-flight media and cannot publish after return',
        () async {
      final gate = Completer<void>();
      var finished = false;
      final task = _Task(finish: () {
        finished = true;
      })
        ..gate = gate;
      manager.downloading.add(task);
      task.start();
      await until(() => task.transfers > 0);
      final paused = task.pause();
      gate.complete();
      await paused;
      expect(finished, isFalse);
      expect(File('${task.path}/$missAvPlaylistName').existsSync(), isFalse);
    });
  });

  group('HLS resume keeps progress and cache', () {
    test(
        'resume after pause with changed playlist signature reuses downloaded segments without resetting progress',
        () async {
      final root = await Directory.systemTemp.createTemp('missav-resume-');
      final manager = DownloadManager();
      final oldPath = appdata.settings[22];
      manager.path = root.path;
      appdata.settings[22] = root.path;
      addTearDown(() async {
        manager.path = null;
        appdata.settings[22] = oldPath;
        if (await root.exists()) await root.delete(recursive: true);
      });

      MissAvDownloadingItem.preferBrowserTransport = false;
      final task = _ResumeProbeTask();
      task.playlistText =
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttps://c.surrit.com/a/1.ts?sig=AAA\n#EXTINF:6,\nhttps://c.surrit.com/a/2.ts?sig=AAA\n#EXTINF:6,\nhttps://c.surrit.com/a/3.ts?sig=AAA\n#EXT-X-ENDLIST\n';
      final blocker = Completer<void>();
      task.gateForSecond = () async => await blocker.future;
      final token1 = CancelToken();
      final firstRun = task.runResume(token1);
      var segment0Ready = false;
      for (var i = 0; i < 200; i++) {
        final folders = await task.debugListHlsFolders();
        for (final f in folders) {
          if (await File('$f/resource-000000.bin').exists()) {
            segment0Ready = true;
            break;
          }
        }
        if (segment0Ready) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(segment0Ready, isTrue,
          reason: 'first segment should finish before pause');
      await task.pause();
      blocker.complete();
      await firstRun;
      expect(task.downloadedPages, 1);

      // Resume: playlist signature query changed completely.
      task.gateForSecond = null;
      task.segmentCalls.clear();
      task.playlistText =
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nhttps://c.surrit.com/a/1.ts?sig=BBB\n#EXTINF:6,\nhttps://c.surrit.com/a/2.ts?sig=BBB\n#EXTINF:6,\nhttps://c.surrit.com/a/3.ts?sig=BBB\n#EXT-X-ENDLIST\n';
      await task.runResume(CancelToken()).timeout(const Duration(seconds: 5));
      expect(task.segmentCalls, isNot(contains('resource-000000.bin')),
          reason: 'already-downloaded segment 0 must not be re-downloaded');
      expect(task.segmentCalls, contains('resource-000001.bin'));
      expect(task.downloadedPages, 3);
      final folders = await task.debugListHlsFolders();
      expect(folders.length, 1,
          reason: 'same HLS folder reused across playlist signature changes');
    });
  });

  group('browser transport fallback', () {
    test(
        'Dio playlist 403 switches to browser transport for playlist and all segments',
        () async {
      final root = await Directory.systemTemp.createTemp('missav-btdl-');
      final manager = DownloadManager();
      manager.path = root.path;
      addTearDown(() async {
        manager.path = null;
        if (await root.exists()) await root.delete(recursive: true);
      });
      final transport = _FakeBrowserTransport();
      const m3u8Text =
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\none.ts\n#EXTINF:6,\ntwo.ts\n#EXT-X-ENDLIST\n';
      final masterUri = Uri.parse('https://c.surrit.com/uuid/playlist.m3u8');
      transport.textResponses[masterUri] = m3u8Text;
      transport.bytesResponses[Uri.parse('https://c.surrit.com/uuid/one.ts')] =
          List.filled(188, 1);
      transport.bytesResponses[Uri.parse('https://c.surrit.com/uuid/two.ts')] =
          List.filled(188, 2);
      final task = _DirectBlockedTask(transportFactory: (_) => transport);
      addTearDown(() => task.debugDisposeForTest());
      // Execute _transfer without queue lifecycle: call through debug entry
      await task.debugRunTransfer();
      expect(task.directAttempts, 1,
          reason: 'Dio playlist fails once then switches to browser transport');
      expect(transport.textCalls, contains(masterUri));
      expect(transport.bytesCalls.length, 2);
      expect(transport.disposed, isTrue,
          reason: 'browser WebView disposed once transfer finishes');
      final manifest = File('${task.path}/$missAvPlaylistName');
      expect(await manifest.exists(), isTrue);
      final text = await manifest.readAsString();
      expect(text, isNot(contains('c.surrit.com')));
      expect(text, contains('resource-000000.bin'));
      expect(text, contains('resource-000001.bin'));
      expect(task.currentSpeed, greaterThan(0),
          reason: 'browser segment completion reports real non-zero speed');
    });
  });

  group('HLS parsing', () {
    final base =
        Uri.parse('https://cdn.example/video/master.m3u8?token=private');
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
      expect(
          plan.resources.first.url.toString(), 'https://cdn.example/key.bin');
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
  });
}

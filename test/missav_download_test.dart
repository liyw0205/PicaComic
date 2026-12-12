import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/missav/download.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/hls.dart';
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
    await File(savePath).writeAsBytes(List.filled(188, 0x47));
    yield DownloadingStatus(188, 188, 188, true);
  }

  @override
  Future<void> stop() async {}
}

class _Task extends MissAvDownloadingItem {
  _Task({DownloadProgressCallback? finish, DownloadProgressCallback? error})
      : super(video, 720, finish, error, null);
  int transfers = 0;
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

void main() {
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
  test('VOD is published only after all segments; queue metadata is restorable',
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
    for (final line
        in body.split('\n').where((l) => l.isNotEmpty && !l.startsWith('#'))) {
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
}

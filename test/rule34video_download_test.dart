import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/translations.dart';

R34Video fixtureVideo(
        {String id = '42/fixture', String url = '', String poster = ''}) =>
    R34Video(
        id: id,
        title: 'Fixture video',
        poster: poster,
        sources: [R34VideoSource('720p', url)]);

Uint8List fixtureMp4(int length) {
  final data = Uint8List.fromList(
      List.generate(length, (index) => (index * 31 + 7) & 255));
  data.setRange(
      0, 16, [0, 0, 0, 16, 102, 116, 121, 112, 105, 115, 111, 109, 0, 0, 0, 0]);
  return data;
}

class _Task extends R34VideoDownloadingItem {
  _Task(R34Video video,
      {R34VideoDownloadingItem? callbacks,
      DownloadProgressCallback? finish,
      DownloadProgressCallback? error,
      DownloadProgressCallbackAsync? save,
      String quality = '720p'})
      : super(video, quality, callbacks?.onFinish ?? finish,
            callbacks?.onError ?? error, callbacks?.updateInfo ?? save);

  _Task.fromMap(Map<String, dynamic> map, R34VideoDownloadingItem callbacks)
      : super.fromMap(map, callbacks.onFinish!, callbacks.onError!,
            callbacks.updateInfo!);

  Future<Res<R34Video>> Function(CancelToken)? loader;
  Future<String?> Function()? proxyLoader;
  int loads = 0;
  bool failCommit = false;

  @override
  Future<Res<R34Video>> loadVideo(CancelToken token) async {
    loads++;
    return loader == null ? Res(video) : await loader!(token);
  }

  @override
  Future<String?> loadProxy() async => await proxyLoader?.call();

  @override
  Future<DownloadedItem> toDownloadedItem() {
    if (failCommit) throw const FormatException('Fixture commit failure');
    return super.toDownloadedItem();
  }
}

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Fixture stalled');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late HttpServer server;
  late DownloadManager manager;
  late String oldPath;
  late Notifications oldNotifications;
  late HttpOverrides? oldOverrides;
  late Uint8List bytes;
  final requests = <(String, String?, String?, String?)>[];
  Completer<void>? headGate;
  Completer<void>? bodyGate;
  Completer<void>? partialGate;
  var validator = '"same-video"';
  var ignoreRange = false;

  setUp(() async {
    oldOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    oldNotifications = notifications;
    notifications = Notifications(enabled: false);
    manager = DownloadManager();
    await manager.dispose();
    manager.downloading.clear();
    root = await Directory.systemTemp.createTemp('r34-download-');
    oldPath = appdata.settings[22];
    appdata.settings[22] = root.path;
    await manager.init();
    bytes = fixtureMp4(1024);
    requests.clear();
    validator = '"same-video"';
    ignoreRange = false;
    headGate = null;
    bodyGate = null;
    partialGate = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final response = request.response;
      requests.add((
        request.method,
        request.headers.value('range'),
        request.headers.value('referer'),
        request.headers.value('user-agent')
      ));
      try {
        response.headers.set('etag', validator);
        if (request.method == 'HEAD') {
          await headGate?.future;
          response.contentLength = bytes.length;
        } else {
          final range = request.headers.value('range');
          if (range == null || ignoreRange) {
            response.contentLength = bytes.length;
            response.add(bytes);
          } else {
            final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
            final start = int.parse(match[1]!);
            final end = int.parse(match[2]!);
            response.statusCode = 206;
            response.headers
                .set('content-range', 'bytes $start-$end/${bytes.length}');
            response.contentLength = end - start + 1;
            if (end > 0) await bodyGate?.future;
            if (partialGate != null && end - start > 512 * 1024) {
              response
                  .add(Uint8List.sublistView(bytes, start, start + 512 * 1024));
              await response.flush();
              await partialGate!.future;
              response.add(
                  Uint8List.sublistView(bytes, start + 512 * 1024, end + 1));
            } else {
              response.add(Uint8List.sublistView(bytes, start, end + 1));
            }
          }
        }
        await response.close();
      } on IOException {
        // Cancellation closes sockets while deliberately gated responses wait.
      }
    });
  });

  tearDown(() async {
    if (headGate != null && !headGate!.isCompleted) headGate!.complete();
    if (bodyGate != null && !bodyGate!.isCompleted) bodyGate!.complete();
    if (partialGate != null && !partialGate!.isCompleted) {
      partialGate!.complete();
    }
    await manager.dispose();
    manager.path = null;
    manager.downloading.clear();
    await server.close(force: true);
    appdata.settings[22] = oldPath;
    notifications = oldNotifications;
    HttpOverrides.global = oldOverrides;
    if (await root.exists()) await root.delete(recursive: true);
  });

  String url([String token = 'fresh']) =>
      'http://127.0.0.1:${server.port}/video.mp4?token=$token';

  void enqueue(_Task task) {
    manager.downloading.add(task);
    manager.start();
  }

  Future<_Task> prepareTask(R34Video video) async {
    manager.addRule34VideoDownload(video, '720p');
    await manager.pause();
    final callbacks =
        manager.downloading.removeFirst() as R34VideoDownloadingItem;
    return _Task(video, callbacks: callbacks);
  }

  test('media relay uses the configured proxy without resetting global proxy',
      () async {
    final previous = HttpOverrides.current;
    final task = await prepareTask(
        fixtureVideo(url: 'http://media.test/video.mp4?token=fresh'));
    task.proxyLoader = () async => '127.0.0.1:${server.port}';
    enqueue(task);
    await until(() => manager.downloading.isEmpty);
    expect(await File('${task.path}/video.mp4').readAsBytes(), bytes);
    expect(requests, isNotEmpty);
    expect(HttpOverrides.current, same(previous));
  });

  test('403 on expired v-acctoken link re-fetches detail and resumes',
      () async {
    final localServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final payload = fixtureMp4(1024 * 1024);
    localServer.listen((request) async {
      if (request.uri.queryParameters['token'] == 'expired') {
        request.response.statusCode = 403;
      } else if (request.method == 'HEAD') {
        request.response.headers.set('etag', '"r34-v1"');
        request.response.contentLength = payload.length;
      } else {
        request.response.headers.set('etag', '"r34-v1"');
        final range = request.headers.value('range');
        if (range == null) {
          request.response.contentLength = payload.length;
          request.response.add(payload);
        } else {
          final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
          final start = int.parse(match[1]!);
          final end = int.parse(match[2]!);
          request.response.statusCode = 206;
          request.response.headers
              .set('content-range', 'bytes $start-$end/${payload.length}');
          request.response.contentLength = end - start + 1;
          request.response.add(Uint8List.sublistView(payload, start, end + 1));
        }
      }
      await request.response.close();
    });
    addTearDown(() => localServer.close(force: true));
    String mediaUrl(String token) =>
        'http://127.0.0.1:${localServer.port}/video.mp4?token=$token';
    final initial = fixtureVideo(url: mediaUrl('expired'));
    final task = await prepareTask(initial);
    var loaderCalls = 0;
    task.loader = (_) async {
      loaderCalls++;
      return Res(fixtureVideo(
          url: mediaUrl(loaderCalls == 1 ? 'expired' : 'fresh-2')));
    };
    task.proxyLoader = () async => null;
    enqueue(task);
    await until(() => manager.downloading.isEmpty || manager.error);
    expect(manager.error, isFalse);
    expect(task.loads, greaterThanOrEqualTo(2),
        reason: 'initial load + refresh after 403');
    expect(await File('${task.path}/video.mp4').exists(), isTrue);
    expect(await File('${task.path}/video.mp4').length(), payload.length);
  });

  test('partial transfer survives queue restart with a newly issued URL',
      () async {
    bytes = fixtureMp4(1024 * 1024);
    partialGate = Completer<void>();
    final task = await prepareTask(fixtureVideo(url: url('old')));
    enqueue(task);
    await until(() => task.downloadedPages > 0);
    await manager.pause();
    await manager.persistQueueForTesting();
    final originalPath = task.path;
    final statusFile = File('$originalPath/video.mp4.part.download');
    final checkpoint = jsonDecode(await statusFile.readAsString());
    final savedBytes = checkpoint['blocks'][0]['downloaded'] as int;
    expect(savedBytes, greaterThan(0));
    expect(savedBytes, lessThan(bytes.length));
    expect(checkpoint['resumeKey'], 'rule34video-42:720p');
    expect(checkpoint, isNot(contains('url')));
    expect(File('$originalPath/video.mp4').existsSync(), isFalse);

    // Reopen a copy of the paused on-disk state, as after a process restart.
    final reopened = await Directory('${root.path}/restarted').create();
    final copiedVideo =
        await Directory('${reopened.path}/${task.directory}').create();
    for (final file in Directory(originalPath).listSync().whereType<File>()) {
      await file.copy('${copiedVideo.path}/${file.uri.pathSegments.last}');
    }
    final queueFile = File('${root.path}/newDownload.json');
    expect(await queueFile.readAsString(), isNot(contains('token=')));
    await queueFile.copy('${reopened.path}/newDownload.json');
    await manager.dispose();
    partialGate!.complete();
    partialGate = null;
    appdata.settings[22] = reopened.path;
    await manager.init();
    final restored =
        manager.downloading.removeFirst() as R34VideoDownloadingItem;
    expect(restored.directory, task.directory);
    expect(restored.downloadedPages, task.downloadedPages);
    expect(restored.video.sources, isEmpty);
    final resumed = _Task.fromMap(restored.toMap(), restored);
    resumed.loader = (_) async => Res(fixtureVideo(url: url('renewed')));
    requests.clear();
    enqueue(resumed);
    await until(() => manager.downloading.isEmpty && !manager.isDownloading);
    expect(requests.any((r) => r.$2 == 'bytes=$savedBytes-${bytes.length - 1}'),
        isTrue);
    final completed =
        await manager.getComicOrNull(resumed.id) as R34DownloadedVideo;
    expect(await File(completed.filePath(reopened.path)).readAsBytes(), bytes);
    expect(
        File('${resumed.path}/video.mp4.part.download').existsSync(), isFalse);
  });

  test('failed queue completion retains the task and allows a successful retry',
      () async {
    final task = await prepareTask(fixtureVideo(url: url()));
    task.failCommit = true;
    enqueue(task);
    await until(() => manager.error && !manager.isDownloading);
    expect(manager.downloading.single, same(task));
    expect(manager.isExists(task.id), isFalse);
    expect(await File('${task.path}/video.mp4').readAsBytes(), bytes);
    task.failCommit = false;
    manager.start();
    await until(() => manager.downloading.isEmpty && !manager.isDownloading);
    expect(manager.isExists(task.id), isTrue);
    expect(task.loads, 2);
  });

  test(
      'cancelling a replacement removes partial files and keeps completed video',
      () async {
    final task = await prepareTask(fixtureVideo(url: url()));
    enqueue(task);
    await until(() => manager.downloading.isEmpty && !manager.isDownloading);
    final replacement = await prepareTask(fixtureVideo(url: url('renewed')));
    bodyGate = Completer<void>();
    requests.clear();
    enqueue(replacement);
    await until(() => requests.any((r) => r.$2 == 'bytes=0-1023'));
    expect(replacement.directory, task.directory);
    await manager.cancel(replacement.id);
    expect(manager.downloading, isEmpty);
    expect(manager.isExists(task.id), isTrue);
    expect(await File('${task.path}/video.mp4').readAsBytes(), bytes);
    for (final suffix in ['.part', '.part.download', '.part.download.tmp']) {
      expect(File('${task.path}/video.mp4$suffix').existsSync(), isFalse);
    }
  });

  test('actual queue commits MP4 and restores metadata without stream tokens',
      () async {
    manager.addRule34VideoDownload(fixtureVideo(), '1080p');
    await manager.pause();
    final original =
        manager.downloading.removeFirst() as R34VideoDownloadingItem;
    final task =
        _Task(fixtureVideo(url: url()), callbacks: original, quality: '1080p');
    enqueue(task);
    await until(() => manager.downloading.isEmpty && !manager.isDownloading);
    expect(manager.isDownloading, isFalse);
    final completed =
        await manager.getComicOrNull(task.id) as R34DownloadedVideo;
    expect(completed.quality, '720p');
    expect(await File(completed.filePath(root.path)).readAsBytes(), bytes);
    expect(
        requests
            .every((r) => r.$3 == 'https://rule34video.com/' && r.$4 == webUA),
        isTrue);
    expect(jsonEncode(completed.toJson()), isNot(contains('token=')));
    await manager.dispose();
    await manager.init();
    expect((await manager.getComicOrNull(task.id))!.type,
        DownloadType.rule34video);
    expect(manager.downloading, isEmpty);
  });

  test('favorite placeholder downloads commit freshly loaded detail metadata',
      () async {
    final task = await prepareTask(R34Video(
        id: '42/fixture',
        title: 'Old favorite title',
        poster: '',
        sources: const []));
    task.loader = (_) async => Res(R34Video(
        id: '42/fixture',
        title: 'Updated title',
        poster: '',
        duration: '02:00',
        views: '123',
        artists: const [R34Link('Artist', '/artist/fixture/')],
        sources: [R34VideoSource('720p', url('renewed'))]));
    enqueue(task);
    await until(() => manager.downloading.isEmpty && !manager.isDownloading);
    final completed =
        await manager.getComicOrNull(task.id) as R34DownloadedVideo;
    expect(completed.video.title, 'Updated title');
    expect(completed.video.duration, '02:00');
    expect(completed.video.artists.single.name, 'Artist');
    expect(jsonEncode(completed.toJson()), isNot(contains('token=')));
  });

  test('directory is persisted before the first external operation', () async {
    String? persistedDirectory;
    // Use real queue persistence, including the chosen directory.
    manager.addRule34VideoDownload(fixtureVideo(), '720p');
    await manager.pause();
    final original =
        manager.downloading.removeFirst() as R34VideoDownloadingItem;
    final actual = _Task(fixtureVideo(), callbacks: original);
    actual.loader = (_) async {
      final state = jsonDecode(
          await File('${root.path}/newDownload.json').readAsString());
      persistedDirectory = state['downloading'][0]['directory'] as String?;
      return const Res.error('fixture stop');
    };
    enqueue(actual);
    await until(() => manager.error);
    expect(persistedDirectory, isNotNull);
    expect(persistedDirectory, actual.directory);
    expect(manager.downloading.single, same(actual));
  });

  test('pause during detail waits and prevents late proxy and download',
      () async {
    final gate = Completer<Res<R34Video>>();
    final started = Completer<CancelToken>();
    var proxyCalls = 0;
    var finished = 0;
    var errors = 0;
    final task =
        _Task(fixtureVideo(), finish: () => finished++, error: () => errors++);
    task.loader = (token) {
      started.complete(token);
      return gate.future;
    };
    task.proxyLoader = () async {
      proxyCalls++;
      return null;
    };
    enqueue(task);
    final token = await started.future;
    var paused = false;
    final stopping = manager.pause().then((_) => paused = true);
    await Future<void>.delayed(Duration.zero);
    expect(token.isCancelled, isTrue);
    expect(paused, isFalse);
    gate.complete(Res(fixtureVideo(url: url())));
    await stopping;
    expect(requests, isEmpty);
    expect((proxyCalls, finished, errors), (0, 0, 0));
  });

  test('stop during delayed proxy cannot recreate a removed directory',
      () async {
    final proxyGate = Completer<String?>();
    final started = Completer<void>();
    final task = _Task(fixtureVideo(url: url()));
    task.proxyLoader = () {
      started.complete();
      return proxyGate.future;
    };
    enqueue(task);
    await started.future;
    final directory = task.path;
    final stopping = manager.cancel(task.id);
    proxyGate.complete(null);
    await stopping;
    expect(Directory(directory).existsSync(), isFalse);
    expect(requests, isEmpty);
    expect(manager.downloading, isEmpty);
  });

  test('pause during HTTP HEAD stops transport and restart refetches detail',
      () async {
    headGate = Completer<void>();
    final done = Completer<void>();
    final task = _Task(fixtureVideo(url: url()), finish: () => done.complete());
    enqueue(task);
    await until(() => requests.isNotEmpty);
    await manager.pause().timeout(const Duration(seconds: 3));
    headGate!.complete();
    headGate = null;
    manager.start();
    await done.future.timeout(const Duration(seconds: 5));
    expect(task.loads, 2);
    expect(await File('${task.path}/video.mp4').readAsBytes(), bytes);
  });

  test('invalid MP4 response fails without replacing a previous file',
      () async {
    final failure = Completer<void>();
    final task =
        _Task(fixtureVideo(url: url()), error: () => failure.complete());
    task.directory = 'existing';
    final old = File('${root.path}/existing/video.mp4');
    await old.parent.create();
    await old.writeAsBytes(bytes);
    bytes = Uint8List.fromList(List.filled(128, 60));
    enqueue(task);
    await failure.future.timeout(const Duration(seconds: 5));
    expect(await old.length(), 1024);
    expect(manager.isExists(task.id), isFalse);
  });

  test('repeated start uses one worker while body is in flight', () async {
    bodyGate = Completer<void>();
    final finished = Completer<void>();
    final task =
        _Task(fixtureVideo(url: url()), finish: () => finished.complete());
    enqueue(task);
    await until(() => requests.any((r) => r.$2 == 'bytes=0-1023'));
    for (var i = 0; i < 20; i++) {
      task.start();
    }
    bodyGate!.complete();
    await finished.future.timeout(const Duration(seconds: 5));
    expect(task.loads, 1);
    expect(requests.where((r) => r.$1 == 'HEAD').length, 1);
  });

  test('serialized tasks preserve enum ordinals and reject mismatched identity',
      () {
    final task = _Task(fixtureVideo());
    final encoded =
        jsonDecode(jsonEncode(task.toMap())) as Map<String, dynamic>;
    final restored = downloadingItemFromMap(encoded, () {}, () {}, () async {});
    expect(restored, isA<R34VideoDownloadingItem>());
    expect(restored.id, 'rule34video-42');
    expect(restored.haveEps, isFalse);
    expect(DownloadType.favorite.index, 7);
    expect(DownloadType.rule34video.index, 8);
    encoded['id'] = 'rule34video-43';
    expect(() => downloadingItemFromMap(encoded, () {}, () {}, () async {}),
        throwsFormatException);
  });

  for (final scenario in [
    'renewed token',
    'changed validator',
    'different quality',
    'ignored range'
  ]) {
    test('stable resume identity: $scenario', () async {
      final file = File('${root.path}/video.part');
      await file.writeAsBytes([...bytes.take(512), ...List.filled(512, 0)]);
      await File('${file.path}.download').writeAsString(jsonEncode({
        'version': 1,
        'resumeKey': 'rule34video-42:720p',
        'size': bytes.length,
        'validator':
            scenario == 'changed validator' ? '"old-video"' : validator,
        'blocks': [
          {'start': 0, 'end': bytes.length, 'downloaded': 512}
        ],
      }));
      ignoreRange = scenario == 'ignored range';
      final transfer = FileDownloader(url('new'), file.path, null,
          resumeKey: scenario == 'different quality'
              ? 'rule34video-42:1080p'
              : 'rule34video-42:720p');
      final statuses = await transfer.start().toList();
      expect(statuses.last.isFinished, isTrue);
      expect(await file.readAsBytes(), bytes);
      final resumes = requests.any((r) => r.$2 == 'bytes=512-1023');
      expect(resumes, scenario == 'renewed token');
      expect(File('${file.path}.download').existsSync(), isFalse);
    });
  }
}

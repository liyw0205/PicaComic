import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/foundation/image_manager.dart' show ImageManager;
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/tools/download_residue_cleaner.dart';
import 'package:pica_comic/network/download_queue_codec.dart';
import 'package:pica_comic/tools/network_connectivity_probe.dart';
import 'package:pica_comic/tools/source_health_checker.dart';

import 'file_downloader_regression.dart';

class _ImageCacheFixture implements ImageManager {
  final deletedKeys = <String>[];

  @override
  Future<void> delete(String key) async {
    deletedKeys.add(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LinksFixtureDownloadingItem extends DownloadingItem {
  _LinksFixtureDownloadingItem(this._responses)
      : super(null, null, null, 'links-fixture', type: DownloadType.other);

  final List<Map<int, List<String>>> _responses;
  int fetchCount = 0;

  @override
  Future<Map<int, List<String>>> getLinks() async {
    return _responses[fetchCount++];
  }

  @override
  Stream<DownloadProgress> downloadImage(String link) => const Stream.empty();

  @override
  String get cover => '';

  @override
  String get title => 'links fixture';

  @override
  Map<String, dynamic> toMap() => const {};

  @override
  Future<DownloadedItem> toDownloadedItem() => throw UnimplementedError();
}

void main() {
  group('transfer speed samples', () {
    test('brief zeros smooth speed but repeated zeros cannot postpone expiry',
        () {
      var elapsed = Duration.zero;
      final speed = DownloadSpeedTracker(elapsed: () => elapsed);
      speed.recordSample(0);
      speed.recordSample(-200);
      expect(speed.currentSpeed, 0);
      speed.recordSample(1000);
      expect(speed.currentSpeed, 1000);
      elapsed = const Duration(milliseconds: 500);
      speed.recordSample(2000);
      expect(speed.currentSpeed, inExclusiveRange(1000, 2000));
      elapsed = const Duration(milliseconds: 1500);
      speed.recordSample(0);
      expect(speed.currentSpeed, greaterThan(0));
      elapsed = const Duration(milliseconds: 2400);
      speed.recordSample(-1);
      expect(speed.currentSpeed, greaterThan(0));
      elapsed = const Duration(milliseconds: 2500);
      expect(speed.currentSpeed, 0,
          reason:
              'expiry is measured from positive data, not from zero events');
      speed.recordSample(300);
      expect(speed.currentSpeed, 300,
          reason: 'stale samples do not smooth recovery');
      speed.reset();
      expect(speed.currentSpeed, 0);
      speed.recordSample(600);
      expect(speed.currentSpeed, 600,
          reason: 'pause/retry discards old samples');
      elapsed = const Duration(seconds: 10);
      expect(speed.currentSpeed, 0,
          reason: 'silence also expires without events');
    });
    test('comic recorder rejects invalid deltas and resets on pause and retry',
        () async {
      final item = _LinksFixtureDownloadingItem([]);
      addTearDown(item.stopRecorder);
      item.runRecorder();
      item.onData(1200);
      item.onData(-100);
      item.onData(0);
      item.onNextSecond(item.timer!);
      expect(item.downloadedBytes, 1200);
      expect(item.currentSpeed, 1200);
      item.onNextSecond(item.timer!);
      expect(item.currentSpeed, greaterThan(0),
          reason: 'one empty tick is brief');
      await item.pause();
      expect(item.currentSpeed, 0);
      expect(item.downloadedBytes, 1200,
          reason: 'pause preserves byte progress');
      item.runRecorder();
      item.onNextSecond(item.timer!);
      expect(item.currentSpeed, 0,
          reason: 'resume has no leftover byte sample');
      item.recordSpeed(700);
      final retry = item.retry();
      expect(item.currentSpeed, 0, reason: 'retry resets before its delay');
      expect(item.downloadedBytes, 1200);
      await retry;
    });
  });

  test('subsecond file transfer reports a positive terminal speed', () async {
    final temp = await Directory.systemTemp.createTemp('file-speed-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() async {
      HttpOverrides.global = previous;
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    server.listen((request) async {
      final response = request.response;
      response.contentLength = 188;
      if (request.method != 'HEAD') {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        response.add(List.filled(188, 0x47));
      }
      await response.close();
    });
    final file = File('${temp.path}/segment.ts');
    final downloader = FileDownloader(
        'http://127.0.0.1:${server.port}/segment', file.path, null);
    final statuses = await downloader.start().toList();
    expect(statuses.last.isFinished, isTrue);
    expect(statuses.last.downloadedBytes, 188);
    expect(statuses.last.bytesPerSecond, greaterThan(0),
        reason: 'small HLS resources finish before the first one-second timer');
    expect(await file.length(), 188);
  });

  for (final scenario in fileDownloadCases) {
    test(scenario, () async {
      final overrides = HttpOverrides.current;
      addTearDown(() => HttpOverrides.global = overrides);
      await HttpOverrides.runZoned(() => verifyFileDownload(scenario));
    });
  }

  test('cancel waits for pending cache-file read before directory cleanup',
      () async {
    final temp = await Directory.systemTemp.createTemp('image-task-cancel-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final destination = Directory('${temp.path}/comic');
    await destination.create();
    final output = File('${destination.path}/0.png');
    final readStarted = Completer<void>();
    final readGate = Completer<List<int>>();
    final source = StreamController<DownloadProgress>();
    final cancelTask = createImageDownloadTaskCancelForTesting(
      source.stream,
      destination.path,
      '0',
      readData: (_) {
        readStarted.complete();
        return readGate.future;
      },
    );

    source.add(const DownloadProgress(1, 1, 'https://example.test/image', ''));
    await readStarted.future;

    var cleanupFinished = false;
    final cleanup = cancelTask().then((_) async {
      await destination.delete(recursive: true);
      cleanupFinished = true;
    });
    try {
      await Future<void>.delayed(Duration.zero);
      expect(cleanupFinished, isFalse,
          reason: 'cleanup must wait for the in-flight file read');
    } finally {
      if (!readGate.isCompleted) {
        readGate.complete(image.encodePng(image.Image(width: 1, height: 1)));
      }
    }

    await cleanup;
    await Future<void>.delayed(Duration.zero);
    expect(await output.exists(), isFalse);
    expect(await destination.exists(), isFalse,
        reason: 'a cancelled task must not recreate a deleted directory');
    await source.close();
  });

  test('image task waits for asynchronous completion callback', () async {
    final temp = await Directory.systemTemp.createTemp('image-task-finish-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final callbackStarted = Completer<void>();
    final callbackGate = Completer<void>();
    final source = Stream<DownloadProgress>.value(
      const DownloadProgress(
        1,
        1,
        'https://example.test/image',
        '',
      ),
    );
    final completion = runImageDownloadTaskForTesting(
      source,
      temp.path,
      '0',
      readData: (_) async => image.encodePng(image.Image(width: 1, height: 1)),
      onFinished: () async {
        callbackStarted.complete();
        await callbackGate.future;
      },
    );

    await callbackStarted.future;
    var completed = false;
    completion.whenComplete(() => completed = true);
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);

    callbackGate.complete();
    expect(await completion, isNull);
    expect(completed, isTrue);
  });

  test('image task exposes completion callback errors', () async {
    final temp = await Directory.systemTemp.createTemp('image-task-error-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final error = await runImageDownloadTaskForTesting(
      Stream<DownloadProgress>.value(
        const DownloadProgress(1, 1, 'https://example.test/image', ''),
      ),
      temp.path,
      '0',
      readData: (_) async => image.encodePng(image.Image(width: 1, height: 1)),
      onFinished: () => throw StateError('finish callback failed'),
    );

    expect(error, isA<StateError>());
  });

  for (final inline in [false, true]) {
    for (final validated in [false, true]) {
      test(
          'empty image payload fails without writing (inline=$inline, validated=$validated)',
          () async {
        final temp = await Directory.systemTemp.createTemp('image-task-empty-');
        final cache = _ImageCacheFixture();
        final previousCache = ImageManager.cache;
        ImageManager.cache = cache;
        addTearDown(() async {
          ImageManager.cache = previousCache;
          if (await temp.exists()) await temp.delete(recursive: true);
        });

        const cacheKey = 'empty-image-cache-key';
        var readCalls = 0;
        var finishCalls = 0;
        var completed = false;
        final callbackStarted = Completer<void>();
        final callbackGate = Completer<void>();
        addTearDown(() {
          if (!callbackGate.isCompleted) callbackGate.complete();
        });
        final completion = runImageDownloadTaskForTesting(
          Stream<DownloadProgress>.value(
            DownloadProgress(1, 1, 'https://example.test/empty-image', '',
                inline ? Uint8List(0) : null, null, cacheKey, validated),
          ),
          temp.path,
          '0',
          readData: (_) async {
            readCalls++;
            return Uint8List(0);
          },
          onFinished: () async {
            finishCalls++;
            callbackStarted.complete();
            await callbackGate.future;
          },
        );
        completion.then((_) => completed = true);
        await callbackStarted.future.timeout(const Duration(seconds: 5));
        try {
          await Future<void>.delayed(Duration.zero);
          expect(completed, isFalse);
        } finally {
          callbackGate.complete();
        }
        final error = await completion;

        expect(await Directory(temp.path).list().toList(), isEmpty);
        expect(error, isA<FormatException>());
        expect(cache.deletedKeys, [cacheKey]);
        expect(finishCalls, 1);
        expect(readCalls, inline ? 0 : 1);
      });
    }
  }

  test('download progress reserves completion for a separate event', () {
    final exactLength =
        DownloadProgress.inProgress(128, 128, 'image', '/tmp/image');
    expect(exactLength.finished, isFalse);
    expect(exactLength.expectedBytes, 129);

    final overrun =
        DownloadProgress.inProgress(129, 128, 'image', '/tmp/image');
    expect(overrun.finished, isFalse);

    final unknownLength =
        DownloadProgress.inProgress(128, null, 'image', '/tmp/image');
    expect(unknownLength.finished, isFalse);

    const completed = DownloadProgress(128, 128, 'image', '/tmp/image');
    expect(completed.finished, isTrue);

    const validated = DownloadProgress(
        128, 128, 'image', '/tmp/image', null, null, 'image', true);
    expect(validated.imageValidated, isTrue);
  });

  test('empty page links cannot be accepted as a completed download', () async {
    final item = _LinksFixtureDownloadingItem([
      <int, List<String>>{},
      <int, List<String>>{
        0: ['page']
      },
    ]);

    await expectLater(
      item.ensureDownloadLinksForTesting(),
      throwsA(isA<FormatException>()),
    );
    expect(item.links, isNull);

    await item.ensureDownloadLinksForTesting();
    expect(item.fetchCount, 2);
    expect(item.links, <int, List<String>>{
      0: ['page']
    });
  });

  test('a chapter with no pages is not a valid download snapshot', () async {
    final item = _LinksFixtureDownloadingItem([
      <int, List<String>>{
        0: ['page'],
        1: <String>[]
      },
    ]);

    await expectLater(
      item.ensureDownloadLinksForTesting(),
      throwsA(isA<FormatException>()),
    );
    expect(item.links, isNull);
  });

  group('download residue cleaner', () {
    test('removes only stale hls and temporary files outside active queue',
        () async {
      final root = await Directory.systemTemp.createTemp('dl-residue-');
      addTearDown(() => root.delete(recursive: true));
      // Active task folder must stay untouched
      final activeTask = Directory('${root.path}/active_task');
      await Directory('${activeTask.path}/hls-720').create(recursive: true);
      await File('${activeTask.path}/hls-720/resource-000000.bin')
          .writeAsBytes(List.filled(100, 1));
      // Stale orphan task folder
      final stale = Directory('${root.path}/old_video');
      await Directory('${stale.path}/hls-abcd1234').create(recursive: true);
      await File('${stale.path}/hls-abcd1234/resource-000000.bin')
          .writeAsBytes(List.filled(200, 2));
      await File('${stale.path}/video.mp4.part')
          .writeAsBytes(List.filled(50, 3));
      await File('${stale.path}/video.mp4').writeAsBytes(List.filled(80, 4));
      await File('${stale.path}/video.m3u8').writeAsString('#EXTM3U');

      final report = await DownloadResidueCleaner.scan(
        root: root,
        activeTaskDirectories: {activeTask.path},
      );
      expect(report.totalBytes, 250);
      expect(report.fileCount, 2);
      await DownloadResidueCleaner.clean(report);
      expect(await File('${stale.path}/video.mp4').exists(), isTrue);
      expect(await File('${stale.path}/video.m3u8').exists(), isTrue);
      expect(await Directory('${stale.path}/hls-abcd1234').exists(), isFalse);
      expect(
          await File('${activeTask.path}/hls-720/resource-000000.bin').exists(),
          isTrue);
    });
  });

  group('DownloadQueueCodec', () {
    test('validates version and generation and restores matching paused ids',
        () {
      expect(() => DownloadQueueCodec.decodeEnvelope('bad'),
          throwsFormatException);
      expect(
          () => DownloadQueueCodec.decodeEnvelope({
                'version': 99,
                'downloading': [],
              }),
          throwsFormatException);
      final env = DownloadQueueCodec.decodeEnvelope({
        'version': 1,
        'state': 'committed',
        'generation': 42,
        'pausedIds': ['a', 'b', 'c'],
        'downloading': [],
      });
      expect(DownloadQueueCodec.generationOf(env), 42);
      expect(DownloadQueueCodec.restorePausedIds(env, ['a', 'c']), {'a', 'c'});
    });
  });

  group('connectivity and source health probes', () {
    test(
        'NetworkConnectivityProbe classifies ok, cloudflare, blocked and timeout',
        () async {
      final results = await NetworkConnectivityProbe.probeAll(
        fetcher: (uri) async {
          if (uri.host.contains('missav')) {
            return (
              statusCode: 403,
              body: '<script>window._cf_chl_opt=1</script>',
              cfMitigated: null
            );
          }
          if (uri.host.contains('jable')) {
            throw Exception('timeout');
          }
          if (uri.host.contains('iwara')) {
            return (statusCode: 429, body: '', cfMitigated: null);
          }
          return (statusCode: 200, body: '<html>ok</html>', cfMitigated: null);
        },
      );
      final byName = {for (final r in results) r.name: r};
      expect(byName['MissAV']!.status, 'cloudflare');
      expect(byName['Jable']!.status, 'failed');
      expect(byName['Iwara']!.status, 'blocked');
      expect(byName['Picacg']!.status, 'ok');
    });

    test('SourceHealthChecker updates items and redacts report', () async {
      final updates = <int>[];
      final items = await SourceHealthChecker.runAll(
        enabledKeys: ['missav', 'jable'],
        probe: (item) async {
          item.state = item.key == 'missav'
              ? SourceHealthState.challenge
              : SourceHealthState.healthy;
          item.milliseconds = 123;
          return item;
        },
        onUpdate: (list) => updates.add(list.length),
      );
      expect(items, hasLength(2));
      expect(updates, isNotEmpty);
      final report = SourceHealthChecker.formatReport(
          items, 'http://user:secret@127.0.0.1:8080');
      expect(report, isNot(contains('secret')));
      expect(report, contains('MissAV'));
    });
  });
}

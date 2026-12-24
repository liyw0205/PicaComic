import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:pica_comic/pages/favorites/local_favorites.dart';
import 'package:pica_comic/tools/translations.dart';

class _FakeStuckItem extends DownloadingItem {
  _FakeStuckItem(this.stopFuture)
      : super(() {}, () {}, () async {}, 'stuck-test-id',
            type: DownloadType.picacg);
  final Future<void> stopFuture;
  @override
  String get title => 'stuck';
  @override
  String get cover => '';
  @override
  Future<Map<int, List<String>>> getLinks() async => {};
  @override
  Stream<DownloadProgress> downloadImage(String link) => const Stream.empty();
  @override
  bool get haveEps => false;
  @override
  Future<DownloadedItem> toDownloadedItem() async => throw UnimplementedError();
  @override
  void start() {}
  @override
  Future<void> pause() => stopFuture;
  @override
  Future<void> stop() => stopFuture;
  @override
  DownloadType get type => DownloadType.picacg;
  @override
  Map<String, dynamic> toMap() => {};
}

class _TestDownloadingItem extends DownloadingItem {
  _TestDownloadingItem(String id,
      {DownloadProgressCallback? onFinish, Future<void> Function()? updateInfo})
      : super(onFinish, null, updateInfo, id, type: DownloadType.favorite);

  int startCount = 0;
  int stopCount = 0;
  Completer<void>? onStarted;
  Completer<void>? onStopStarted;
  Completer<void>? stopGate;
  Completer<void>? onFinishCleanupStarted;
  Completer<void>? finishCleanupGate;
  Future<void> Function()? onStopFinished;
  Completer<CancelToken>? onCoverRequestStarted;
  Completer<void>? downloadedItemGate;
  DownloadedItem? downloadedItem;
  bool runBaseStart = false;
  String titleForTesting = '';
  String coverForTesting = '';
  Map<int, List<String>> linksForTesting = {};
  Stream<DownloadProgress> imageStream = const Stream.empty();

  @override
  void start() {
    startCount++;
    onStarted?.complete();
    if (runBaseStart) super.start();
  }

  @override
  Future<void> stop() async {
    stopCount++;
    await super.pause();
    onStopStarted?.complete();
    await stopGate?.future;
    await onStopFinished?.call();
  }

  @override
  Future<void> downloadCover({
    bool Function()? shouldContinue,
    CancelToken? cancelToken,
  }) async {
    onCoverRequestStarted?.complete(cancelToken!);
    await super.downloadCover(
      shouldContinue: shouldContinue,
      cancelToken: cancelToken,
    );
  }

  @override
  String get cover => coverForTesting;

  @override
  Future<Map<int, List<String>>> getLinks() async => linksForTesting;

  @override
  Stream<DownloadProgress> downloadImage(String link) => imageStream;

  @override
  String get title => titleForTesting;

  @override
  Map<String, dynamic> toMap() => toBaseMap();

  @override
  Future<void> waitForFinishCleanup() async {
    onFinishCleanupStarted?.complete();
    await finishCleanupGate?.future;
    await super.waitForFinishCleanup();
  }

  @override
  FutureOr<DownloadedItem> toDownloadedItem() async {
    await downloadedItemGate?.future;
    return downloadedItem ?? (throw UnimplementedError());
  }
}

class _TestDownloadedItem implements DownloadedItem {
  @override
  double? comicSize;

  @override
  String? directory;

  @override
  List<int> get downloadedEps => const [];

  @override
  List<String> get eps => const [];

  @override
  String get id => 'fixture';

  @override
  String get name => 'fixture';

  @override
  String get subTitle => '';

  @override
  List<String> get tags => const [];

  @override
  DateTime? time;

  @override
  DownloadType get type => DownloadType.favorite;

  @override
  Map<String, dynamic> toJson() => const {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};

  late DownloadManager manager;
  late Directory temp;
  late String? oldPath;
  late bool oldIsDownloading;
  late List<DownloadingItem> oldQueue;

  setUp(() async {
    manager = DownloadManager();
    oldPath = manager.path;
    oldIsDownloading = manager.isDownloading;
    oldQueue = manager.downloading.toList();
    manager.downloading.clear();
    manager.isDownloading = false;
    temp = await Directory.systemTemp.createTemp('favorite-download-test-');
    manager.path = temp.path;
  });

  tearDown(() async {
    manager.downloading.clear();
    manager.downloading.addAll(oldQueue);
    manager.path = oldPath;
    manager.isDownloading = oldIsDownloading;
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  FavoriteItem createFavoriteItem() => FavoriteItem(
        target: 'fixture',
        name: 'fixture',
        coverPath: '',
        author: '',
        type: FavoriteType.picacg,
        tags: const [],
      );

  test('WNACG favorites resolve the persisted download id', () {
    final favorite = FavoriteItem(
      target: '405320',
      name: 'Fixture WNACG comic',
      coverPath: '',
      author: '',
      type: FavoriteType.htManga,
      tags: const [],
    );

    expect(favorite.toDownloadId(), 'Ht405320');
  });

  test('legacy built-in favorite keys keep their download identity', () {
    final favorite = FavoriteItem(
      target: 'legacy-picacg',
      name: 'Legacy PICACG favorite',
      coverPath: '',
      author: '',
      type: FavoriteType('picacg'.hashCode),
      tags: const [],
    );

    expect(favorite.available, isTrue);
    expect(favorite.type.comicType, ComicType.picacg);
    expect(favorite.toDownloadId(), 'legacy-picacg');

    manager.isDownloading = true;
    manager.addFavoriteDownload(favorite);
    expect(manager.downloading.single.id, 'legacy-picacg');
  });

  test('batch-safe favorite entry ignores an unavailable source', () {
    final favorite = FavoriteItem(
      target: 'fixture',
      name: 'Unavailable source',
      coverPath: '',
      author: '',
      type: FavoriteType(999),
      tags: const [],
    );

    expect(favorite.addDownload, returnsNormally);
  });

  FavoriteDownloading createFavorite(Future<DownloadingItem> Function() load,
      {String? directory = 'fixture', Future<void> Function()? updateInfo}) {
    final favorite = createFavoriteItem();
    final item = FavoriteDownloading(
      favorite,
      () {},
      () {},
      updateInfo ?? () async {},
      'fixture',
      loadDownloadLogic: load,
    )..directory = directory;
    return item;
  }

  test('duplicate start calls share one details request and start once',
      () async {
    final loadResult = Completer<DownloadingItem>();
    final started = Completer<void>();
    var loadCount = 0;
    final logic = _TestDownloadingItem('fixture')..onStarted = started;
    final favorite = createFavorite(() {
      loadCount++;
      return loadResult.future;
    });
    manager.downloading.add(favorite);
    manager.isDownloading = true;

    favorite.start();
    favorite.start();
    await Future<void>.delayed(Duration.zero);
    expect(loadCount, 1);

    loadResult.complete(logic);
    await started.future;
    expect(manager.downloading.first, same(logic));
    expect(logic.startCount, 1);
  });

  test('repeated favorite enqueue is deduplicated by durable task id',
      () async {
    manager.isDownloading = true;
    final favorite = createFavoriteItem();

    manager.addFavoriteDownload(favorite);
    manager.addFavoriteDownload(favorite);

    expect(manager.downloading, hasLength(1));
    expect(manager.downloading.single.id, 'fixture');
    await manager.dispose();
  });

  test('first start persists the directory before network work', () async {
    final persistedDirectory = Completer<String?>();
    late _TestDownloadingItem item;
    item = _TestDownloadingItem(
      'first-start',
      updateInfo: () async {
        await manager.persistQueueForTesting();
        if (!persistedDirectory.isCompleted) {
          persistedDirectory.complete(item.directory);
        }
      },
    )
      ..titleForTesting = 'first-start'
      ..runBaseStart = true;
    manager.downloading.add(item);
    manager.isDownloading = true;

    item.start();

    expect(await persistedDirectory.future.timeout(const Duration(seconds: 5)),
        'first-start');
    expect(await Directory('${temp.path}/first-start').exists(), isTrue);
    final snapshot =
        jsonDecode(await File('${temp.path}/newDownload.json').readAsString())
            as Map;
    expect(
        (snapshot['downloading'] as List).single['directory'], 'first-start');
    await manager.dispose();
  });

  test('favorite wrapper persists its assigned directory before replacement',
      () async {
    final loadResult = Completer<DownloadingItem>();
    final replaced = Completer<void>();
    var writes = 0;
    final favorite = createFavorite(
      () => loadResult.future,
      directory: null,
      updateInfo: () async {
        await manager.persistQueueForTesting();
        writes++;
        if (writes == 2 && !replaced.isCompleted) replaced.complete();
      },
    );
    final logic = _TestDownloadingItem('fixture');
    manager.downloading.add(favorite);
    manager.isDownloading = true;

    favorite.start();
    await Future<void>.delayed(Duration.zero);
    loadResult.complete(logic);
    await replaced.future.timeout(const Duration(seconds: 5));

    expect(manager.downloading.first, same(logic));
    final snapshot =
        jsonDecode(await File('${temp.path}/newDownload.json').readAsString())
            as Map;
    expect((snapshot['downloading'] as List).single['directory'], 'fixture');
    await manager.dispose();
  });

  test('a changed queue head is not replaced after details load', () async {
    final loadResult = Completer<DownloadingItem>();
    var loadCount = 0;
    final logic = _TestDownloadingItem('fixture');
    final favorite = createFavorite(() {
      loadCount++;
      return loadResult.future;
    });
    final other = _TestDownloadingItem('fixture');
    manager.downloading.add(favorite);
    manager.isDownloading = true;

    favorite.start();
    await Future<void>.delayed(Duration.zero);
    expect(loadCount, 1);

    manager.downloading.removeFirst();
    manager.downloading.addFirst(other);
    loadResult.complete(logic);
    await Future<void>.delayed(Duration.zero);

    expect(manager.downloading.first, same(other));
    expect(logic.startCount, 0);
  });

  test('start during cancellation waits for stop before starting next item',
      () async {
    final stopStarted = Completer<void>();
    final stopGate = Completer<void>();
    final first = _TestDownloadingItem('first')
      ..onStopStarted = stopStarted
      ..stopGate = stopGate;
    final next = _TestDownloadingItem('next');
    manager.downloading
      ..add(first)
      ..add(next);
    manager.isDownloading = true;

    final cancellation = manager.cancel('first');
    try {
      await stopStarted.future;
      manager.start();
      expect(first.startCount, 0);
      expect(manager.isDownloading, isFalse);

      stopGate.complete();
      await cancellation;
      expect(manager.downloading.first, same(next));
      expect(first.startCount, 0);
      expect(next.startCount, 1);
      expect(manager.isDownloading, isTrue);
    } finally {
      if (!stopGate.isCompleted) stopGate.complete();
      await cancellation;
    }
  });

  test('lifecycle gate defers start, enqueue, and move-to-first requests',
      () async {
    final first = _TestDownloadingItem('first');
    final second = _TestDownloadingItem('second');
    manager.downloading
      ..add(first)
      ..add(second);
    manager.isDownloading = false;

    final entered = Completer<void>();
    final release = Completer<void>();
    final lifecycle = manager.runLifecycleForTesting(() async {
      entered.complete();
      await release.future;
      return null;
    });
    await entered.future;

    manager.start();
    final move = manager.moveToFirst(second);
    expect(first.startCount, 0);
    expect(manager.downloading.toList(), [first, second]);

    final favorite = createFavoriteItem()..target = 'queued-during-lifecycle';
    manager.addFavoriteDownload(favorite);
    expect(manager.downloading.toList(), [first, second]);

    release.complete();
    await lifecycle;
    await move;

    expect(manager.downloading.first, same(second));
    expect(
        manager.downloading.any((item) => item.id == 'queued-during-lifecycle'),
        isTrue);
    expect(first.startCount, 1);
    expect(second.startCount, 1);
  });

  test('lifecycle flush failure releases the gate and keeps the task queued',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final lifecycle = manager.runLifecycleForTesting(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;

    final favorite = createFavoriteItem()..target = 'flush-failure';
    manager.addFavoriteDownload(favorite);
    await Directory('${temp.path}/newDownload.json.tmp').create();

    release.complete();
    await expectLater(lifecycle, throwsA(isA<FileSystemException>()));

    expect(manager.downloading.map((item) => item.id), ['flush-failure']);
    expect(manager.isDownloading, isFalse);

    // The failed flush must not permanently block later lifecycle requests.
    await manager.runLifecycleForTesting(() async {});
  });

  test('pause during cancellation suppresses automatic queue restart',
      () async {
    final stopStarted = Completer<void>();
    final stopGate = Completer<void>();
    final first = _TestDownloadingItem('first')
      ..onStopStarted = stopStarted
      ..stopGate = stopGate;
    final next = _TestDownloadingItem('next');
    manager.downloading
      ..add(first)
      ..add(next);
    manager.isDownloading = true;

    final cancellation = manager.cancel('first');
    try {
      await stopStarted.future;
      await manager.pause();
      stopGate.complete();
      await cancellation;
      expect(manager.downloading.first, same(next));
      expect(next.startCount, 0);
      expect(manager.isDownloading, isFalse);
    } finally {
      if (!stopGate.isCompleted) stopGate.complete();
      await cancellation;
    }
  });

  test('duplicate cancellation waits for the in-flight stop and save',
      () async {
    final stopStarted = Completer<void>();
    final stopGate = Completer<void>();
    final first = _TestDownloadingItem('first')
      ..onStopStarted = stopStarted
      ..stopGate = stopGate;
    final next = _TestDownloadingItem('next');
    manager.downloading
      ..add(first)
      ..add(next);
    manager.isDownloading = true;

    final firstCancellation = manager.cancel('first');
    var duplicateCompleted = false;
    try {
      await stopStarted.future;
      final duplicateCancellation = manager.cancel('first').then((_) {
        duplicateCompleted = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(duplicateCompleted, isFalse);

      stopGate.complete();
      await firstCancellation;
      await duplicateCancellation;
      expect(duplicateCompleted, isTrue);
      expect(manager.downloading.first, same(next));
    } finally {
      if (!stopGate.isCompleted) stopGate.complete();
      await firstCancellation;
    }
  });

  test('failed cancellation snapshot restores task and keeps queue paused',
      () async {
    final first = _TestDownloadingItem('first')..directory = 'first';
    final next = _TestDownloadingItem('next')..directory = 'next';
    manager.downloading
      ..add(first)
      ..add(next);
    manager.isDownloading = true;
    await manager.persistQueueForTesting();

    final backupDirectory = Directory('${temp.path}/newDownload.json.bak');
    var sabotage = true;
    first.onStopFinished = () async {
      if (sabotage) {
        sabotage = false;
        await backupDirectory.create();
      }
    };

    await expectLater(
      manager.cancel(first.id),
      throwsA(isA<FileSystemException>()),
    );
    expect(manager.downloading.toList(), [first, next]);
    expect(manager.isDownloading, isFalse);
    expect(first.stopCount, 1);
    expect(next.startCount, 0);

    final persistedAfterFailure =
        jsonDecode(await File('${temp.path}/newDownload.json').readAsString())
            as Map;
    expect((persistedAfterFailure['downloading'] as List), hasLength(2));
    expect(
      temp.listSync().whereType<FileSystemEntity>().where(
          (entity) => entity.path.contains('newDownload.json.tmp.failed.')),
      isNotEmpty,
    );

    await backupDirectory.delete(recursive: true);
    await manager.cancel(first.id);
    expect(manager.downloading.toList(), [next]);
    expect(next.startCount, 0);
    final persistedAfterRetry =
        jsonDecode(await File('${temp.path}/newDownload.json').readAsString())
            as Map;
    expect((persistedAfterRetry['downloading'] as List), hasLength(1));
    expect((persistedAfterRetry['downloading'] as List).single['id'], 'next');
  });

  test('dispose waits for cancellation before stopping the same task',
      () async {
    final stopStarted = Completer<void>();
    final stopGate = Completer<void>();
    final item = _TestDownloadingItem('dispose-race')
      ..onStopStarted = stopStarted
      ..stopGate = stopGate;
    manager.downloading.add(item);
    manager.isDownloading = true;

    final cancellation = manager.cancel(item.id);
    try {
      await stopStarted.future;
      final disposal = manager.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(item.stopCount, 1);

      stopGate.complete();
      await cancellation;
      await disposal;
      expect(item.stopCount, 1);
    } finally {
      if (!stopGate.isCompleted) stopGate.complete();
      await cancellation;
    }
  });

  test('pause cancels an in-flight cover request', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requestStarted = Completer<HttpResponse>();
    final serving = server.listen((request) {
      if (!requestStarted.isCompleted) {
        requestStarted.complete(request.response);
      }
    });
    final coverStarted = Completer<CancelToken>();
    final item = _TestDownloadingItem('cover-cancel')
      ..directory = 'cover-cancel'
      ..runBaseStart = true
      ..linksForTesting = {
        0: ['https://example.test/page.jpg']
      }
      ..coverForTesting =
          'http://${server.address.address}:${server.port}/cover.jpg'
      ..onCoverRequestStarted = coverStarted;
    manager.downloading.add(item);
    manager.isDownloading = true;

    try {
      item.start();
      final token =
          await coverStarted.future.timeout(const Duration(seconds: 5));
      await requestStarted.future.timeout(const Duration(seconds: 5));

      await item.pause();

      expect(token.isCancelled, isTrue);
      expect(await File('${item.path}/cover.jpg').exists(), isFalse);
    } finally {
      if (requestStarted.isCompleted) {
        final response = await requestStarted.future;
        try {
          await response.close();
        } catch (_) {}
      }
      await serving.cancel();
      await server.close(force: true);
    }
  });

  test('cancel during finish cleanup cannot finish the next queue item',
      () async {
    final finishCleanupStarted = Completer<void>();
    final finishCleanupGate = Completer<void>();
    final stopStarted = Completer<void>();
    final stopGate = Completer<void>();
    var finishCalls = 0;
    final firstDirectory = Directory('${temp.path}/first');
    await firstDirectory.create();
    await File('${firstDirectory.path}/cover.jpg').writeAsBytes([1]);

    final first = _TestDownloadingItem('first', onFinish: () {
      finishCalls++;
      manager.downloading.removeFirst();
    })
      ..directory = 'first'
      ..runBaseStart = true
      ..linksForTesting = {
        0: ['page']
      }
      ..imageStream = Stream.value(DownloadProgress(
          1,
          1,
          'https://example.test/page',
          '',
          Uint8List.fromList(image.encodePng(image.Image(width: 1, height: 1))),
          null,
          'page',
          true))
      ..onFinishCleanupStarted = finishCleanupStarted
      ..finishCleanupGate = finishCleanupGate
      ..onStopStarted = stopStarted
      ..stopGate = stopGate;
    final next = _TestDownloadingItem('next');
    manager.downloading
      ..add(first)
      ..add(next);
    manager.isDownloading = true;

    first.start();
    final cancellation = () async {
      await finishCleanupStarted.future;
      final cancel = manager.cancel('first');
      await stopStarted.future;
      stopGate.complete();
      await cancel;
    }();

    try {
      await cancellation;
      expect(manager.downloading.first, same(next));
      expect(next.startCount, 1);

      finishCleanupGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(finishCalls, 0);
      expect(manager.downloading.single, same(next));
    } finally {
      if (!stopGate.isCompleted) stopGate.complete();
      if (!finishCleanupGate.isCompleted) finishCleanupGate.complete();
      await cancellation;
    }
  });

  test('canceling the new queue head during finish persistence starts once',
      () async {
    final oldDownloadPath = appdata.settings[22];
    appdata.settings[22] = temp.path;
    await manager.init();

    final persisted = Completer<void>();
    final first = createFavoriteItem();
    manager.isDownloading = true;
    manager.addFavoriteDownload(first);
    final logic = _TestDownloadingItem('fixture')
      ..downloadedItem = _TestDownloadedItem()
      ..downloadedItemGate = persisted;
    final completed = manager.downloading.first as FavoriteDownloading
      ..directory = 'fixture'
      ..downloadLogic = logic;
    final canceledHead = _TestDownloadingItem('canceled-head');
    final next = _TestDownloadingItem('next');
    manager.downloading
      ..add(canceledHead)
      ..add(next);

    try {
      completed.onFinish!.call();
      await Future<void>.delayed(Duration.zero);
      expect(manager.downloading.first, same(canceledHead));

      await manager.cancel(canceledHead.id);
      expect(manager.downloading.first, same(next));
      expect(next.startCount, 1);

      final finishSaveStarted = Completer<void>();
      void onSave() {
        if (!finishSaveStarted.isCompleted) finishSaveStarted.complete();
      }

      manager.addListener(onSave);
      persisted.complete();
      try {
        await finishSaveStarted.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } finally {
        manager.removeListener(onSave);
      }
      expect(next.startCount, 1);
    } finally {
      if (!persisted.isCompleted) persisted.complete();
      manager.downloading.clear();
      await manager.dispose();
      appdata.settings[22] = oldDownloadPath;
    }
  });

  test('cancel removes task from queue even when item.stop hangs indefinitely',
      () async {
    final manager = DownloadManager();
    manager.path ??= Directory.systemTemp.path;
    final hangCompleter = Completer<void>();
    final hangingItem = _FakeStuckItem(hangCompleter.future);
    final previous = List<DownloadingItem>.of(manager.downloading);
    final prevDownloading = manager.isDownloading;
    manager.downloading
      ..clear()
      ..add(hangingItem);
    manager.isDownloading = true;
    addTearDown(() {
      hangCompleter.complete();
      manager.downloading
        ..clear()
        ..addAll(previous);
      manager.isDownloading = prevDownloading;
    });

    // Must complete within timeout budget and remove item from list.
    await manager.cancel(hangingItem.id).timeout(const Duration(seconds: 12));
    expect(manager.downloading.any((e) => e.id == hangingItem.id), isFalse);
    expect(manager.isDownloading, isFalse);
    // Subsequent cancel must not hang either.
    await manager.cancel(hangingItem.id).timeout(const Duration(seconds: 5));
  });
}

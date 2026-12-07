import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/download_foreground.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/favorite_download.dart';
import 'package:pica_comic/network/nhentai_network/download.dart';
import 'package:pica_comic/tools/notification.dart';
import 'package:pica_comic/tools/translations.dart';

class _Notice {
  _Notice(this.progress, this.onTimeout);
  final DownloadForegroundProgress? progress;
  final FutureOr<void> Function()? onTimeout;
}

class _Notifications extends Notifications {
  _Notifications() : super(enabled: true);
  final notices = <_Notice>[];
  final errors = <String>[];
  Completer<void>? stopGate;

  @override
  Future<void> updateDownloadProgress(DownloadForegroundProgress? progress,
      {FutureOr<void> Function()? onTimeout}) {
    notices.add(_Notice(progress, onTimeout));
    return progress == null && stopGate != null
        ? stopGate!.future
        : Future<void>.value();
  }

  @override
  Future<void> sendNotification(String title, String content) async =>
      errors.add(title);
}

class _Task extends DownloadingItem {
  _Task(String id, {DownloadingItem? callbacks})
      : super(
            callbacks?.onFinish, callbacks?.onError, callbacks?.updateInfo, id,
            type: DownloadType.nhentai) {
    directory = id;
  }

  int starts = 0;
  int pauses = 0;
  int stops = 0;
  bool runBase = false;
  int completed = 0;
  int total = 0;
  Completer<Map<int, List<String>>>? linkGate;
  Completer<void>? coverGate;
  Completer<void>? stopGate;
  final linksRequested = Completer<void>();
  final coverRequested = Completer<void>();

  @override
  void start() {
    starts++;
    if (runBase) super.start();
  }

  @override
  Future<void> pause() async {
    pauses++;
    await super.pause();
  }

  @override
  Future<void> stop() async {
    stops++;
    await super.pause();
    await stopGate?.future;
  }

  @override
  int get downloadedPages => completed;
  @override
  int get totalPages => total > 0 ? total : super.totalPages;
  @override
  String get cover => '';
  @override
  String get title => 'fixture';
  @override
  Future<Map<int, List<String>>> getLinks() async {
    if (!linksRequested.isCompleted) linksRequested.complete();
    return await linkGate?.future ??
        {
          0: ['fixture']
        };
  }

  @override
  Future<void> downloadCover(
      {bool Function()? shouldContinue, CancelToken? cancelToken}) async {
    if (!coverRequested.isCompleted) coverRequested.complete();
    await coverGate?.future;
  }

  @override
  Stream<DownloadProgress> downloadImage(String link) => const Stream.empty();
  @override
  Map<String, dynamic> toMap() => toBaseMap();
  @override
  FutureOr<DownloadedItem> toDownloadedItem() =>
      NhentaiDownloadedComic(id, title, 0, '', []);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late DownloadManager manager;
  late Directory directory;
  late String oldPath;
  late Notifications oldNotifications;
  late _Notifications notice;

  setUp(() async {
    manager = DownloadManager();
    await manager.dispose();
    oldNotifications = notifications;
    oldPath = appdata.settings[22];
    directory =
        await Directory.systemTemp.createTemp('download-foreground-queue-');
    appdata.settings[22] = directory.path;
    await manager.init();
    notice = _Notifications();
    notifications = notice;
  });

  tearDown(() async {
    notice.stopGate?.complete();
    notice.stopGate = null;
    await manager.dispose();
    notifications = oldNotifications;
    manager.path = null;
    appdata.settings[22] = oldPath;
    await directory.delete(recursive: true);
  });

  Future<_Task> append(String id) async {
    final wasDownloading = manager.isDownloading;
    // Obtain the real queue callbacks without starting a source request.
    manager.isDownloading = true;
    manager.addFavoriteDownload(FavoriteItem(
        target: id,
        name: id,
        coverPath: '',
        author: '',
        type: FavoriteType.picacg,
        tags: const []));
    final original = manager.downloading.removeLast();
    final task = _Task(id, callbacks: original);
    manager.downloading.add(task);
    manager.isDownloading = wasDownloading;
    await manager.persistQueueForTesting();
    notice.notices.clear();
    return task;
  }

  test(
      'start publishes preparation before model start even without a page listener',
      () async {
    final task = await append('preparing');
    task.completed = 3;
    manager.start();
    expect(task.starts, 1);
    expect(notice.notices.single.progress?.completed, 3);
    expect(notice.notices.single.progress?.total, 0);
    expect(notice.notices.single.progress?.title, '下载中');
    expect(notice.notices.single.progress?.content, '1 项下载任务');
  });

  test('original model reports known links while its cover is still preparing',
      () async {
    final task = await append('links');
    task.runBase = true;
    task.linkGate = Completer();
    task.coverGate = Completer();
    manager.start();
    await task.linksRequested.future;
    expect(notice.notices.last.progress?.total, 0);
    task.linkGate!.complete({
      0: ['a', 'b']
    });
    await task.coverRequested.future;
    expect(notice.notices.last.progress?.total, 2);
    await manager.pause();
    task.coverGate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(notice.notices.last.progress, isNull);
  });

  test('pause removes progress even when no task remains', () async {
    await append('empty');
    manager.start();
    manager.downloading.clear();
    await manager.pause();
    expect(notice.notices.last.progress, isNull);
  });

  test(
      'quick pause and resume cannot let the old stop close the new notification',
      () async {
    final task = await append('resume');
    manager.start();
    final gate = Completer<void>();
    notice.stopGate = gate;
    final pausing = manager.pause();
    manager.start();
    gate.complete();
    notice.stopGate = null;
    await pausing;
    expect(task.starts, 2);
    expect(task.pauses, 1);
    expect(manager.isDownloading, isTrue);
    expect(notice.notices.last.progress, isNotNull);
  });

  test(
      'old model progress and cleanup cannot publish or close a replacement task',
      () async {
    final old = await append('old');
    final current = await append('current');
    manager.start();
    await manager.pause();
    manager.downloading.removeFirst();
    manager.start();
    final count = notice.notices.length;
    await manager.refreshDownloadNotification(owner: old);
    await old.stop();
    expect(notice.notices.length, count);
    expect(manager.downloading.first, same(current));
    expect(notice.notices.last.progress, isNotNull);
  });

  test('current timeout safely pauses the original queue', () async {
    final task = await append('timeout');
    manager.start();
    await notice.notices.last.onTimeout!();
    expect(task.pauses, 1);
    expect(manager.isDownloading, isFalse);
    expect(notice.notices.last.progress, isNull);
    expect(manager.downloading.single, same(task));
  });

  test('delayed old timeout cannot pause a user-resumed queue', () async {
    final task = await append('late-timeout');
    manager.start();
    final timeout = notice.notices.last.onTimeout!;
    await manager.pause();
    manager.start();
    await timeout();
    expect(task.pauses, 1);
    expect(task.starts, 2);
    expect(manager.isDownloading, isTrue);
  });

  test(
      'head cancellation stops notification before slow cleanup and then starts next',
      () async {
    final old = await append('cancelled');
    final next = await append('next');
    manager.start();
    old.stopGate = Completer();
    final cancelling = manager.cancel(old.id);
    await Future<void>.delayed(Duration.zero);
    expect(notice.notices.last.progress, isNull);
    expect(next.starts, 0);
    old.stopGate!.complete();
    await cancelling;
    expect(manager.downloading.single, same(next));
    expect(next.starts, 1);
    expect(notice.notices.last.progress, isNotNull);
  });

  test(
      'non-head cancellation updates task count without stopping the active notification',
      () async {
    final head = await append('head');
    final other = await append('other');
    manager.start();
    notice.notices.clear();
    await manager.cancel(other.id);
    expect(head.starts, 1);
    expect(notice.notices.every((entry) => entry.progress != null), isTrue);
    expect(notice.notices.last.progress?.content, '1 项下载任务');
  });

  test('completion persists the comic and stops the empty queue', () async {
    final task = await append('completed');
    manager.start();
    await task.onFinish!();
    expect(manager.isExists(task.id), isTrue);
    expect(manager.downloading, isEmpty);
    expect(manager.isDownloading, isFalse);
    expect(notice.notices.last.progress, isNull);
  });

  test(
      'completion moves progress to the next task without duplicating its worker',
      () async {
    final task = await append('done');
    final next = await append('remaining');
    next.total = 20;
    manager.start();
    notice.notices.clear();
    await task.onFinish!();
    expect(manager.downloading.single, same(next));
    expect(next.starts, 1);
    expect(notice.notices.every((entry) => entry.progress != null), isTrue);
    expect(notice.notices.last.progress?.total, 20);
  });

  test(
      'queue error pauses progress before sending the original ordinary notification',
      () async {
    final task = await append('error');
    manager.start();
    await task.onError!();
    expect(manager.error, isTrue);
    expect(manager.isDownloading, isFalse);
    expect(task.pauses, 1);
    expect(notice.notices.last.progress, isNull);
    expect(notice.errors, ['下载出错']);
  });

  test(
      'path migration stops progress and does not automatically resume restored tasks',
      () async {
    final task = await append('migrate');
    manager.start();
    final destination = Directory('${directory.path}/destination');
    await destination.create();
    appdata.settings[22] = destination.path;
    expect(await manager.updatePath(destination.path, transform: false), 'ok');
    expect(task.pauses, 1);
    expect(manager.isDownloading, isFalse);
    expect(notice.notices.last.progress, isNull);
    expect(notice.notices.where((entry) => entry.progress != null).length, 1);
  });

  test('dispose stops progress and invalidates pending timeout callbacks',
      () async {
    final task = await append('dispose');
    manager.start();
    final timeout = notice.notices.last.onTimeout!;
    await manager.dispose();
    final count = notice.notices.length;
    await timeout();
    expect(task.stops, 1);
    expect(manager.downloading, isEmpty);
    expect(notice.notices.last.progress, isNull);
    expect(notice.notices.length, count);
  });

  test(
      'queue progress bounds archive byte counts without changing the download counters',
      () async {
    final task = await append('large');
    task.total = 10 * 1024 * 1024 * 1024;
    task.completed = 1024 * 1024 * 1024;
    manager.start();
    final progress = notice.notices.last.progress!;
    expect(progress.total, lessThanOrEqualTo(0x7fffffff));
    expect(progress.completed / progress.total, closeTo(0.1, 0.000001));
    expect(task.total, 10 * 1024 * 1024 * 1024);
    expect(task.completed, 1024 * 1024 * 1024);
  });

  test(
      'favorite detail preparation receives initial progress before its source logic loads',
      () async {
    final logic = _Task('favorite');
    final gate = Completer<DownloadingItem>();
    final wrapper = FavoriteDownloading(
        FavoriteItem(
            target: 'favorite',
            name: 'favorite',
            coverPath: '',
            author: '',
            type: FavoriteType.picacg,
            tags: const []),
        null,
        null,
        null,
        'favorite',
        loadDownloadLogic: () => gate.future)
      ..directory = 'favorite';
    manager.downloading.add(wrapper);
    manager.start();
    await Future<void>.delayed(Duration.zero);
    expect(notice.notices.last.progress?.total, 0);
    expect(logic.starts, 0);
    await manager.pause();
    gate.complete(logic);
    await Future<void>.delayed(Duration.zero);
    expect(logic.starts, 0);
    expect(manager.downloading.first, same(wrapper));
    expect(notice.notices.last.progress, isNull);
  });
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/history_widget_updater.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/tools/atomic_file.dart';
import 'package:pica_comic/tools/history_widget_platform.dart';

class _Platform extends HistoryWidgetPlatform {
  _Platform(this.root, {super.supported = true});
  final Directory root;
  var directoryCalls = 0, refreshCalls = 0;
  var failDirectory = false, failRefresh = false;
  Future<void>? directoryWait;
  Future<void>? refreshWait;
  @override
  Future<Directory?> directory() async {
    directoryCalls++;
    await directoryWait;
    if (failDirectory) throw StateError('directory unavailable');
    return root;
  }

  @override
  Future<bool> refresh() async {
    refreshCalls++;
    await refreshWait;
    return !failRefresh;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, widgetDirectory, suiteRoot;
  late HistoryManager history;
  late HistoryManager? previousHistory;
  late List<ComicSource> previousSources;
  late String previousSync;
  late _Platform platform;
  late List<HistoryWidgetUpdater> updaters;
  late List<Object> errors;

  setUpAll(() async {
    suiteRoot = await Directory.systemTemp.createTemp('widget-updater-suite-');
    App.dataPath = suiteRoot.path;
  });
  tearDownAll(() async => suiteRoot.delete(recursive: true));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('widget-updater-');
    widgetDirectory = Directory('${root.path}/history_widget');
    previousHistory = HistoryManager.cache;
    previousSources = ComicSource.sources;
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    ComicSource.sources = [];
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    platform = _Platform(widgetDirectory);
    updaters = [];
    errors = [];
  });
  tearDown(() async {
    for (final updater in updaters) {
      await updater.close();
    }
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = previousHistory;
    ComicSource.sources = previousSources;
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  History reading(String id, {int time = 1, int type = 0}) => History(
      HistoryType(type),
      DateTime.fromMillisecondsSinceEpoch(time),
      'Title $id',
      'Subtitle',
      'https://cover.invalid/?token=private',
      1,
      2,
      id,
      {1},
      10);

  HistoryWidgetUpdater updater({
    Future<File?> Function(History)? cover,
    Future<void> Function(File, String)? writeText,
    Duration delay = const Duration(milliseconds: 10),
  }) {
    final value = HistoryWidgetUpdater(
      history: history,
      platform: platform,
      findCover: cover ?? (_) async => null,
      writeText: writeText,
      refreshDelay: delay,
      onError: (error, stack) => errors.add(error),
    );
    updaters.add(value);
    return value;
  }

  Future<HistoryWidgetSnapshot?> snapshot() =>
      HistoryWidgetStore(widgetDirectory).read();

  Future<List<String>> thumbnails() async =>
      (await widgetDirectory.list().toList())
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .where((name) => name.endsWith('.png'))
          .toList();

  Future<File> png(String name, int red) async {
    final pixels = image.Image(width: 12, height: 16);
    image.fill(pixels, color: image.ColorRgb8(red, 32, 64));
    return File('${root.path}/$name').writeAsBytes(image.encodePng(pixels));
  }

  Future<void> waitFor(bool Function() ready) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!ready()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out awaiting updater');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('startup publishes only the newest six reads and is idempotent',
      () async {
    for (var i = 0; i < 10; i++) {
      await history.addHistory(reading('read-$i', time: i));
    }
    await history.addBrowsingHistory(reading('browse-only', time: 100));
    final covers = <String>[];
    final value = updater(cover: (item) async {
      covers.add(item.target);
      return null;
    });
    final starting = value.start();
    expect(identical(starting, value.start()), isTrue);
    await starting;
    await value.start();
    expect(platform.directoryCalls, 1);
    expect(platform.refreshCalls, 1);
    expect((await snapshot())!.entries.map((e) => e.identity.target),
        ['read-9', 'read-8', 'read-7', 'read-6', 'read-5', 'read-4']);
    expect(covers.length, 6);
    expect((await snapshot())!.encode(), isNot(contains('private')));
    expect(errors, isEmpty);
  });

  test('reading save, delete and clear notify without a manual refresh',
      () async {
    final value = updater();
    await value.start();
    await history.addHistory(reading('first'));
    await waitFor(() => platform.refreshCalls == 2);
    expect((await snapshot())!.entries.single.identity.target, 'first');
    final updated = history.findSync('first')!..page = 8;
    await history.saveReadHistory(updated, false);
    await waitFor(() => platform.refreshCalls == 3);
    expect((await snapshot())!.entries.single.page, 8);
    await history.remove('first');
    await waitFor(() => platform.refreshCalls == 4);
    expect((await snapshot())!.entries, isEmpty);
    await history.addHistory(reading('second'));
    await waitFor(() => platform.refreshCalls == 5);
    await history.clearHistory();
    await waitFor(() => platform.refreshCalls == 6);
    expect((await snapshot())!.entries, isEmpty);
    expect(errors, isEmpty);
  });

  test('browsing changes never trigger or enter the reading projection',
      () async {
    final value = updater();
    await value.start();
    await history.addBrowsingHistory(reading('browse-only'));
    await history.removeBrowsingHistory(reading('browse-only'));
    await history.clearBrowsingHistory();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(platform.refreshCalls, 1);
    expect((await snapshot())!.entries, isEmpty);
  });

  test('real SQLite restore waits for maintenance and publishes final data',
      () async {
    await history.addHistory(reading('restored'));
    final backup = '${root.path}/backup.db';
    await history.snapshotTo(backup);
    await history.clearHistory();
    final value = updater(delay: const Duration(hours: 1));
    await value.start();
    final entered = Completer<void>(), release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      final resume = HistoryManager.deferReadingNotifications();
      try {
        await history.mergeFrom(backup, visits: false, imageFavorites: false);
        entered.complete();
        await release.future;
      } finally {
        resume();
      }
    });
    await entered.future;
    final refreshing = value.refreshNow();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(platform.refreshCalls, 1);
    expect((await snapshot())!.entries, isEmpty);
    release.complete();
    await maintenance;
    await refreshing;
    await value.refreshNow();
    expect((await snapshot())!.entries.single.identity.target, 'restored');
    expect(errors, isEmpty);
  });

  test('clear invalidates slow covers and removes abandoned thumbnails',
      () async {
    final oldCover = await png('old.png', 255);
    final newCover = await png('new.png', 80);
    await history.addHistory(reading('slow', time: 1));
    await history.addHistory(reading('fast', time: 2));
    var slow = false;
    final entered = Completer<void>(), release = Completer<void>();
    final value = updater(
        delay: const Duration(hours: 1),
        cover: (item) async {
          if (slow && item.target == 'slow') {
            entered.complete();
            await release.future;
          }
          return slow ? newCover : oldCover;
        });
    await value.start();
    final oldName = (await snapshot())!.entries.first.thumbnail!;
    slow = true;
    final stale = value.refreshNow();
    await entered.future;
    expect((await thumbnails()).length, 2);
    await history.clearHistory();
    final cleared = value.refreshNow();
    expect(await File('${widgetDirectory.path}/$oldName').exists(), isTrue);
    release.complete();
    await stale;
    await cleared;
    expect((await snapshot())!.entries, isEmpty);
    expect(await thumbnails(), isEmpty);
    expect(await oldCover.exists(), isTrue);
    expect(await newCover.exists(), isTrue);
    expect(errors, isEmpty);
  });

  test('failed snapshot writes preserve previous PNG and remove only new PNG',
      () async {
    var cover = await png('old.png', 255);
    await history.addHistory(reading('read'));
    var failWrite = false;
    final value = updater(
        cover: (_) async => cover,
        writeText: (file, text) async {
          if (failWrite) throw const FileSystemException('disk unavailable');
          await writeTextFileAtomically(file, text);
        });
    await value.start();
    final old = (await snapshot())!.encode();
    final oldName = (await snapshot())!.entries.single.thumbnail!;
    cover = await png('new.png', 80);
    failWrite = true;
    await value.refreshNow();
    expect((await snapshot())!.encode(), old);
    expect(await thumbnails(), [oldName]);
    expect(platform.refreshCalls, 1);
    expect(errors.single, isA<FileSystemException>());
    failWrite = false;
    await value.refreshNow();
    final newName = (await snapshot())!.entries.single.thumbnail!;
    expect(newName, isNot(oldName));
    expect(await thumbnails(), [newName]);
    expect(platform.refreshCalls, 2);
    expect(await File('${root.path}/old.png').exists(), isTrue);
  });

  test('corrupt derived snapshot is rebuilt without deleting unrelated files',
      () async {
    await widgetDirectory.create();
    await File('${widgetDirectory.path}/snapshot.json').writeAsString('bad');
    final abandoned = File('${widgetDirectory.path}/${'a' * 64}.png');
    await abandoned.writeAsBytes([1, 2, 3]);
    final unrelated = File('${widgetDirectory.path}/keep.txt');
    await unrelated.writeAsString('keep');
    final value = updater();
    await value.start();
    expect((await snapshot())!.entries, isEmpty);
    expect(await abandoned.exists(), isFalse);
    expect(await unrelated.readAsString(), 'keep');
    expect(errors.single, isA<FormatException>());
  });

  test('an invalid cover publishes a placeholder and leaves original intact',
      () async {
    final cover = await File('${root.path}/bad.png').writeAsBytes([1, 2, 3]);
    await history.addHistory(reading('read'));
    final value = updater(cover: (_) async => cover);
    await value.start();
    expect((await snapshot())!.entries.single.thumbnail, isNull);
    expect(await thumbnails(), isEmpty);
    expect(await cover.readAsBytes(), [1, 2, 3]);
    expect(errors.length, 1);
    expect(platform.refreshCalls, 1);
  });

  test('native publication failure retains data and retries on next refresh',
      () async {
    final cover = await png('original.png', 255);
    final original = reading('read');
    await history.addHistory(original);
    final before = history.findSync('read')!.toMap();
    platform.failRefresh = true;
    final value = updater(cover: (_) async => cover);
    await value.start();
    final name = (await snapshot())!.entries.single.thumbnail!;
    expect(await thumbnails(), [name]);
    expect(history.findSync('read')!.toMap(), before);
    expect(errors.single, isA<StateError>());
    platform.failRefresh = false;
    await value.refreshNow();
    expect(platform.refreshCalls, 2);
    expect((await snapshot())!.entries.single.thumbnail, name);
    expect(history.findSync('read')!.toMap(), before);
  });

  test('directory failure allows startup retry and no listener is duplicated',
      () async {
    platform.failDirectory = true;
    final value = updater();
    await value.start();
    expect(await widgetDirectory.exists(), isFalse);
    expect(errors.single, isA<StateError>());
    platform.failDirectory = false;
    await value.start();
    await history.addHistory(reading('read'));
    await waitFor(() => platform.refreshCalls == 2);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(platform.directoryCalls, 2);
    expect(platform.refreshCalls, 2);
  });

  test('close during startup waits and never installs a late listener',
      () async {
    final release = Completer<void>();
    platform.directoryWait = release.future;
    final value = updater();
    final starting = value.start();
    await waitFor(() => platform.directoryCalls == 1);
    var closed = false;
    final closing = value.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    release.complete();
    await starting;
    await closing;
    await history.addHistory(reading('read'));
    value.requestRefresh();
    await value.refreshNow();
    await value.start();
    expect(platform.directoryCalls, 1);
    expect(platform.refreshCalls, 0);
    expect(await widgetDirectory.exists(), isFalse);
  });

  test('close waits for native publication and removes history subscription',
      () async {
    final release = Completer<void>();
    platform.refreshWait = release.future;
    final value = updater();
    final starting = value.start();
    await waitFor(() => platform.refreshCalls == 1);
    var closed = false;
    final closing = value.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    release.complete();
    await starting;
    await closing;
    await history.addHistory(reading('read'));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(platform.refreshCalls, 1);
    expect((await snapshot())!.entries, isEmpty);
  });

  test('one thousand changes stay bounded behind a single slow cover',
      () async {
    await history.addHistory(reading('read'));
    final entered = Completer<void>(), release = Completer<void>();
    var covers = 0;
    final value = updater(cover: (_) async {
      if (++covers == 1) {
        entered.complete();
        await release.future;
      }
      return null;
    });
    final starting = value.start();
    await entered.future;
    for (var i = 0; i < 1000; i++) {
      value.requestRefresh();
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(covers, 1);
    expect(platform.refreshCalls, 0);
    release.complete();
    await starting;
    await waitFor(() => platform.refreshCalls == 1);
    expect(covers, 2);
    expect((await snapshot())!.entries.single.identity.target, 'read');
    expect(errors, isEmpty);
  });

  test('closed history is a failure that cannot replace a valid snapshot',
      () async {
    await history.addHistory(reading('read'));
    final value = updater(delay: const Duration(hours: 1));
    await value.start();
    final previous = (await snapshot())!.encode();
    history.close();
    await value.refreshNow();
    expect((await snapshot())!.encode(), previous);
    expect(errors.single, isA<StateError>());
    expect(platform.refreshCalls, 1);
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    await value.refreshNow();
    expect((await snapshot())!.entries.single.identity.target, 'read');
    expect(platform.refreshCalls, 2);
  });

  test('unsupported platforms perform no IO or history subscription', () async {
    platform = _Platform(widgetDirectory, supported: false);
    final value = updater(cover: (_) async => throw StateError('must not run'));
    await value.start();
    value.requestRefresh();
    await value.refreshNow();
    await history.addHistory(reading('read'));
    expect(platform.directoryCalls, 0);
    expect(platform.refreshCalls, 0);
    expect(await widgetDirectory.exists(), isFalse);
    expect(errors, isEmpty);
  });

  test('close lets a started write finish and skips native publication',
      () async {
    final cover = await png('original.png', 255);
    await history.addHistory(reading('read'));
    final entered = Completer<void>(), release = Completer<void>();
    final value = updater(
        cover: (_) async => cover,
        writeText: (file, text) async {
          entered.complete();
          await release.future;
          await writeTextFileAtomically(file, text);
        });
    final starting = value.start();
    await entered.future;
    var closed = false;
    final closing = value.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    release.complete();
    await starting;
    await closing;
    final name = (await snapshot())!.entries.single.thumbnail!;
    expect(await thumbnails(), [name]);
    expect(platform.refreshCalls, 0);
    expect(await cover.exists(), isTrue);
    expect(errors, isEmpty);
  });

  test('real platform adapter receives only an already committed snapshot',
      () async {
    const channel = MethodChannel('test/history_widget_updater');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      if (call.method == 'directory') return widgetDirectory.path;
      if (call.method == 'refresh') {
        final committed = (await snapshot())!;
        expect(committed.entries.single.identity.target, 'read');
        final thumbnail = committed.entries.single.thumbnail!;
        expect(
            await File('${widgetDirectory.path}/$thumbnail').exists(), isTrue);
        return true;
      }
      throw StateError('unexpected method');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final cover = await png('original.png', 255);
    await history.addHistory(reading('read'));
    final value = HistoryWidgetUpdater(
        history: history,
        platform: HistoryWidgetPlatform(channel: channel, supported: true),
        findCover: (_) async => cover,
        onError: (error, stack) => errors.add(error));
    updaters.add(value);
    await value.start();
    expect(methods, ['directory', 'refresh']);
    expect(errors, isEmpty);
  });

  test('default error logging excludes cover credentials and filesystem paths',
      () async {
    await history.addHistory(reading('read'));
    final start = LogManager.logs.length;
    final value = HistoryWidgetUpdater(
        history: history,
        platform: platform,
        findCover: (_) async => throw FileSystemException(
            'Cookie=private; https://cover.invalid/?token=private', root.path));
    updaters.add(value);
    await value.start();
    final records = LogManager.logs
        .skip(start)
        .where((entry) => entry.title == 'History widget')
        .toList();
    expect(records.single.content, 'Refresh failed: FileSystemException');
    expect((await snapshot())!.entries.single.thumbnail, isNull);
  });
}

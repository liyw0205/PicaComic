import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/chapter_download_panel.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/tools/translations.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory root, temp;
  late _Store store;
  late DownloadManager manager;
  late ChapterReadScope scope;
  final submitted = <List<int>>[];
  var downloaded = <int>[],
      current = true,
      loads = 0,
      fail = false,
      accepted = true,
      virtualTime = false;
  Completer<List<int>>? gate;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('chapter-download-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    appdata = Appdata();
    appdata.settings[22] = '${temp.path}/download';
    manager = DownloadManager();
    await manager.dispose();
    await manager.init();
    manager.isDownloading = true;
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false);
    scope = ChapterReadScope.stable(
        (source: 'jm', id: 'book'), ['one', 'two', 'three']);
    submitted.clear();
    downloaded = [];
    current = true;
    loads = 0;
    fail = false;
    accepted = true;
    virtualTime = false;
    gate = null;
  });
  tearDown(() async {
    gate?.complete([]);
    gate = null;
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    await manager.dispose();
    manager.path = null;
    await temp.delete(recursive: true);
  });

  Future<void> flush(WidgetTester tester) async {
    if (virtualTime) {
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)));
        await tester.pump();
      }
    } else {
      await tester.runAsync(() async {
        for (var i = 0; i < 6; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  Future<void> releaseMaintenance(WidgetTester tester) async {
    // Leave the shared queue in the real zone for asynchronous suite teardown.
    late Future<void> idle;
    await tester.runAsync(() async {
      idle = DataMaintenance.run<void>(() {});
    });
    await tester.pump();
    await tester.runAsync(() => idle);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    if (virtualTime) {
      await tester.tap(finder);
    } else {
      await tester.runAsync(() => tester.tap(finder));
    }
    await flush(tester);
  }

  Future<void> open(WidgetTester tester,
      {bool trusted = true, double textScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!),
      home: Scaffold(
          body: Builder(
              builder: (context) => IconButton(
                    tooltip: 'Download',
                    icon: const Icon(Icons.download),
                    onPressed: () => unawaited(showChapterDownloadPanel(
                        context,
                        ChapterDownloadPanel(
                          chapters: const ['One', 'Two', 'Three'],
                          scope: trusted ? scope : null,
                          downloadId: 'jmbook',
                          isCurrent: () => current,
                          loadDownloaded: () async {
                            loads++;
                            if (fail) {
                              throw StateError('fixture-private-details');
                            }
                            return gate != null
                                ? await gate!.future
                                : List.of(downloaded);
                          },
                          enqueue: (indexes) {
                            if (!accepted) return false;
                            submitted.add(List.of(indexes));
                            indexes.clear();
                            return true;
                          },
                        ))),
                  ))),
    ));
    await tap(tester, find.byTooltip('Download'));
  }

  testWidgets(
      'unread only changes draft then enqueues trusted remaining chapters',
      (tester) async {
    downloaded = [1];
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [0], read: true));
    await open(tester);
    await tap(tester, find.byTooltip('选择未读'));
    expect(submitted, isEmpty);
    expect(find.byIcon(Icons.done), findsOneWidget);
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [2]
    ]);
    expect(loads, 2);
    expect(find.byType(ChapterDownloadPanel), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'explicit unread is included and manual selection can download read chapters',
      (tester) async {
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [0], read: true));
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [1], read: false));
    await open(tester);
    await tap(tester, find.byTooltip('选择未读'));
    await tap(tester, find.text('One'));
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [0, 1, 2]
    ]);
    expect(store.chapterReadOverrides(scope), {0: true, 1: false});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('submission rechecks read and downloaded state after waiting',
      (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('选择未读'));
    gate = Completer<List<int>>();
    await tap(tester, find.text('下载选择'));
    expect(submitted, isEmpty);
    store.close();
    await tester.runAsync(() => store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false));
    gate!.complete([1]);
    gate = null;
    await flush(tester);
    expect(submitted, isEmpty);
    expect(find.byType(ChapterDownloadPanel), findsOneWidget);
    expect(find.text('章节或存储状态已变化，请重新打开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('newly downloaded chapters are excluded at submission',
      (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('全选'));
    downloaded = [0, 2];
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [1]
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'read state notification trims unread drafts but not manual drafts',
      (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('选择未读'));
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [1], read: true));
    await flush(tester);
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    await tap(tester, find.text('Two'));
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [2], read: true));
    await flush(tester);
    expect(find.byIcon(Icons.done), findsNWidgets(3));
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [0, 1, 2]
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'failed state read keeps selection for retry without exposing details',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Two'));
    fail = true;
    await tap(tester, find.text('下载选择'));
    expect(submitted, isEmpty);
    expect(find.byIcon(Icons.done), findsOneWidget);
    expect(find.textContaining('fixture-private-details'), findsNothing);
    fail = false;
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [1]
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('missing scope hides unread without blocking manual download',
      (tester) async {
    await open(tester, trusted: false);
    expect(find.byTooltip('选择未读'), findsNothing);
    await tap(tester, find.text('下载全部'));
    expect(submitted, [
      [0, 1, 2]
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('initially unavailable read storage preserves manual download',
      (tester) async {
    store.close();
    await open(tester);
    expect(find.byTooltip('选择未读'), findsNothing);
    await tap(tester, find.text('下载全部'));
    expect(submitted, [
      [0, 1, 2]
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('changed source or directory rejects an open draft',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Two'));
    current = false;
    await tap(tester, find.text('下载选择'));
    expect(submitted, isEmpty);
    expect(find.byIcon(Icons.done), findsOneWidget);
    expect(find.text('章节或存储状态已变化，请重新打开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'busy submission rejects duplicates and closes only its own route',
      (tester) async {
    await open(tester);
    gate = Completer<List<int>>();
    final callback = tester
        .widget<FilledButton>(find.ancestor(
            of: find.text('下载全部'), matching: find.byType(FilledButton)))
        .onPressed!;
    await tester.runAsync(() async => callback());
    await flush(tester);
    await tester.runAsync(() async => callback());
    await flush(tester);
    expect(loads, 2);
    final context = tester.element(find.byType(ChapterDownloadPanel));
    unawaited(showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('New route'))));
    await flush(tester);
    gate!.complete([]);
    gate = null;
    await flush(tester);
    expect(submitted, [
      [0, 1, 2]
    ]);
    expect(find.text('New route'), findsOneWidget);
    expect(find.byType(ChapterDownloadPanel), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('removed route cannot enqueue a late submission', (tester) async {
    await open(tester);
    gate = Completer<List<int>>();
    await tap(tester, find.text('下载全部'));
    final context = tester.element(find.byType(ChapterDownloadPanel));
    Navigator.of(context).removeRoute(ModalRoute.of(context)!);
    await flush(tester);
    gate!.complete([]);
    gate = null;
    await flush(tester);
    expect(submitted, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'already downloaded selection does not enqueue or close the panel',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Two'));
    downloaded = [1];
    await tap(tester, find.text('下载选择'));
    expect(submitted, isEmpty);
    expect(find.byType(ChapterDownloadPanel), findsOneWidget);
    expect(find.byIcon(Icons.done), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('initial read failure can be retried without enqueueing',
      (tester) async {
    fail = true;
    await open(tester);
    expect(find.text('无法读取下载状态，请重试'), findsOneWidget);
    expect(find.byTooltip('选择未读'), findsNothing);
    fail = false;
    downloaded = [1];
    await tap(tester, find.byTooltip('重新读取'));
    expect(find.byTooltip('选择未读'), findsOneWidget);
    expect(find.byIcon(Icons.download_done), findsOneWidget);
    expect(find.text('无法读取下载状态，请重试'), findsNothing);
    expect(submitted, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('enqueue rejection keeps the draft and allows a later retry',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Two'));
    accepted = false;
    await tap(tester, find.text('下载选择'));
    expect(submitted, isEmpty);
    expect(find.byIcon(Icons.done), findsOneWidget);
    expect(find.text('下载中'), findsOneWidget);
    expect(find.byType(ChapterDownloadPanel), findsOneWidget);
    accepted = true;
    await tap(tester, find.text('下载选择'));
    expect(submitted, [
      [1]
    ]);
    expect(find.byType(ChapterDownloadPanel), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final changed in ['directory', 'owner', 'path', 'closed', 'queue']) {
    testWidgets('maintenance wait rechecks $changed before any read or enqueue',
        (tester) async {
      await open(tester);
      late Completer<void> release;
      await tester.runAsync(() async {
        release = Completer<void>();
        final ready = Completer<void>();
        unawaited(DataMaintenance.run(() async {
          ready.complete();
          await release.future;
        }));
        await ready.future;
      });
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await tap(tester, find.text('下载全部'));
      expect(loads, 1);
      if (changed == 'directory') current = false;
      if (changed == 'owner') {
        store.close();
        await tester.runAsync(() => store.init(
            databasePath: '${temp.path}/favorites', importLegacy: false));
      }
      final originalPath = manager.path;
      if (changed == 'path') manager.path = '${temp.path}/other';
      if (changed == 'closed') await tester.pumpWidget(const SizedBox());
      if (changed == 'queue') {
        await tester.runAsync(() async {
          expect(
              manager.addJmDownload(
                  JmComicInfo('Book', 'book', [], '', 0, 0, {1: 'one'}, [], [],
                      [], [], false, false, 0, ['One']),
                  [0]),
              isTrue);
        });
      }
      release.complete();
      await flush(tester);
      expect(submitted, isEmpty);
      expect(loads, 1);
      expect(tester.takeException(), isNull);
      manager.path = originalPath;
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('path changed during read cannot enqueue stale indexes',
      (tester) async {
    await open(tester);
    gate = Completer<List<int>>();
    await tap(tester, find.text('下载全部'));
    final originalPath = manager.path;
    manager.path = '${temp.path}/other';
    gate!.complete([]);
    gate = null;
    await flush(tester);
    expect(submitted, isEmpty);
    expect(find.text('章节或存储状态已变化，请重新打开'), findsOneWidget);
    manager.path = originalPath;
    await tester.pumpWidget(const SizedBox());
  });

  for (final initial in [true, false]) {
    testWidgets(
        '${initial ? 'initial' : 'submit'} timeout ignores late results and permits retry',
        (tester) async {
      virtualTime = true;
      if (initial) gate = Completer<List<int>>();
      await open(tester);
      if (!initial) {
        await tap(tester, find.text('Two'));
        gate = Completer<List<int>>();
        await tap(tester, find.text('下载选择'));
      }
      final lateResult = gate!;
      await tester.pump(const Duration(seconds: 9));
      expect(find.text('无法读取下载状态，请重试'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await flush(tester);
      expect(find.text('无法读取下载状态，请重试'), findsOneWidget);
      expect(submitted, isEmpty);
      gate = null;
      if (initial) {
        await tap(tester, find.byTooltip('重新读取'));
        lateResult.complete([1]);
        await flush(tester);
        expect(find.byIcon(Icons.download_done), findsNothing);
        expect(submitted, isEmpty);
      } else {
        expect(find.byIcon(Icons.done), findsOneWidget);
        lateResult.complete([]);
        await flush(tester);
        expect(submitted, isEmpty);
        await tap(tester, find.text('下载选择'));
        expect(submitted, [
          [1]
        ]);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      await releaseMaintenance(tester);
    });
  }

  testWidgets('layout sidebar controls respect the top safe area',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    await open(tester, textScale: 2);
    expect(tester.getRect(find.byTooltip('关闭')).top, greaterThanOrEqualTo(24));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final rotate in [false, true]) {
    testWidgets(
        'layout short sheets rotate=$rotate retain full large actions after an error',
        (tester) async {
      tester.view.physicalSize =
          rotate ? const Size(320, 568) : const Size(568, 320);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      await open(tester, textScale: 2);
      if (rotate) {
        tester.view.physicalSize = const Size(568, 320);
        await flush(tester);
      }
      final scrollable = find.descendant(
          of: find.byType(ChapterDownloadPanel),
          matching: find.byType(Scrollable));
      final action = find.ancestor(
          of: find.text('下载选择'), matching: find.byType(FilledButton));
      await tester.scrollUntilVisible(find.byTooltip('全选'), 60,
          scrollable: scrollable);
      await tap(tester, find.byTooltip('全选'));
      await tester.scrollUntilVisible(action, 60, scrollable: scrollable);
      fail = true;
      await tap(tester, find.text('下载选择'));
      expect(find.text('无法读取下载状态，请重试'), findsOneWidget);
      await tester.scrollUntilVisible(action, 60, scrollable: scrollable);
      await tester.pumpAndSettle();
      final panel = tester.getRect(find.byType(ChapterDownloadPanel));
      final button = tester.getRect(action);
      expect(button.top, greaterThanOrEqualTo(panel.top));
      expect(button.bottom, lessThanOrEqualTo(panel.bottom));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

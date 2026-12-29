import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/app_update_tasks_section.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/app_update_downloads.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/pages/update_dialog.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _FakeDownloader extends ReleaseDownloader {
  _FakeDownloader(super.client, super.directory, this.handler);
  final Future<VerifiedUpdate> Function(AppRelease release, String abi,
      CancelToken token, void Function(int, int) progress) handler;

  @override
  Future<VerifiedUpdate> download(AppRelease release, String abi,
          CancelToken token, void Function(int, int) progress) =>
      handler(release, abi, token, progress);
}

void main() {
  setUpAll(() => AppTranslation.translations = {});
  testWidgets(
      'long release notes scroll on a small screen and dialog can close',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var disabled = false;
    final release = AppRelease.fromJson({
      'tag_name': 'v4.3.97',
      'body':
          '## **改进**\n\n- [x] [说明](https://example.org)\n\n${List.generate(40, (i) => '更新记录 $i').join('\n')}'
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showReleaseUpdate(context, release,
                        onBackup: () {}, disableCheck: () => disabled = true),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('改进', findRichText: true), findsOneWidget);
    expect(find.textContaining('说明', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭更新检查'));
    await tester.pumpAndSettle();
    expect(disabled, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('history notes survive repeated expansion and list recycling',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final releases = [
      for (var i = 135; i >= 116; i--)
        AppRelease.fromJson({
          'tag_name': 'v4.3.$i',
          'body': '## Changes since v4.3.${i - 1}:\n- **更新记录 $i**',
        }),
    ];
    var loads = 0;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: ReleaseHistoryPage(loadPage: (page) async {
        expect(page, 1);
        loads++;
        return (releases: releases, more: false);
      }),
    ));
    await tester.pumpAndSettle();

    for (final tag in ['v4.3.135', 'v4.3.134']) {
      for (var attempt = 0; attempt < 3; attempt++) {
        await tester.tap(find.text(tag));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
            find
                .text('更新记录 ${tag.split('.').last}', findRichText: true)
                .hitTestable(),
            findsOneWidget);
        await tester.tap(find.text(tag));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text(tag));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    final list = find.byType(ListView);
    final listPosition = tester
        .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first)
        .position;
    listPosition.jumpTo(listPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('v4.3.135'), findsNothing);
    listPosition.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('更新记录 135', findRichText: true).hitTestable(),
        findsOneWidget);
    expect(find.text('更新记录 134', findRichText: true).hitTestable(),
        findsOneWidget);
    expect(loads, 1);
  });

  test(
      'AppUpdateDownloadCenter tracks progress, survives caller dismissal and reports real errors',
      () async {
    final root = await Directory.systemTemp.createTemp('update-center-test-');
    addTearDown(() => root.delete(recursive: true));
    App.cachePath = root.path;
    App.dataPath = root.path;
    final center = AppUpdateDownloadCenter.instance;
    center.downloaderFactory = (client) =>
        _FakeDownloader(client, root, (release, abi, token, progress) async {
          if (release.version == '9.9.9') {
            throw DioException(
                requestOptions:
                    RequestOptions(path: 'https://example.org/a.apk'),
                type: DioExceptionType.connectionTimeout);
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
          progress(50, 100);
          await Future<void>.delayed(const Duration(milliseconds: 150));
          final dir = Directory('${root.path}/release-updates/download-test')
            ..createSync(recursive: true);
          final f = File('${dir.path}/update.apk')..writeAsStringSync('fake');
          return VerifiedUpdate(f, 'A' * 64);
        });

    final release = AppRelease.fromJson({
      'tag_name': 'v9.9.8',
      'assets': [
        {
          'name': 'PicaComic-9.9.8-arm64-v8a.apk',
          'size': 100,
          'browser_download_url':
              'https://github.com/liyw0205/PicaComic/releases/download/v9.9.8/PicaComic-9.9.8-arm64-v8a.apk'
        }
      ]
    });
    final future = center.start(release, 'arm64-v8a');
    expect(center.visibleTasks.single.running, isTrue);
    await future;
    expect(center.visibleTasks.single.verified, isNotNull);
    expect(center.visibleTasks.single.error, isNull);

    final bad = AppRelease.fromJson({
      'tag_name': 'v9.9.9',
      'assets': [
        {
          'name': 'PicaComic-9.9.9-arm64-v8a.apk',
          'size': 100,
          'browser_download_url':
              'https://github.com/liyw0205/PicaComic/releases/download/v9.9.9/PicaComic-9.9.9-arm64-v8a.apk'
        }
      ]
    });
    await center.start(bad, 'arm64-v8a');
    expect(center.find(bad, 'arm64-v8a')!.error, contains('下载超时'));
    expect(center.visibleTasks.length, 2);
    center.downloaderFactory = null;
  });

  testWidgets(
      'download manager pages expose queue entry and update APK section',
      (tester) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('dl-section-test-');
      addTearDown(() => root.delete(recursive: true));
      final release = AppRelease.fromJson({
        'tag_name': 'v8.8.8',
        'assets': [
          {
            'name': 'PicaComic-8.8.8-arm64-v8a.apk',
            'size': 100,
            'browser_download_url':
                'https://github.com/liyw0205/PicaComic/releases/download/v8.8.8/PicaComic-8.8.8-arm64-v8a.apk'
          }
        ]
      });
      final center = AppUpdateDownloadCenter.instance;
      center.tasks.clear();
      final task = AppUpdateTask(release: release, abi: 'arm64-v8a')
        ..verified = VerifiedUpdate(
            File('${root.path}/update.apk')..writeAsStringSync('apk'),
            'A' * 64);
      center.tasks[task.id] = task;
      addTearDown(() {
        center.tasks.clear();
      });

      await tester.pumpWidget(const MaterialApp(home: DownloadingPage()));
      await tester.pump();
      expect(
          find.byKey(const ValueKey('download-queue-entry')), findsOneWidget);
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: AppUpdateTasksSection())));
      await tester.pump();
      expect(find.text('应用安装包'), findsOneWidget);
      expect(find.textContaining('PicaComic 8.8.8'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '安装'), findsOneWidget);
    });
  });

  testWidgets('release history items provide in-app download entry',
      (tester) async {
    final release = AppRelease.fromJson({
      'tag_name': 'v4.3.99',
      'body': 'notes',
      'assets': [
        {
          'name': 'PicaComic-4.3.99-arm64-v8a.apk',
          'size': 100,
          'browser_download_url':
              'https://github.com/liyw0205/PicaComic/releases/download/v4.3.99/PicaComic-4.3.99-arm64-v8a.apk'
        }
      ]
    });
    await tester.pumpWidget(MaterialApp(
      home: ReleaseHistoryPage(
          loadPage: (_) async => (releases: [release], more: false)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('v4.3.99'));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('release-download-v4.3.99'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('有可用更新 4.3.99'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

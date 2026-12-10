import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app_files.dart';
import 'package:pica_comic/foundation/app_files_browser.dart';
import 'package:pica_comic/pages/settings/app_files_page.dart';
import 'package:pica_comic/tools/translations.dart';

import 'app_files_browser_test.dart' show DelayedSession;

class _SettingsLastSession extends AppFilesSession {
  _SettingsLastSession(super.location, {super.query});

  @override
  Future<AppFilesPage> nextPage() async {
    final page = await super.nextPage();
    return AppFilesPage(
        entries: [
          ...page.entries.where((entry) => entry.name != 'settings'),
          ...page.entries.where((entry) => entry.name == 'settings'),
        ],
        scannedEntries: page.scannedEntries,
        totalScannedEntries: page.totalScannedEntries,
        hasMore: page.hasMore);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory fixture, data, cache;
  late List<AppFileRoot> roots;
  late String previousLocale;

  setUpAll(() async {
    if (Platform.environment['PICA_APP_FILES_SCREENSHOTS'] == '1') {
      for (final pair in [
        ['ScreenshotText', 'PICA_APP_FILES_TEXT_FONT'],
        ['MaterialIcons', 'PICA_APP_FILES_ICON_FONT'],
      ]) {
        final loader = FontLoader(pair.first);
        loader.addFont(File(Platform.environment[pair.last]!)
            .readAsBytes()
            .then(ByteData.sublistView));
        await loader.load();
      }
    }
    final translations =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = {
      for (final entry in translations.entries)
        entry.key as String: Map<String, String>.from(entry.value as Map),
    };
  });
  setUp(() async {
    previousLocale = appdata.settings[50];
    appdata.settings[50] = 'cn';
    fixture = await Directory.systemTemp.createTemp('pica-files-page-');
    data = await Directory('${fixture.path}/data').create();
    cache = await Directory('${fixture.path}/cache').create();
    roots = [
      AppFileRoot(AppFileArea.data, data.path),
      AppFileRoot(AppFileArea.cache, cache.path)
    ];
    await File('${data.path}/settings').writeAsString('synthetic');
    await Directory('${data.path}/folder').create();
    await File('${data.path}/folder/nested').writeAsBytes([1]);
    await File('${cache.path}/cached').writeAsBytes([1, 2, 3]);
  });
  tearDown(() async {
    appdata.settings[50] = previousLocale;
    await fixture.delete(recursive: true);
  });

  Future<void> settleIo(WidgetTester tester, AppFilesBrowser browser) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 500 && (browser.loading || browser.measuring); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(browser.loading, isFalse);
    expect(browser.measuring, isFalse);
    await tester.pumpAndSettle();
  }

  Future<void> mount(WidgetTester tester, AppFilesBrowser browser,
      {void Function(AppFileOwner)? onManage,
      double scale = 1,
      GlobalKey? capture}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
          splashFactory: NoSplash.splashFactory,
          fontFamily: Platform.environment['PICA_APP_FILES_SCREENSHOTS'] == '1'
              ? 'ScreenshotText'
              : null),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: RepaintBoundary(
          key: capture,
          child: AppFilesManagerPage(
              roots: roots, browser: browser, onManage: onManage)),
    ));
    await settleIo(tester, browser);
  }

  testWidgets('real directory navigation, search, metadata and owner command',
      (tester) async {
    final browser = AppFilesBrowser();
    AppFileOwner? managed;
    await mount(tester, browser, onManage: (value) => managed = value);
    expect(find.text('settings'), findsOneWidget);
    await tester.tap(find.text('folder'));
    await settleIo(tester, browser);
    expect(find.text('nested'), findsOneWidget);
    await tester.tap(find.byTooltip('上级目录'));
    await settleIo(tester, browser);
    await tester.enterText(find.byType(TextField), 'SETTING');
    await tester.pump(const Duration(milliseconds: 260));
    await settleIo(tester, browser);
    expect(find.text('folder'), findsNothing);
    await tester.tap(find.text('settings'));
    await tester.pumpAndSettle();
    expect(find.textContaining('synthetic'), findsNothing);
    expect(find.text('打开应用设置'), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.widgetWithText(TextButton, '复制路径'));
    await tester.pumpAndSettle();
    expect(copied, '${data.path}/settings');
    await tester.tap(find.text('打开应用设置'));
    await tester.pumpAndSettle();
    expect(managed, AppFileOwner.settings);
    expect(browser.paused, isTrue);
    expect(
        await tester
            .runAsync(() => File('${data.path}/settings').readAsString()),
        'synthetic');
  });

  testWidgets('root selection, demand-only stats, pause and resume',
      (tester) async {
    final browser = AppFilesBrowser();
    await mount(tester, browser);
    expect(browser.usage, isNull);
    await tester.tap(find.byType(DropdownButtonFormField<AppFileArea>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('缓存').last);
    await settleIo(tester, browser);
    expect(find.text('cached'), findsOneWidget);
    expect(find.text('settings'), findsNothing);
    await tester.tap(find.byTooltip('统计当前目录'));
    await settleIo(tester, browser);
    expect(browser.usage!.bytes, 3);
    await tester.tap(find.byTooltip('暂停读取'));
    await tester.pump();
    expect(find.text('cached'), findsOneWidget);
    await tester.tap(find.byTooltip('继续读取'));
    await settleIo(tester, browser);
    expect(browser.paused, isFalse);
    expect(browser.usage, isNull);
  });

  testWidgets('page arrows return to the retained page without rereading files',
      (tester) async {
    final browser = AppFilesBrowser(
        sessionFactory: (location, query) =>
            AppFilesSession(location, query: query, pageSize: 1));
    await mount(tester, browser);
    final first = browser.page;
    await tester.tap(find.byTooltip('下一页'));
    await settleIo(tester, browser);
    expect(browser.pageNumber, 2);
    await tester.tap(find.byTooltip('上一页'));
    await tester.pumpAndSettle();
    expect(browser.page, same(first));
    expect(browser.pageNumber, 1);
  });

  testWidgets('disposing the page discards late results without exceptions',
      (tester) async {
    final pending = Completer<AppFilesPage>();
    late DelayedSession session;
    final browser = AppFilesBrowser(
        sessionFactory: (location, _) =>
            session = DelayedSession(location, pending.future));
    await tester.pumpWidget(
        MaterialApp(home: AppFilesManagerPage(roots: roots, browser: browser)));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pending.complete(AppFilesPage(
        entries: [],
        scannedEntries: 0,
        totalScannedEntries: 0,
        hasMore: false));
    await tester.pumpAndSettle();
    expect(session.stopped, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow English statistics stay bounded and expose full details',
      (tester) async {
    appdata.settings[50] = 'en';
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final browser = AppFilesBrowser();
    await mount(tester, browser, scale: 2);
    await tester.tap(find.byTooltip('Scan current directory'));
    await settleIo(tester, browser);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Scan details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Total file lengths: 10 B'), findsOneWidget);
    expect(find.textContaining('Scanned: 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 700), const Size(1280, 900)]) {
    testWidgets('long names fit at double text scale ($size)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await File('${data.path}/${'long-name-' * 20}').writeAsBytes([1]);
        for (var i = 0; i < 8; i++) {
          await File('${data.path}/extra-$i').writeAsBytes([1]);
        }
      });
      // Directory order is unspecified; keep the target beyond the viewport.
      final browser = AppFilesBrowser(
          sessionFactory: (location, query) =>
              _SettingsLastSession(location, query: query));
      final capture = GlobalKey();
      await mount(tester, browser, scale: 2, capture: capture);
      expect(tester.takeException(), isNull);
      expect(browser.failure, isNull);
      expect(browser.page!.entries.last.name, 'settings');
      final scrollable = find.descendant(
          of: find.byType(ListView), matching: find.byType(Scrollable));
      await tester.scrollUntilVisible(find.text('settings'), 150,
          scrollable: scrollable);
      await tester.tap(find.text('settings'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('long-name-' * 20), -150,
          scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('long-name-' * 20).hitTestable(), findsOneWidget);
      if (Platform.environment['PICA_APP_FILES_SCREENSHOTS'] == '1') {
        final boundary =
            capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('.ai-memory/20261208/app-files-screenshots')
              .create(recursive: true);
          await File(
                  '.ai-memory/20261208/app-files-screenshots/${size.width.toInt()}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
}

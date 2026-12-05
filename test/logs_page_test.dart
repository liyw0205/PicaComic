import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Test doubles for the platform interfaces already locked by the app plugins.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/pages/logs_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Appdata previousData;
  late File? previousLogFile;
  late bool previousLimitation;
  late PathProviderPlatform previousPaths;
  late FileSelectorPlatform previousSelector;

  setUpAll(() async {
    final translations =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = {
      for (final locale in translations.entries)
        locale.key as String: Map<String, String>.from(locale.value as Map),
    };
  });

  setUp(() {
    previousData = appdata;
    previousLogFile = LogManager.logFile;
    previousLimitation = LogManager.ignoreLimitation;
    previousPaths = PathProviderPlatform.instance;
    previousSelector = FileSelectorPlatform.instance;
    appdata = Appdata();
    appdata.settings[50] = 'cn';
    LogManager.logFile = null;
    LogManager.ignoreLimitation = false;
    LogManager.clear();
  });

  tearDown(() {
    OverlayWidget.removeAll();
    LogManager.logFile = previousLogFile;
    LogManager.ignoreLimitation = previousLimitation;
    PathProviderPlatform.instance = previousPaths;
    FileSelectorPlatform.instance = previousSelector;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('flutter_file_dialog'), null);
    appdata = previousData;
  });

  Future<void> open(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => OverlayWidget(child!),
        home: const LogsPage(),
      ));

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(find.descendant(
        of: find.byKey(const ValueKey('log-list')),
        matching: find.byType(Scrollable),
      ))
      .position;

  Future<void> update(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
  }

  void addScrollableLogs() {
    for (var index = 0; index < 40; index++) {
      LogManager.addLog(
          LogLevel.info, 'Bulk', List.filled(4, 'log line $index').join('\n'));
    }
  }

  test('filters combine keyword, level, title and inclusive date range', () {
    final range = DateTimeRange(
      start: DateTime(2026, 12, 1),
      end: DateTime(2026, 12, 2),
    );
    final entries = [
      Log(LogLevel.error, 'Network', 'proxy failed', DateTime(2026, 12, 1, 8)),
      Log(LogLevel.info, 'Network', 'proxy recovered',
          DateTime(2026, 12, 2, 23, 59)),
      Log(LogLevel.error, 'Network', 'proxy timed out',
          DateTime(2026, 12, 2, 23, 59)),
      Log(LogLevel.error, 'UI', 'proxy failed', DateTime(2026, 12, 2, 12)),
      Log(LogLevel.error, 'Network', 'proxy failed', DateTime(2026, 12, 3)),
    ];

    final result = filterLogEntries(
      logs: entries,
      query: ' PROXY ',
      level: LogLevel.error,
      title: 'Network',
      dateRange: range,
    );

    expect(result, hasLength(2));
    expect(result.first.content, 'proxy timed out');
    expect(result.first.time.day, 2);
    expect(result.last.content, 'proxy failed');
  });

  testWidgets('keyword and level filters update the visible log entries',
      (tester) async {
    LogManager.addLog(LogLevel.error, 'Network', 'proxy connection failed');
    LogManager.addLog(LogLevel.info, 'Reader', 'opened chapter');
    await open(tester);

    expect(find.text('proxy connection failed'), findsOneWidget);
    expect(find.text('opened chapter'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('log-search-field')), 'proxy');
    await tester.pump();
    expect(find.text('proxy connection failed'), findsOneWidget);
    expect(find.text('opened chapter'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('log-level-error')));
    await tester.pump();
    expect(find.text('proxy connection failed'), findsOneWidget);
    expect(find.text('没有匹配的日志'), findsNothing);
  });

  testWidgets('live entries appear without reopening the page', (tester) async {
    LogManager.addLog(LogLevel.info, 'Reader', 'initial entry');
    await open(tester);
    expect(find.text('initial entry'), findsOneWidget);

    LogManager.addLog(LogLevel.warning, 'Network', 'new live entry');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    expect(find.text('new live entry'), findsOneWidget);
    expect(find.text('initial entry'), findsOneWidget);
  });

  testWidgets('new entries do not move an older-log reading position',
      (tester) async {
    addScrollableLogs();
    await open(tester);
    final scrollable = tester.state<ScrollableState>(find.descendant(
      of: find.byKey(const ValueKey('log-list')),
      matching: find.byType(Scrollable),
    ));
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(24));

    LogManager.addLog(LogLevel.warning, 'Network', 'new tail entry');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('new tail entry'), findsNothing);
    expect(find.text('1 条新日志'), findsOneWidget);

    LogManager.addLog(LogLevel.warning, 'Network', 'second tail entry');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('2 条新日志'), findsOneWidget);

    await tester.tap(find.text('2 条新日志'));
    await tester.pumpAndSettle();
    expect(find.text('new tail entry'), findsOneWidget);
  });

  testWidgets('returning to the latest position resumes live updates',
      (tester) async {
    addScrollableLogs();
    await open(tester);
    position(tester).jumpTo(position(tester).maxScrollExtent);
    await tester.pump();
    LogManager.addLog(LogLevel.warning, 'Network', 'pending entry');
    await update(tester);
    expect(find.text('1 条新日志'), findsOneWidget);

    position(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('pending entry'), findsOneWidget);
    expect(find.text('1 条新日志'), findsNothing);
  });

  testWidgets('external clear followed by new logs replaces the old snapshot',
      (tester) async {
    addScrollableLogs();
    await open(tester);
    position(tester).jumpTo(position(tester).maxScrollExtent);
    await tester.pump();
    LogManager.clear();
    LogManager.addLog(LogLevel.info, 'Reader', 'after clear');
    await update(tester);
    expect(find.text('after clear'), findsOneWidget);
    expect(find.textContaining('log line'), findsNothing);
  });

  testWidgets('empty filter results recover when a matching log arrives',
      (tester) async {
    await open(tester);
    expect(find.text('暂无日志'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('log-search-field')), 'proxy');
    await tester.pump();
    expect(find.text('没有匹配的日志'), findsOneWidget);
    LogManager.addLog(LogLevel.info, 'Network', 'proxy connected');
    await update(tester);
    expect(find.text('proxy connected'), findsOneWidget);
    expect(find.text('没有匹配的日志'), findsNothing);
  });

  testWidgets(
      'log cap eviction preserves the snapshot and counts only retained new entries',
      (tester) async {
    LogManager.logs.addAll(List.generate(LogManager.maxLogNumber,
        (index) => Log(LogLevel.info, 'Bulk', 'retained log $index')));
    await open(tester);
    final scroll = position(tester);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pump();
    final oldPosition = scroll.pixels;
    LogManager.addLog(LogLevel.warning, 'Network', 'first new log');
    await update(tester);
    expect(LogManager.logs, hasLength(LogManager.maxLogNumber));
    expect(find.text('1 条新日志'), findsOneWidget);
    expect(scroll.pixels, oldPosition);

    LogManager.addLog(LogLevel.warning, 'Network', 'second new log');
    await update(tester);
    expect(find.text('2 条新日志'), findsOneWidget);
    expect(scroll.pixels, oldPosition);
    await tester.tap(find.text('2 条新日志'));
    await tester.pumpAndSettle();
    expect(find.text('second new log'), findsOneWidget);
  });

  testWidgets(
      'disposing the page cancels queued refreshes and removes the listener',
      (tester) async {
    await open(tester);
    LogManager.addLog(LogLevel.warning, 'Network', 'scheduled refresh');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    LogManager.addLog(LogLevel.info, 'Reader', 'after disposal');
    expect(tester.takeException(), isNull);
  });

  testWidgets('title filter combines with search and can be removed',
      (tester) async {
    LogManager.addLog(LogLevel.error, 'Network', 'timeout request');
    LogManager.addLog(LogLevel.error, 'Reader', 'timeout image');
    await open(tester);
    await tester.enterText(
        find.byKey(const ValueKey('log-search-field')), 'timeout');
    await tester.pump();
    await tester.tap(find.text('Network'));
    await tester.pump();
    expect(find.text('timeout image'), findsNothing);
    expect(find.text('timeout request'), findsOneWidget);
    final chip = tester
        .widget<InputChip>(find.byKey(const ValueKey('log-title-filter')));
    chip.onDeleted!();
    await tester.pump();
    expect(find.text('timeout image'), findsOneWidget);
  });

  testWidgets(
      'date picker cancellation preserves filters and selection is removable',
      (tester) async {
    LogManager.logs.addAll([
      Log(LogLevel.error, 'Network', 'older failure', DateTime(2026, 1, 1)),
      Log(LogLevel.info, 'Reader', 'today entry'),
    ]);
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('log-date-filter')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
    await tester.pumpAndSettle();
    expect(find.text('older failure'), findsOneWidget);
    expect(find.text('today entry'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('log-date-filter')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop(
      DateTimeRange(start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 1)),
    );
    await tester.pumpAndSettle();
    expect(find.text('older failure'), findsOneWidget);
    expect(find.text('today entry'), findsNothing);
    tester
        .widget<InputChip>(find.byKey(const ValueKey('log-date-filter-chip')))
        .onDeleted!();
    await tester.pump();
    expect(find.text('today entry'), findsOneWidget);
  });

  testWidgets('copy includes only filtered logs and redacts credentials',
      (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    LogManager.addLog(
        LogLevel.error, 'Network', 'request failed token=test-secret');
    LogManager.addLog(LogLevel.info, 'Reader', 'unfiltered entry');
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('log-level-error')));
    await tester.pump();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制当前筛选结果'));
    await tester.pumpAndSettle();
    expect(copied, contains('request failed'));
    expect(copied, isNot(contains('unfiltered entry')));
    expect(copied, isNot(contains('test-secret')));
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('clearing requires confirmation and does not remove the log file',
      (tester) async {
    final temp = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('logs-clear-')))!;
    addTearDown(() => temp.delete(recursive: true));
    final persisted = File('${temp.path}/log.txt');
    await tester.runAsync(() => persisted.writeAsString('keep persisted logs'));
    LogManager.addLog(LogLevel.info, 'Reader', 'clear memory entry');
    LogManager.logFile = persisted;
    await open(tester);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空日志'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('clear memory entry'), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空日志'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(find.text('暂无日志'), findsOneWidget);
    await tester.runAsync(() async {
      expect(await persisted.readAsString(), 'keep persisted logs');
    });
  });

  testWidgets(
      'clipboard failure is handled and does not expose the error secret',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(
            code: 'unavailable', message: 'test-error-secret');
      }
      return null;
    });
    LogManager.addLog(LogLevel.info, 'Reader', 'clipboard entry');
    await open(tester);
    await tester.tap(find.byTooltip('复制'));
    await tester.pumpAndSettle();
    expect(find.text('复制失败'), findsOneWidget);
    expect(LogManager.logs.last.content, isNot(contains('test-error-secret')));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('narrow screens and large text fit in all three locales',
      (tester) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    LogManager.addLog(
        LogLevel.error,
        'Very long log title for network requests',
        'https://example.test/very-long-path/repeated/abcdef');
    for (final language in ['cn', 'tw', 'en']) {
      appdata.settings[50] = language;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const LogsPage(),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('pending export cannot start twice and failure allows retry',
      (tester) async {
    final paths = _DelayedPaths();
    PathProviderPlatform.instance = paths;
    await open(tester);
    await tester.tap(find.byTooltip('导出完整诊断日志'));
    await tester.pump();
    await tester.tap(find.byTooltip('导出完整诊断日志'));
    await tester.pump();
    expect(paths.calls, 1);

    paths.result.completeError(
        PlatformException(code: 'unavailable', message: 'test-error-secret'));
    await tester.pumpAndSettle();
    expect(find.text('导出失败'), findsOneWidget);
    expect(LogManager.logs.last.content, isNot(contains('test-error-secret')));
    final retryPaths = _DelayedPaths();
    PathProviderPlatform.instance = retryPaths;
    await tester.tap(find.byTooltip('导出完整诊断日志'));
    await tester.pump();
    expect(retryPaths.calls, 1);
    retryPaths.result.completeError(PlatformException(code: 'unavailable'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'late export failure after leaving does not show a toast or update disposed state',
      (tester) async {
    final paths = _DelayedPaths();
    PathProviderPlatform.instance = paths;
    await open(tester);
    await tester.tap(find.byTooltip('导出完整诊断日志'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    paths.result.completeError(PlatformException(code: 'unavailable'));
    await tester.pump();
    expect(find.text('导出失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'export ignores view filters and writes full redacted diagnostics',
      (tester) async {
    final temp = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('logs-export-')))!;
    addTearDown(() => temp.delete(recursive: true));
    final output = (await tester
        .runAsync(() => Directory('${temp.path}/output').create()))!;
    PathProviderPlatform.instance = _Paths(temp.path);
    FileSelectorPlatform.instance = _Selector(output.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_file_dialog'),
            (call) async {
      if (call.method == 'saveFile') {
        final file = File(call.arguments['sourceFilePath'] as String);
        await file.copy('${output.path}/logs.txt');
      }
      return null;
    });
    LogManager.addLog(LogLevel.error, 'Network', 'failed token=test-secret');
    LogManager.addLog(LogLevel.info, 'Reader', 'unfiltered entry');
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('log-level-error')));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('导出完整诊断日志'));
      for (var attempt = 0; attempt < 100; attempt++) {
        if (await File('${output.path}/logs.txt').exists()) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final exported = await File('${output.path}/logs.txt').readAsString();
      expect(exported, contains('failed'));
      expect(exported, contains('unfiltered entry'));
      expect(exported, contains('Diagnostics'));
      expect(exported, isNot(contains('test-secret')));
    });
  });
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _DelayedPaths extends PathProviderPlatform {
  final Completer<String?> result = Completer<String?>();
  int calls = 0;
  @override
  Future<String?> getTemporaryPath() {
    calls++;
    return result.future;
  }
}

class _Selector extends FileSelectorPlatform {
  _Selector(this.path);
  final String path;
  @override
  Future<String?> getDirectoryPath(
          {String? initialDirectory, String? confirmButtonText}) async =>
      path;
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/foundation/reader_settings_data.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/reader_status.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pica_comic/reader_status');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  var time = DateTime(2026, 12, 3, 8, 9, 30);
  DateTime now() => time;
  var requests = 0;
  Future<Object?> Function()? response;
  final settings = ReaderSettings.instance;
  final logics = <ComicReadingPageLogic>[];

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reader-status-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    appdata = Appdata();
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    time = DateTime(2026, 12, 3, 8, 9, 30);
    requests = 0;
    response = () async => {'level': 75, 'charging': false};
    messenger.setMockMethodCallHandler(channel, (call) async {
      expectSync(call.method, 'battery');
      requests++;
      return response!();
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    for (final logic in logics) {
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
    }
    logics.clear();
    StateController.remove<ComicReadingPageLogic>();
  });

  Future<void> mount(WidgetTester tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(home: ReaderStatusInfo(now: now)));
    await tester.pump();
  }

  test('status defaults off, inherits, restores and survives settings export',
      () async {
    const index = ReaderSettingsData.statusIndex;
    expect(settings.get(index, source: 's', book: 'b'), '0');
    await settings.save(index, '1');
    await settings.save(index, '0', source: 's', book: 'b');
    expect(settings.get(index, source: 's', book: 'b'), '0');
    expect(settings.get(index, source: 'other', book: 'b'), '1');
    final exported = appdata.toJson();
    appdata = Appdata();
    await appdata.readDataFromJson(exported,
        importHistory: false, persist: false);
    expect(settings.get(index, source: 's', book: 'b'), '0');
    expect(settings.get(index), '1');
    await settings.reset('s', 'b');
    expect(settings.get(index, source: 's', book: 'b'), '1');
    final defaults = Appdata().settings;
    expect(SettingsSchema.decode(defaults.sublist(0, index), defaults)[index],
        '0');
    final invalid = List<String>.from(defaults)..[index] = '2';
    expect(SettingsSchema.decode(invalid, defaults)[index], '0');
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
    await expectLater(settings.save(index, '2'), throwsArgumentError);
  });

  test('battery bridge rejects absent, malformed and failed platform responses',
      () async {
    for (final raw in [
      null,
      '75%',
      {'level': -1, 'charging': false},
      {'level': 101, 'charging': true},
      {'level': 50.5, 'charging': false},
      {'level': 50, 'charging': 'true'},
    ]) {
      response = () async => raw;
      expect(await ReaderBatteryStatus.read(), isNull);
    }
    response = () async => throw PlatformException(code: 'unavailable');
    expect(await ReaderBatteryStatus.read(), isNull);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await ReaderBatteryStatus.read(), isNull);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final before = requests;
    expect(await ReaderBatteryStatus.read(), isNull);
    expect(requests, before);
  });

  testWidgets(
      'clock refreshes at the next minute and battery updates on the same cadence',
      (tester) async {
    await mount(tester);
    expect(find.text('08:09'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(requests, 1);
    await tester.pump(const Duration(seconds: 29));
    expect(requests, 1);
    time = DateTime(2026, 12, 3, 8, 10);
    response = () async => {'level': 76, 'charging': true};
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('08:10'), findsOneWidget);
    expect(find.text('76%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
    expect(requests, 2);
    time = DateTime(2026, 12, 3, 8, 11);
    response = () async => null;
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.text('08:11'), findsOneWidget);
    expect(find.text('76%'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'background stops polling and resume refreshes without accepting stale battery',
      (tester) async {
    final first = Completer<Object?>();
    response = () => first.future;
    await mount(tester);
    expect(requests, 1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    time = DateTime(2026, 12, 3, 9, 30);
    await tester.pump(const Duration(minutes: 4));
    expect(requests, 1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('09:30'), findsOneWidget);
    expect(requests, 1);
    response = () async => {'level': 20, 'charging': false};
    first.complete({'level': 99, 'charging': true});
    await tester.pump();
    await tester.pump();
    expect(find.text('99%'), findsNothing);
    expect(find.text('20%'), findsOneWidget);
    expect(requests, 2);
    final late = Completer<Object?>();
    response = () => late.future;
    time = DateTime(2026, 12, 3, 9, 31);
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(requests, 3);
    await tester.pumpWidget(const SizedBox());
    late.complete({'level': 1, 'charging': false});
    await tester.pump(const Duration(minutes: 3));
    expect(requests, 3);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'unsupported platform shows clock without battery or channel calls',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await mount(tester);
    expect(find.text('08:09'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    expect(requests, 0);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'status respects safe area, narrow landscape, font scaling and reader tools',
      (tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final data = CustomReadingData('book', 'Book', null, null,
        sourceKeyOverride: 'picacg');
    final page = ComicReadingPage(data, 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>()
      ..urls = List.generate(100, (i) => 'page-$i')
      ..isLoading = false;
    logics.add(logic);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.runAsync(() => settings.save(
        ReaderSettingsData.statusIndex, '1',
        source: 'picacg', book: 'book'));
    var taps = 0;
    for (final size in [const Size(240, 480), const Size(480, 240)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
        data: MediaQueryData(
            size: size,
            viewPadding: const EdgeInsets.fromLTRB(8, 20, 12, 24),
            textScaler: const TextScaler.linear(2)),
        child: Builder(
            builder: (context) => Stack(children: [
                  Positioned.fill(
                      child: GestureDetector(
                          onTap: () => taps++,
                          behavior: HitTestBehavior.opaque)),
                  page.buildPageInfoText(logic, context),
                ])),
      )));
      await tester.pump();
      expect(find.byType(ReaderStatusInfo), findsOneWidget);
      final bounds = tester.getRect(find.byType(ReaderStatusInfo));
      expect(bounds.right, lessThanOrEqualTo(size.width - 12));
      expect(bounds.bottom, lessThanOrEqualTo(size.height - 24));
      final textBounds = tester.getRect(find.text('1/100').last);
      expect(textBounds.right, lessThanOrEqualTo(bounds.left - 12));
      await tester.tapAt(bounds.center);
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
    expect(taps, 2);
    logic.tools = true;
    logic.update(['ToolBar']);
    await tester.pump();
    expect(find.byType(ReaderStatusInfo), findsNothing);
    final stopped = requests;
    await tester.pump(const Duration(minutes: 2));
    expect(requests, stopped);
    logic.tools = false;
    logic.update(['ToolBar']);
    await tester.pump();
    expect(find.byType(ReaderStatusInfo), findsOneWidget);
    await tester
        .runAsync(() => settings.save(57, '0', source: 'picacg', book: 'book'));
    await tester.pump();
    expect(find.text('1/100'), findsNothing);
    expect(find.byType(ReaderStatusInfo), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    debugDefaultTargetPlatformOverride = null;
  });
}

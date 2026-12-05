import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history_widget_updater.dart';
import 'package:pica_comic/foundation/startup.dart';
import 'package:pica_comic/main.dart';
import 'package:pica_comic/pages/startup_recovery.dart';
import 'package:pica_comic/tools/translations.dart';

class _Updater extends Fake implements HistoryWidgetUpdater {
  final calls = <String>[];
  @override
  Future<void> start() async => calls.add('start');
  @override
  void requestRefresh() => calls.add('resume');
  @override
  Future<void> close() async => calls.add('close');
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late List<String> previousSettings;
  late bool previousFirstUse;
  final png = image.encodePng(image.Image(width: 1, height: 1));

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('widget-app-lifecycle-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {'en_US': {}, 'zh_CN': {}, 'zh_TW': {}};
    await DataMaintenance.waitForIdle();
    binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets',
        (message) async {
      final name = utf8.decode(message!.buffer
          .asUint8List(message.offsetInBytes, message.lengthInBytes));
      if (name == 'AssetManifest.bin') {
        return const StandardMessageCodec().encodeMessage(<String, Object>{});
      }
      if (name == 'FontManifest.json') {
        return ByteData.sublistView(Uint8List.fromList(utf8.encode('[]')));
      }
      if (name.endsWith('.json')) {
        return ByteData.sublistView(Uint8List.fromList(utf8.encode('{}')));
      }
      if (name.endsWith('.png')) return ByteData.sublistView(png);
      return null;
    });
  });
  tearDownAll(() async {
    binding.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    await DataMaintenance.waitForIdle();
    await root.delete(recursive: true);
  });
  setUp(() {
    previousSettings = List.of(appdata.settings);
    previousFirstUse = notFirstUse;
    notFirstUse = false;
    for (final index in [12, 13, 38, 61, 91]) {
      appdata.settings[index] = '0';
    }
    appdata.settings[8] = '';
    appdata.settings[50] = 'en';
  });
  tearDown(() {
    appdata.settings = previousSettings;
    notFirstUse = previousFirstUse;
  });

  testWidgets('ready application starts, resumes and disposes widget updater',
      (tester) async {
    final errorBuilder = ErrorWidget.builder;
    try {
      await tester.runAsync(() async {
        final updater = _Updater();
        await tester.pumpWidget(MyApp(historyWidgetUpdater: updater));
        await tester.pump(const Duration(milliseconds: 50));
        expect(updater.calls, ['start']);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(updater.calls, ['start']);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 250));
        expect(updater.calls, ['start', 'resume']);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(updater.calls, ['start', 'resume', 'close']);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(updater.calls, ['start', 'resume', 'close']);
        await DataMaintenance.waitForIdle();
        expect(tester.takeException(), isNull);
      });
    } finally {
      ErrorWidget.builder = errorBuilder;
    }
  });

  testWidgets('failed initialization never starts updater; retry starts once',
      (tester) async {
    final errorBuilder = ErrorWidget.builder;
    try {
      await tester.runAsync(() async {
        final updater = _Updater();
        final ready = Completer<StartupResult>();
        await tester.pumpWidget(StartupGate(
          initialResult: StartupResult(
              failure: StartupFailure(
                  'history', StateError('unavailable'), StackTrace.current)),
          retry: () => ready.future,
          applicationBuilder: () => MyApp(historyWidgetUpdater: updater),
        ));
        expect(updater.calls, isEmpty);
        await tester.tap(find.byKey(const ValueKey('startup-retry')));
        await tester.pump();
        expect(updater.calls, isEmpty);
        ready.complete(const StartupResult());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(updater.calls, ['start']);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(updater.calls, ['start', 'close']);
        await DataMaintenance.waitForIdle();
        expect(tester.takeException(), isNull);
      });
    } finally {
      ErrorWidget.builder = errorBuilder;
    }
  });
}

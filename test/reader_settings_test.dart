import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_display_settings.dart';
import 'package:pica_comic/foundation/image_enhancement_settings.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/foundation/read_progress_filter.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/foundation/reader_settings_data.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart'
    hide ReadingSettings;
import 'package:pica_comic/pages/reader/comic_reading_page.dart' as reader;
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/download.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PageImage extends ImageProvider<_PageImage> {
  _PageImage(this.image);
  final ui.Image image;
  @override
  Future<_PageImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(_PageImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: image.clone())));
}

class _RenderedBook extends CustomReadingData {
  _RenderedBook(this.images)
      : super('book', 'Book', null, null, sourceKeyOverride: 'picacg');
  final List<ImageProvider> images;
  @override
  bool get downloaded => false;
  @override
  ImageProvider createImageProvider(int ep, int page, String url,
          {ImageTaskScope? taskScope}) =>
      images[page];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final settings = ReaderSettings.instance;
  final logics = <ComicReadingPageLogic>[];
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reader-settings-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    for (final entry in root.listSync()) {
      await entry.delete(recursive: true);
    }
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    appdata.settings[22] = '${root.path}/downloads';
    appdata.settings[82] = '000000';
    TapController.ignoreNextTap = false;
    TapController.fingers = 0;
  });
  tearDown(() {
    for (final logic in logics) {
      logic.releaseImageTasks();
      logic.clearPhotoViewControllers();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
    }
    logics.clear();
    StateController.remove<ComicReadingPageLogic>();
  });

  ComicReadingPageLogic create(
      {String source = 'picacg', String book = 'book', int page = 7}) {
    final data =
        CustomReadingData(book, book, null, null, sourceKeyOverride: source);
    final logic = ComicReadingPageLogic(2, data, page, () {})
      ..urls = List.generate(20, (index) => 'page-$index')
      ..isLoading = false;
    logics.add(logic);
    return logic;
  }

  Future<void> settleIo(
      WidgetTester tester, Future<void> Function() action) async {
    await tester.runAsync(action);
    await tester.pump(const Duration(milliseconds: 300));
  }

  test('book overrides isolate source, separators, and global defaults',
      () async {
    await settings.save(49, '0', source: 'a', book: 'b@c');
    await settings.save(9, '6', source: 'a@b', book: 'c');
    expect(settings.get(49, source: 'a', book: 'b@c'), '0');
    expect(settings.get(49, source: 'other', book: 'b@c'), '1');
    expect(settings.get(9, source: 'a@b', book: 'c'), '6');
    expect(settings.get(9, source: 'a', book: 'b@c'), '1');
    await settings.save(9, '3');
    expect(settings.get(9, source: 'a', book: 'b@c'), '3');
    expect(settings.get(9, source: 'a@b', book: 'c'), '6');
    expect(settings.isOverridden(49, 'a', 'b@c'), isTrue);
    await settings.reset('a', 'b@c');
    expect(settings.hasOverrides('a', 'b@c'), isFalse);
    expect(settings.get(49, source: 'a', book: 'b@c'), '1');
  });

  test('concurrent saves serialize, survive restart and keep service settings',
      () async {
    appdata.settings[94] = '2';
    await Future.wait([
      settings.save(49, '0', source: 's', book: 'b'),
      settings.save(9, '5', source: 's', book: 'b'),
      settings.save(57, '0', source: 's', book: 'other'),
    ]);
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(settings.get(49, source: 's', book: 'b'), '0');
    expect(settings.get(9, source: 's', book: 'b'), '5');
    expect(settings.get(57, source: 's', book: 'other'), '0');
    expect(appdata.settings[94], '2');
    expect(appdata.settings[9], '1');
  });

  test('failed save and reset restore both persisted and effective settings',
      () async {
    await settings.save(9, '5', source: 's', book: 'b');
    final logic = create(source: 's', book: 'b');
    final original = appdata.settings[95];
    await File('${root.path}/settings').delete();
    await Directory('${root.path}/settings').create();
    await expectLater(settings.save(9, '6', source: 's', book: 'b'),
        throwsA(isA<FileSystemException>()));
    expect(appdata.settings[95], original);
    expect(settings.get(9, source: 's', book: 'b'), '5');
    await expectLater(
        settings.reset('s', 'b'), throwsA(isA<FileSystemException>()));
    expect(settings.get(9, source: 's', book: 'b'), '5');
    await expectLater(
        settings.save(9, '3'), throwsA(isA<FileSystemException>()));
    expect(appdata.settings[9], '1');
    expect(logic.readingMethod, ReadingMethod.twoPage);
    expect(logic.layoutGeneration, 0);
  });

  test('six modes validate; corrupt overrides and non-reader keys are rejected',
      () async {
    final defaults = Appdata().settings;
    for (var mode = 1; mode <= 6; mode++) {
      final values = List<String>.from(defaults)..[9] = '$mode';
      expect(SettingsSchema.decode(values, defaults, strict: true)[9], '$mode');
    }
    for (final raw in [
      '{',
      '{}',
      '{"version":2,"books":{}}',
      jsonEncode({
        'version': 1,
        'books': {
          'x': {'49': '0'}
        }
      }),
      jsonEncode({
        'version': 1,
        'books': {
          jsonEncode(['s', 'b']): {'94': '2'}
        }
      }),
      jsonEncode({
        'version': 1,
        'books': {
          jsonEncode(['s', 'b']): {'9': '7'}
        }
      }),
    ]) {
      final values = List<String>.from(defaults)..[95] = raw;
      expect(() => SettingsSchema.decode(values, defaults, strict: true),
          throwsFormatException);
      expect(SettingsSchema.decode(values, defaults)[95], '');
    }
    await expectLater(
        settings.save(94, '2', source: 's', book: 'b'), throwsArgumentError);
    await expectLater(settings.save(9, '7'), throwsArgumentError);
  });

  test('legacy first spread follows implicit value until explicitly saved',
      () async {
    appdata.implicitData[1] = '1';
    expect(settings.get(96, source: 's', book: 'b'), '1');
    await settings.save(96, '0', source: 's', book: 'b');
    expect(settings.get(96, source: 's', book: 'b'), '0');
    expect(settings.get(96), '1');
    await settings.save(96, '0');
    expect(appdata.implicitData[1], '1');
    expect(settings.get(96), '0');
    await settings.reset('s', 'b');
    expect(settings.get(96, source: 's', book: 'b'), '0');
  });

  test(
      'export includes legacy first-spread preference without changing local settings',
      () async {
    appdata.implicitData[1] = '1';
    expect((appdata.toJson()['settings'] as List)[96], '1');
    expect(
        (appdata.toJson(includeSensitive: true)['settings'] as List)[96], '1');
    expect(appdata.settings[96], '');
    await settings.save(96, '0');
    expect((appdata.toJson()['settings'] as List)[96], '0');
  });

  test('malformed imported overrides fail before mutating settings', () async {
    await settings.save(9, '6', source: 's', book: 'b');
    final previous = List.of(appdata.settings);
    final incoming = appdata.toJson();
    (incoming['settings'] as List)[ReaderSettingsData.index] = '{';
    await expectLater(appdata.readDataFromJson(incoming, importHistory: false),
        throwsFormatException);
    expect(appdata.settings, previous);
    expect(settings.get(9, source: 's', book: 'b'), '6');
  });

  test('rollback notifications expose only final effective settings', () async {
    final logic = create();
    final observed = <String>[];
    void changed() => observed.add(logic.setting(9));
    settings.addListener(changed);
    addTearDown(() => settings.removeListener(changed));
    await DataMaintenance.run(() async {
      final resume = settings.deferNotifications();
      try {
        await settings.save(9, '5', source: 'picacg', book: 'book');
        expect(logic.layoutGeneration, 0);
        await settings.reset('picacg', 'book');
      } finally {
        resume();
      }
    });
    expect(observed, ['1']);
    expect(logic.layoutGeneration, 0);
  });

  test(
      'mode changes preserve chapter, actual page, images and translated result',
      () async {
    final logic = create();
    final image = MemoryImage(Uint8List.fromList([1]));
    logic.autoImages[6] = image;
    final imageController = logic.readerImages;
    final generation = logic.loadGeneration;
    for (final mode in ['5', '6', '4', '2', '3', '1']) {
      await settings.save(9, mode, source: 'picacg', book: 'book');
      expect(logic.index, 7);
      expect(logic.order, 2);
      expect(logic.length, 20);
      expect(logic.readingMethod.index, int.parse(mode) - 1);
      expect(
          logic.pageController.initialPage, ['5', '6'].contains(mode) ? 4 : 7);
      expect(identical(logic.readerImages, imageController), isTrue);
      expect(logic.loadGeneration, generation);
      expect(logic.autoImages[6], image);
      final (first, count) = logic.visibleImageRange;
      expect(6, inInclusiveRange(first, first + count - 1));
    }
    await settings.reset('picacg', 'book');
    expect(logic.index, 7);
    expect(appdata.settings[9], '1');
  });

  test('live readers use their own values while inheriting only unset keys',
      () async {
    final a = create(source: 'a');
    final b = create(source: 'b');
    await settings.save(9, '6', source: 'a', book: 'book');
    await settings.save(49, '0', source: 'a', book: 'book');
    await settings.save(9, '3');
    expect(a.readingMethod, ReadingMethod.twoPageReversed);
    expect(b.readingMethod, ReadingMethod.topToBottom);
    expect(a.setting(49), '0');
    expect(b.setting(49), '1');
    await settings.reset('a', 'book');
    expect(a.readingMethod, ReadingMethod.topToBottom);
    expect(a.index, 7);
  });

  test('selective backup restores book settings only when settings selected',
      () async {
    final histories = HistoryManager.create();
    HistoryManager.cache = histories;
    await histories.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    addTearDown(() {
      histories.close();
      HistoryManager.cache = null;
    });
    await settings.save(9, '6', source: 's', book: 'b');
    const effect = ImageEnhancementSettings(enabled: true, contrast: 60);
    await settings.save(ImageEnhancementSettings.index, effect.encode(),
        source: 's', book: 'b');
    await HistoryDisplaySettings.instance.save(HistoryDisplayStyle.text);
    final progressFilter = ReadProgressFilter.instance;
    const progress = ReadProgressFilterSettings(enabled: true, threshold: 75);
    const noProgress = ReadProgressFilterSettings(threshold: 90);
    await progressFilter.save(progress);
    await histories.addHistory(History(HistoryType.nhentai, DateTime(2026),
        'read', '', '', 1, 100, 'read', {}, 100));
    final archive = '${root.path}/reader.picadata';
    await exportDataToFile(false, archive, categories: {
      BackupCategory.settings,
      BackupCategory.browsing,
      BackupCategory.reading,
    });
    await settings.save(9, '3', source: 's', book: 'b');
    await settings.save(ImageEnhancementSettings.index, '',
        source: 's', book: 'b');
    await HistoryDisplaySettings.instance.save(HistoryDisplayStyle.cover);
    await progressFilter.save(noProgress);
    await histories.remove('read');
    expect(
        await importDataResult(archive,
            chooseCategories: (_) async => {BackupCategory.browsing}),
        DataImportResult.imported);
    expect(settings.get(9, source: 's', book: 'b'), '3');
    expect(settings.get(ImageEnhancementSettings.index, source: 's', book: 'b'),
        '');
    expect(HistoryDisplaySettings.instance.style, HistoryDisplayStyle.cover);
    expect(progressFilter.settings.encode(), noProgress.encode());
    expect(histories.readProgressFor('nhentai', ['read']), isEmpty);
    final cookies = SingleInstanceCookieJar('${root.path}/cookies.db');
    addTearDown(() => DownloadManager().dispose());
    addTearDown(() {
      JsEngine().dispose();
      cookies.dispose();
    });
    await JsEngine().init(throwOnError: true);
    final progressObserved = <(bool, int, bool)>[];
    void progressChanged() => progressObserved.add((
          progressFilter.settings.enabled,
          progressFilter.settings.threshold,
          histories.readProgressFor('nhentai', ['read']).isNotEmpty,
        ));
    progressFilter.changes.addListener(progressChanged);
    addTearDown(() => progressFilter.changes.removeListener(progressChanged));
    expect(
        await importDataResult(archive,
            chooseCategories: (_) async =>
                {BackupCategory.settings, BackupCategory.reading}),
        DataImportResult.imported);
    expect(settings.get(9, source: 's', book: 'b'), '6');
    expect(settings.get(ImageEnhancementSettings.index, source: 's', book: 'b'),
        effect.encode());
    expect(HistoryDisplaySettings.instance.style, HistoryDisplayStyle.text);
    expect(progressFilter.settings.encode(), progress.encode());
    expect(histories.readProgressFor('nhentai', ['read'])['read'],
        (page: 100, total: 100));
    expect(progressObserved, isNotEmpty);
    expect(progressObserved, everyElement((true, 75, true)));
    await settings.save(9, '3', source: 's', book: 'b');
    await settings.save(ImageEnhancementSettings.index, '',
        source: 's', book: 'b');
    await HistoryDisplaySettings.instance.save(HistoryDisplayStyle.cover);
    await progressFilter.save(noProgress);
    await histories.remove('read');
    progressObserved.clear();
    final logic = create(source: 's', book: 'b');
    final observed = <String>[];
    void changed() => observed.add(logic.setting(9));
    settings.addListener(changed);
    addTearDown(() => settings.removeListener(changed));
    final unavailable = File('${root.path}/not-a-download-directory');
    await unavailable.writeAsString('fixture');
    appdata.settings[22] = unavailable.path;
    expect(
        await importDataResult(archive,
            chooseCategories: (_) async =>
                {BackupCategory.settings, BackupCategory.reading}),
        DataImportResult.failed);
    expect(settings.get(9, source: 's', book: 'b'), '3');
    expect(logic.readingMethod, ReadingMethod.topToBottom);
    expect(settings.get(ImageEnhancementSettings.index, source: 's', book: 'b'),
        '');
    expect(HistoryDisplaySettings.instance.style, HistoryDisplayStyle.cover);
    expect(progressFilter.settings.encode(), noProgress.encode());
    expect(histories.readProgressFor('nhentai', ['read']), isEmpty);
    expect(progressObserved, isNotEmpty);
    expect(progressObserved, everyElement((false, 90, false)));
    expect(logic.layoutGeneration, 0);
    expect(observed, ['3']);
    expect(
        File('${root.path}/data-restore/journal.json').existsSync(), isFalse);
  });

  test(
      'active reader applies its orientation override and stops observing on release',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final logic = create()..deviceSettingsActive = true;
    await settings.save(76, '2', source: 'picacg', book: 'book');
    expect(calls.single.method, 'SystemChrome.setPreferredOrientations');
    expect(calls.single.arguments,
        ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown']);
    await settings.save(76, '1');
    expect(calls, hasLength(1));
    await settings.reset('picacg', 'book');
    expect(calls.last.arguments, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight'
    ]);
    logic.releaseImageTasks();
    calls.clear();
    await settings.save(76, '0');
    expect(calls, isEmpty);
  });

  testWidgets('book scope is default, saving and reset leave global untouched',
      (tester) async {
    final logic = StateController.put(create());
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(body: reader.ReadingSettings())));
    final toggle = find.widgetWithText(SwitchListTile, '点按翻页');
    await tester.ensureVisible(toggle);
    await settleIo(tester, () async {
      await tester.tap(toggle);
      await DataMaintenance.waitForIdle();
    });
    expect(logic.setting(0), '0');
    expect(appdata.settings[0], '1');
    await tester.ensureVisible(find.text('恢复跟随全局'));
    await settleIo(tester, () async {
      await tester.tap(find.text('恢复跟随全局'));
      await DataMaintenance.waitForIdle();
    });
    expect(logic.setting(0), '1');
    expect(settings.hasOverrides('picacg', 'book'), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'keyboard direction uses book mode and keeps the selected original page',
      (tester) async {
    await settleIo(
        tester, () => settings.save(9, '2', source: 'picacg', book: 'book'));
    final logic = StateController.put(create());
    await tester.pumpWidget(MaterialApp(
        home: PageView(
            controller: logic.pageController,
            onPageChanged: (page) => logic.index = page,
            children: List.generate(22, (_) => const SizedBox()))));
    logic.handleKeyboard(const KeyDownEvent(
        logicalKey: LogicalKeyboardKey.arrowRight,
        physicalKey: PhysicalKeyboardKey.arrowRight,
        timeStamp: Duration.zero));
    await tester.pumpAndSettle();
    expect(logic.pageController.page, 6);
    expect(appdata.settings[9], '1');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('double tap respects book override when global value differs',
      (tester) async {
    final logic = StateController.put(create(page: 1));
    var doubleTaps = 0;
    logic.photoViewControllers[1] = PhotoViewController(initialScale: 1)
      ..getInitialScale = (() => 1)
      ..onDoubleClick = (() => doubleTaps++);
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Scaffold(
            body: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: TapController.onTapDown,
                onPointerUp: TapController.onTapUp,
                child: const SizedBox.expand()))));
    await settleIo(
        tester, () => settings.save(49, '0', source: 'picacg', book: 'book'));
    await tester.tapAt(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 250));
    expect(doubleTaps, 0);
    await settleIo(tester, () async {
      await settings.save(49, '0');
      await settings.save(49, '1', source: 'picacg', book: 'book');
    });
    await tester.tapAt(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 250));
    expect(doubleTaps, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'rendered modes preserve original page across repeated layout changes',
      (tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.green, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(100, 150);
    picture.dispose();
    addTearDown(image.dispose);
    final data = _RenderedBook(List.generate(20, (_) => _PageImage(image)));
    final page = ComicReadingPage(data, 8, 2);
    final initial = StateController.find<ComicReadingPageLogic>();
    initial.releaseImageTasks();
    initial.pageController.dispose();
    initial.scrollController.dispose();
    initial.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
    final logic = StateController.put(ComicReadingPageLogic(2, data, 8, () {}))
      ..urls = List.generate(20, (index) => 'page-$index')
      ..isLoading = false;
    logics.add(logic);
    await tester.pumpWidget(MaterialApp(
        home: StateBuilder<ComicReadingPageLogic>(
      builder: (logic) => Builder(
          builder: (context) =>
              Stack(children: [page.buildComicView(logic, context, data.id)])),
    )));
    await tester.pumpAndSettle();
    final generation = logic.loadGeneration;
    final images = logic.readerImages;
    for (final mode in ['5', '6', '4', '2', '3', '1', '4', '5', '1']) {
      await settleIo(tester,
          () => settings.save(9, mode, source: data.sourceKey, book: data.id));
      await tester.pumpAndSettle();
      expect(logic.index, 8, reason: 'mode $mode');
      expect(logic.order, 2);
      expect(logic.loadGeneration, generation);
      expect(identical(logic.readerImages, images), isTrue);
      expect(logic.readerImages.contains(7), isTrue);
      if (mode == '4') {
        final positions = logic.itemScrollListener.itemPositions.value.where(
            (item) => item.itemTrailingEdge > 0 && item.itemLeadingEdge < 1);
        expect(positions.any((item) => item.index == 7), isTrue);
      } else {
        expect(logic.pageController.page, ['5', '6'].contains(mode) ? 4 : 8);
      }
      expect(tester.takeException(), isNull);
    }
    await settleIo(tester,
        () => settings.save(9, '6', source: data.sourceKey, book: data.id));
    for (final first in ['1', '0']) {
      await settleIo(
          tester,
          () =>
              settings.save(96, first, source: data.sourceKey, book: data.id));
      await tester.pumpAndSettle();
      expect(logic.index, 8);
      expect(logic.pageController.page, first == '1' ? 5 : 4);
    }
    await settleIo(tester,
        () => settings.save(9, '1', source: data.sourceKey, book: data.id));
    expect(logic.index, 8);
    expect(logic.pageController.page, 8);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'compact settings support scope switching, sliders and mode selection',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final logic = StateController.put(create());
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: const Scaffold(body: reader.ReadingSettings())));
    await tester.tap(find.text('当前漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全局默认').last);
    await tester.pumpAndSettle();
    final slider = find.byType(Slider).first;
    await tester.ensureVisible(slider);
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(25, 0));
    await tester.pump();
    await drag.moveBy(const Offset(25, 0));
    await tester.pump();
    expect(File('${root.path}/settings').existsSync(), isFalse);
    await settleIo(tester, () async {
      await drag.up();
      await DataMaintenance.waitForIdle();
    });
    expect(appdata.settings[40], isNot('25'));
    expect(settings.hasOverrides('picacg', 'book'), isFalse);
    await tester.ensureVisible(find.text('阅读模式'));
    await tester.tap(find.text('阅读模式'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('双页(反向)'));
    await settleIo(tester, () async {
      await tester.tap(find.text('双页(反向)'));
      await DataMaintenance.waitForIdle();
    });
    expect(appdata.settings[9], '6');
    expect(logic.index, 7);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(640, 320);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

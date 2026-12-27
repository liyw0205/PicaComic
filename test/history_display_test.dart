import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_display_settings.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/foundation/reader_settings_data.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/history_page.dart';
import 'package:pica_comic/pages/me_page.dart';
import 'package:pica_comic/pages/settings/history_display_style_setting.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Images extends Fake implements ImageManager {
  int loads = 0;
  var bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');

  Stream<DownloadProgress> load(String url) {
    loads++;
    return Stream.value(DownloadProgress(1, 1, url, '', bytes));
  }

  @override
  Stream<DownloadProgress> getImage(String url,
          [Map<String, String>? headers]) =>
      load(url);

  @override
  Stream<DownloadProgress> getCustomThumbnail(String url, String sourceKey,
          [Map<String, String>? headers]) =>
      load(url);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const settings = HistoryDisplaySettings.instance;
  late Directory root;
  late HistoryManager histories;
  late _Images images;
  late List<ComicSource> previousSources;
  const title = 'A very long comic title with many words and a longword'
      'withoutbreakswithoutbreakswithoutbreaks';

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('history-display-');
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
    images = _Images();
    ImageManager.cache = images;
    previousSources = ComicSource.sources;
    ComicSource.sources = [
      for (final key in ['picacg', 'nhentai'])
        ComicSource.named(
            name: 'Source $key',
            key: key,
            filePath: '',
            comicPageBuilder: (_, id, cover) =>
                Scaffold(body: Text('$key/$id'))),
    ];
    histories = HistoryManager.create();
    HistoryManager.cache = histories;
    appdata.history = histories;
    await histories.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    await histories.addHistory(History(HistoryType.picacg, DateTime(2025),
        title, '', 'cover-reading', 2, 7, 'same', {}, 99));
    await histories.clearBrowsingHistory();
    await histories.addBrowsingHistory(History(HistoryType.nhentai,
        DateTime(2025, 2), 'Visited only', '', 'cover-visit', 0, 0, 'same'));
    await histories.addBrowsingHistory(History(HistoryType.picacg,
        DateTime(2025), 'Older visit', '', '', 0, 0, 'same'));
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    histories.close();
    HistoryManager.cache = null;
    ImageManager.cache = null;
    ComicSource.sources = previousSources;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    BaseImageProvider.clearCache();
  });

  Map<String, Object> records() => {
        'reading': histories.getAll().map((h) => h.toMap()).toList(),
        'browsing':
            histories.getPage(browsing: true).map((h) => h.toMap()).toList(),
      };

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {double fontScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(fontScale)),
            child: child!),
        home: Scaffold(
            body: SingleChildScrollView(
                child: Column(children: [
          const HistoryDisplayStyleSetting(),
          Builder(
              builder: (context) => KeyedSubtree(
                  key: const ValueKey('reading-panel'),
                  child: const MePage().buildHistory(context))),
          Builder(
              builder: (context) => KeyedSubtree(
                  key: const ValueKey('browsing-panel'),
                  child: const MePage().buildHistory(context, browsing: true))),
        ])))));
    await flush(tester);
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.ensureVisible(
        find.byType(DropdownButtonFormField<HistoryDisplayStyle>));
    final control = tester.widget<DropdownButtonFormField<HistoryDisplayStyle>>(
        find.byType(DropdownButtonFormField<HistoryDisplayStyle>));
    await tester.runAsync(() async {
      control.onChanged!(
          label == '文字' ? HistoryDisplayStyle.text : HistoryDisplayStyle.cover);
      await DataMaintenance.waitForIdle();
    });
    await flush(tester);
  }

  test('style defaults, validation, persistence and export keep records intact',
      () async {
    final before = records();
    final defaults = Appdata().settings;
    expect(settings.style, HistoryDisplayStyle.cover);
    expect(SettingsSchema.decode(defaults.sublist(0, 99), defaults)[99], '0');
    final invalid = List<String>.from(defaults)..[99] = '2';
    expect(SettingsSchema.decode(invalid, defaults)[99], '0');
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
    expect(ReaderSettingsData.indices.contains(99), isFalse);
    await settings.save(HistoryDisplayStyle.text);
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(settings.style, HistoryDisplayStyle.text);
    final exported = appdata.toJson();
    await settings.save(HistoryDisplayStyle.cover);
    await appdata.readDataFromJson(exported, importHistory: false);
    expect(settings.style, HistoryDisplayStyle.text);
    await Future.wait([
      settings.save(HistoryDisplayStyle.cover),
      settings.save(HistoryDisplayStyle.text),
      settings.save(HistoryDisplayStyle.cover),
    ]);
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(settings.style, HistoryDisplayStyle.cover);
    expect(records(), before);
  });

  test('failed style write rolls back without successful change notification',
      () async {
    final observed = <HistoryDisplayStyle>[];
    void changed() => observed.add(settings.style);
    settings.changes.addListener(changed);
    addTearDown(() => settings.changes.removeListener(changed));
    await Directory('${root.path}/settings').create();
    await expectLater(settings.save(HistoryDisplayStyle.text),
        throwsA(isA<FileSystemException>()));
    expect(settings.style, HistoryDisplayStyle.cover);
    expect(observed, isEmpty);
  });

  testWidgets('one control switches both panels without changing record data',
      (tester) async {
    final before = records();
    await open(tester);
    expect(find.text('历史记录(1)'), findsOneWidget);
    expect(find.text('浏览记录(2)'), findsOneWidget);
    expect(images.loads, greaterThan(0));
    await choose(tester, '文字');
    expect(settings.style, HistoryDisplayStyle.text);
    expect(find.byType(AnimatedImage), findsNothing);
    final reading = find.byKey(const ValueKey('reading-panel'));
    final browsing = find.byKey(const ValueKey('browsing-panel'));
    expect(find.descendant(of: reading, matching: find.text(title)),
        findsOneWidget);
    expect(find.descendant(of: reading, matching: find.text('第 2 章，第 7 页')),
        findsOneWidget);
    expect(
        find.descendant(of: browsing, matching: find.textContaining('第 7 页')),
        findsNothing);
    expect(find.text('Source nhentai'), findsOneWidget);
    expect(find.text('Source picacg'), findsNWidgets(2));
    final loads = images.loads;
    await tester.pump(const Duration(seconds: 1));
    expect(images.loads, loads);
    expect(records(), before);
    await choose(tester, '封面');
    expect(find.byType(AnimatedImage), findsWidgets);
    expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
    expect(records(), before);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('text panel opens the same source and ID and full history routes',
      (tester) async {
    await tester.runAsync(() => settings.save(HistoryDisplayStyle.text));
    final before = records();
    await open(tester);
    expect(images.loads, 0);
    await tester.tap(find.byKey(const ValueKey((true, 5, 'same'))));
    await tester.pumpAndSettle();
    final detail = tester.widget<ComicPage>(find.byType(ComicPage));
    expect((detail.sourceKey, detail.id, detail.cover),
        ('nhentai', 'same', 'cover-visit'));
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览记录(2)'));
    await tester.pumpAndSettle();
    expect(find.byType(BrowsingHistoryPage), findsOneWidget);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史记录(1)'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(records(), before);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final rollback in [false, true]) {
    testWidgets(
        'panels observe only settled settings restore, rollback=$rollback',
        (tester) async {
      await open(tester);
      final resume = ReaderSettings.instance.deferNotifications();
      await tester.runAsync(() => settings.save(HistoryDisplayStyle.text));
      await tester.pump();
      expect(find.text(title), findsNothing);
      if (rollback) {
        await tester.runAsync(() => settings.save(HistoryDisplayStyle.cover));
      }
      resume();
      await flush(tester);
      expect(find.text(title), rollback ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'narrow large-text controls recover from failure and fit landscape',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await open(tester, fontScale: 1.6);
    final blocked = await tester
        .runAsync(() => Directory('${root.path}/settings').create());
    await choose(tester, '文字');
    expect(find.text('无法保存历史样式'), findsOneWidget);
    expect(settings.style, HistoryDisplayStyle.cover);
    expect(
        tester
            .widget<DropdownButtonFormField<HistoryDisplayStyle>>(
                find.byType(DropdownButtonFormField<HistoryDisplayStyle>))
            .initialValue,
        HistoryDisplayStyle.cover);
    await tester.runAsync(() => blocked!.delete());
    await choose(tester, '文字');
    expect(settings.style, HistoryDisplayStyle.text);
    expect(find.text('无法保存历史样式'), findsNothing);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(640, 320);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    ReaderSettings.instance.restored();
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty records and missing covers do not load an image',
      (tester) async {
    await tester.runAsync(() async {
      await histories.clearHistory();
      await histories.clearBrowsingHistory();
    });
    await open(tester);
    expect(find.text('暂无记录'), findsNWidgets(2));
    expect(images.loads, 0);
    await choose(tester, '文字');
    expect(find.text('暂无记录'), findsNWidgets(2));
    expect(images.loads, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'VideoLandscapeCard and VideoLandscapeListRow render without overflow',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 172,
          height: 180,
          child: VideoLandscapeCard(
            title: 'A very long video title to test ellipsis wrapping in card',
            coverUrl: '',
            subtitle: '32:15 · 2026',
            durationLabel: '32:15',
            onTap: () {},
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 104,
          child: VideoLandscapeListRow(
            title: 'History video title',
            coverUrl: '',
            badge: 'MissAV',
            trailingText: '2小时前',
            onTap: () {},
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
  });

  testWidgets('portrait and square video covers crop without stretching',
      (tester) async {
    appdata.settings[66] = '1';
    for (final shape in [(9, 16), (16, 16)]) {
      final url = 'https://video.example/cover-${shape.$1}x${shape.$2}.jpg';
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(shape.$1 * 80, shape.$2 * 80);
        picture.dispose();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        images.bytes = png!.buffer.asUint8List();
      });

      Future<void> expectUnstretchedCover() async {
        await flush(tester);
        final cover = find.byType(VideoCover);
        final frame = tester.getSize(cover);
        expect(frame.width / frame.height, closeTo(16 / 9, 0.001));
        final raw = tester
            .widgetList<RawImage>(
                find.descendant(of: cover, matching: find.byType(RawImage)))
            .toList();
        expect(raw, hasLength(1));
        expect(raw.single.fit, BoxFit.cover);
        expect(raw.single.image, isNotNull);
        expect(
            raw.single.image!.width,
            greaterThanOrEqualTo(
                (frame.width * tester.view.devicePixelRatio).round()));
        expect(raw.single.image!.width / raw.single.image!.height,
            closeTo(shape.$1 / shape.$2, 0.005));
        expect(tester.takeException(), isNull);
      }

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 172,
            height: 180,
            child: VideoLandscapeCard(
              title: 'Video',
              coverUrl: url,
              onTap: () {},
            ),
          ),
        ),
      ));
      await expectUnstretchedCover();

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 104,
            child: VideoLandscapeListRow(
              title: 'Video',
              coverUrl: url,
              onTap: () {},
            ),
          ),
        ),
      ));
      await expectUnstretchedCover();
    }
    await tester.pumpWidget(const SizedBox());
  });
}

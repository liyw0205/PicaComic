import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_enhancement_settings.dart';
import 'package:pica_comic/foundation/image_enhancer.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/foundation/reader_settings.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/image_enhancement_dialog.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Page extends ImageProvider<_Page> {
  _Page(this.image);
  final ui.Image image;
  int loads = 0;
  @override
  Future<_Page> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(_Page key, ImageDecoderCallback decode) {
    loads++;
    return OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image.clone())));
  }
}

class _Book extends CustomReadingData {
  _Book(this.pages)
      : super('book', 'Book', null, null, sourceKeyOverride: 'picacg');
  final List<_Page> pages;
  @override
  bool get downloaded => false;
  @override
  ImageProvider createImageProvider(int ep, int page, String url,
          {ImageTaskScope? taskScope}) =>
      pages[page];
}

ui.Image _image(int width, int height, Color color) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final settings = ReaderSettings.instance;
  const index = ImageEnhancementSettings.index;
  const enabled =
      ImageEnhancementSettings(enabled: true, sharpness: 0, contrast: 80);
  final logics = <ComicReadingPageLogic>[];

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reader-enhancement-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    for (final entry in root.listSync()) {
      await entry.delete(recursive: true);
    }
    appdata = Appdata();
    appdata.settings[22] = '${root.path}/downloads';
    appdata.settings[82] = '000000';
    SharedPreferences.setMockInitialValues({});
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
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test('enhancement inherits by book and source, persists and resets',
      () async {
    expect(
        ImageEnhancementSettings.decode(settings.get(index)).enabled, isFalse);
    await settings.save(index, enabled.encode());
    await settings.save(index, '', source: 's', book: 'b');
    expect(settings.get(index, source: 's', book: 'b'), '');
    expect(settings.get(index, source: 'other', book: 'b'), enabled.encode());
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(settings.get(index, source: 's', book: 'b'), '');
    expect(settings.get(index), enabled.encode());
    await settings.reset('s', 'b');
    expect(settings.get(index, source: 's', book: 'b'), enabled.encode());
    final exported = appdata.toJson();
    appdata = Appdata();
    await appdata.readDataFromJson(exported,
        importHistory: false, persist: false);
    expect(settings.get(index), enabled.encode());
  });

  test('legacy, malformed import and failed write keep effective settings',
      () async {
    final defaults = Appdata().settings;
    expect(
        SettingsSchema.decode(defaults.sublist(0, index), defaults)[index], '');
    final invalid = List<String>.from(defaults)..[index] = '{';
    expect(SettingsSchema.decode(invalid, defaults)[index], '');
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
    await settings.save(index, enabled.encode(), source: 's', book: 'b');
    final before = appdata.toJson();
    final damaged = appdata.toJson();
    (damaged['settings'] as List)[index] = '{';
    await expectLater(
        appdata.readDataFromJson(damaged, importHistory: false, persist: false),
        throwsFormatException);
    expect(appdata.toJson(), before);
    await File('${root.path}/settings').delete();
    await Directory('${root.path}/settings').create();
    await expectLater(settings.save(index, '', source: 's', book: 'b'),
        throwsA(isA<FileSystemException>()));
    expect(settings.get(index, source: 's', book: 'b'), enabled.encode());
    await expectLater(settings.save(index, '{'), throwsArgumentError);
  });

  Future<void> openDialog(WidgetTester tester,
      {required Future<void> Function(ImageEnhancementSettings) save,
      ImageInfo? preview,
      double fontScale = 1,
      ImageEnhancementSettings initial =
          const ImageEnhancementSettings()}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(fontScale)),
            child: child!),
        home: Builder(
            builder: (context) => Scaffold(
                body: IconButton(
                    icon: const Icon(Icons.tune),
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => ImageEnhancementDialog(
                            initial: initial,
                            onSave: save,
                            preview: preview)))))));
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
  }

  testWidgets('preview drafts cancel, compare and save without touching source',
      (tester) async {
    final image = _image(100, 400, const Color(0xff709060));
    final preview = ImageInfo(image: image);
    addTearDown(preview.dispose);
    final saved = <ImageEnhancementSettings>[];
    Future<void> save(ImageEnhancementSettings value) async => saved.add(value);
    await openDialog(tester, save: save, preview: preview);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('原图'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<RawImage>(find.byKey(const ValueKey('enhancement-preview')))
            .image!
            .isCloneOf(image),
        isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(appdata.settings[index], '');
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('enhancement-contrast'));
    await tester.ensureVisible(slider);
    await tester.drag(slider, const Offset(100, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved.single.enabled, isTrue);
    expect(saved.single.contrast, greaterThan(0));
    expect(appdata.settings[index], '');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'compact large-font preview keeps failed drafts for retry and reset',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var attempts = 0;
    await openDialog(tester, initial: enabled, fontScale: 1.5, save: (_) async {
      if (++attempts == 1) throw const FileSystemException('fixture');
    });
    expect(find.text('暂无预览'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('无法保存阅读设置'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byTooltip('恢复默认值'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    tester.view.physicalSize = const Size(640, 320);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'real enhancement covers six layouts, fit, zoom and translated pages',
      (tester) async {
    final image = _image(100, 150, const Color(0xff709060));
    addTearDown(image.dispose);
    final data = _Book(List.generate(12, (_) => _Page(image)));
    final page = ComicReadingPage(data, 4, 1);
    final initial = StateController.find<ComicReadingPageLogic>();
    initial.releaseImageTasks();
    initial.pageController.dispose();
    initial.scrollController.dispose();
    initial.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
    final logic = StateController.put(ComicReadingPageLogic(1, data, 4, () {}))
      ..urls = List.generate(12, (index) => 'page-$index')
      ..isLoading = false;
    logics.add(logic);
    await tester.pumpWidget(MaterialApp(
        home: StateBuilder<ComicReadingPageLogic>(
            builder: (logic) => Builder(
                builder: (context) => Stack(children: [
                      page.buildComicView(logic, context, data.id)
                    ])))));
    await tester.pumpAndSettle();
    final generation = logic.loadGeneration;
    var expected = await tester.runAsync(() async {
      final rendered = await ImageEnhancer.renderShader(image, enabled);
      final bytes = (await rendered.toByteData())!.buffer.asUint8List();
      rendered.dispose();
      return bytes;
    });

    Future<void> enhancedFrame() async {
      var matched = false;
      for (var attempt = 0; attempt < 20 && !matched; attempt++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
        final frames = tester
            .widgetList<RawImage>(find.byType(RawImage))
            .map((widget) => widget.image?.clone())
            .whereType<ui.Image>()
            .toList();
        matched = await tester.runAsync(() async {
              for (final frame in frames) {
                final bytes = (await frame.toByteData())!.buffer.asUint8List();
                if (listEquals(bytes, expected)) return true;
              }
              return false;
            }) ??
            false;
        for (final frame in frames) {
          frame.dispose();
        }
      }
      expect(matched, isTrue,
          reason: 'actual reader must paint enhanced pixels');
    }

    for (final mode in ['1', '2', '3', '4', '5', '6']) {
      await tester.runAsync(() async {
        await settings.save(9, mode, source: data.sourceKey, book: data.id);
        await settings.save(index, enabled.encode(),
            source: data.sourceKey, book: data.id);
      });
      await tester.pumpAndSettle();
      await enhancedFrame();
      expect(logic.index, 4);
      expect(logic.order, 1);
      expect(logic.loadGeneration, generation);
      expect(tester.takeException(), isNull);
    }
    await tester.runAsync(
        () => settings.save(9, '1', source: data.sourceKey, book: data.id));
    await tester.pumpAndSettle();
    final zoom = logic.photoViewControllers[4]!;
    expect(zoom.scale, closeTo(4, 0.001));
    for (final scale in [8, 1, 4]) {
      zoom.onDoubleClick!();
      await tester.pumpAndSettle();
      expect(zoom.scale, closeTo(scale, 0.001));
    }
    for (final fit in ['1', '2', '0']) {
      await tester.runAsync(
          () => settings.save(41, fit, source: data.sourceKey, book: data.id));
      await tester.pumpAndSettle();
      final controller = logic.photoViewControllers[4]!;
      expect(controller.getScaleWithFit, isNotNull);
      expect(controller.scale ?? controller.getInitialScale?.call(),
          closeTo(fit == '1' ? 8 : 4, 0.001));
    }
    final loads = data.pages.fold<int>(0, (total, page) => total + page.loads);
    await tester.runAsync(
        () => settings.save(index, '', source: data.sourceKey, book: data.id));
    await tester.pumpAndSettle();
    expect(data.pages.fold<int>(0, (total, page) => total + page.loads), loads);
    final translated = _image(100, 150, const Color(0xff406080));
    addTearDown(translated.dispose);
    final png = await tester
        .runAsync(() => translated.toByteData(format: ui.ImageByteFormat.png));
    expected = await tester.runAsync(() async {
      final rendered = await ImageEnhancer.renderShader(translated, enabled);
      final bytes = (await rendered.toByteData())!.buffer.asUint8List();
      rendered.dispose();
      return bytes;
    });
    logic.translatedImage = MemoryImage(png!.buffer.asUint8List());
    logic.translatedIndex = 3;
    await tester.runAsync(() => settings.save(index, enabled.encode(),
        source: data.sourceKey, book: data.id));
    await tester.pump();
    await enhancedFrame();
    await tester.pumpAndSettle();
    expect(logic.translatedIndex, 3);
    expect(logic.loadGeneration, generation);
    expect(data.pages.fold<int>(0, (total, page) => total + page.loads), loads);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/scrollable_list/src/item_positions_listener.dart';
import 'package:pica_comic/components/scrollable_list/src/item_positions_notifier.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/image_task_scope.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _PageImage extends ImageProvider<_PageImage> {
  _PageImage(this.image, {this.pending, this.fail = false});

  final ui.Image image;
  final Completer<void>? pending;
  final bool fail;
  int loads = 0;

  @override
  Future<_PageImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_PageImage key, ImageDecoderCallback decode) {
    loads++;
    return OneFrameImageStreamCompleter(() async {
      await pending?.future;
      if (fail) throw StateError('preview fixture');
      return ImageInfo(image: image.clone());
    }());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late ComicReadingPage page;
  late ComicReadingPageLogic logic;
  final images = <ui.Image>[];
  final scopes = <int, ImageTaskScope>{};
  late List<_PageImage> providers;

  setUp(() {
    appdata = Appdata();
    appdata.settings[9] = '4';
    page = ComicReadingPage(PicacgReadingData('Preview', 'preview', []), 1, 1);
    final initial = StateController.find<ComicReadingPageLogic>();
    initial.releaseImageTasks();
    initial.pageController.dispose();
    initial.scrollController.dispose();
    initial.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
    logic = StateController.put(
        ComicReadingPageLogic(1, page.readingData, 1, () {}));
  });

  tearDown(() async {
    logic.releaseImageTasks();
    await logic.readerImages.waitForIdle();
    logic.clearPhotoViewControllers();
    logic.pageController.dispose();
    logic.scrollController.dispose();
    logic.focusNode.dispose();
    StateController.remove<ComicReadingPageLogic>();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    for (final image in images) {
      image.dispose();
    }
    images.clear();
    scopes.clear();
  });

  Future<void> mount(WidgetTester tester,
      {int count = 2,
      bool originalVisible = true,
      int? failedPage,
      Completer<void>? pending,
      double textScale = 1}) async {
    providers = List.generate(count, (index) {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(index.isEven ? Colors.red : Colors.green, BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(20 + index, 40 + index);
      picture.dispose();
      images.add(image);
      return _PageImage(image, pending: pending, fail: failedPage == index);
    });
    logic.urls = List.generate(count, (index) => 'page-$index');
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!),
      home: Builder(builder: (context) {
        logic.readerImages.configure(
          context: context,
          imageCount: count,
          firstVisible: 0,
          visibleCount: count,
          preloadCount: 0,
          createProvider: (index, scope) {
            scopes[index] = scope;
            return providers[index];
          },
        );
        return Scaffold(
          body: originalVisible
              ? Row(children: [
                  for (var index = 0; index < count; index++)
                    Image(image: logic.readerImages.imageFor(index), width: 8),
                ])
              : const SizedBox(),
        );
      }),
    ));
    (logic.itemScrollListener as ItemPositionsNotifier).itemPositions.value = [
      for (var index = 0; index < count; index++)
        ItemPosition(
            index: index,
            itemLeadingEdge: index / count,
            itemTrailingEdge: (index + 1) / count),
    ];
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets(
      'visible previews reuse original images and select the right page',
      (tester) async {
    await mount(tester);
    final positions = logic.itemScrollListener as ItemPositionsNotifier;
    positions.itemPositions.value =
        positions.itemPositions.value.toList().reversed;
    final result = page.selectImage();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final dialog = find.byType(AlertDialog);
    final previews = tester
        .widgetList<RawImage>(
            find.descendant(of: dialog, matching: find.byType(RawImage)))
        .toList();
    expect(previews.map((preview) => preview.image?.width), [20, 21]);
    expect(providers.map((provider) => provider.loads), [1, 1]);
    expect(tester.getTopLeft(find.text('页码 1')).dy,
        lessThan(tester.getTopLeft(find.text('页码 2')).dy));
    await tester.tap(find.text('页码 2'));
    await tester.pumpAndSettle();
    expect(await result, 1);
    expect(scopes.values.every((scope) => !scope.isCancelled), isTrue);
    expect(providers.map((provider) => provider.loads), [1, 1]);
    await close(tester);
  });

  testWidgets('offscreen and stale positions are excluded before selection',
      (tester) async {
    await mount(tester, count: 4, originalVisible: false);
    (logic.itemScrollListener as ItemPositionsNotifier).itemPositions.value =
        const [
      ItemPosition(index: 0, itemLeadingEdge: -1, itemTrailingEdge: 0),
      ItemPosition(index: 1, itemLeadingEdge: -.1, itemTrailingEdge: .7),
      ItemPosition(index: 2, itemLeadingEdge: 1, itemTrailingEdge: 2),
      ItemPosition(index: 8, itemLeadingEdge: .7, itemTrailingEdge: 1),
    ];
    expect(await page.selectImage(), 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(providers.every((provider) => provider.loads == 0), isTrue);
    (logic.itemScrollListener as ItemPositionsNotifier).itemPositions.value =
        const [];
    expect(await page.selectImage(), isNull);
    await close(tester);
  });

  testWidgets('opening previews shares in-flight loads with the reader',
      (tester) async {
    final pending = Completer<void>();
    await mount(tester, pending: pending);
    final result = page.selectImage();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
    expect(providers.map((provider) => provider.loads), [1, 1]);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(scopes.values.every((scope) => !scope.isCancelled), isTrue);
    await close(tester);
  });

  testWidgets('failed preview keeps the page selectable', (tester) async {
    await mount(tester, failedPage: 1, originalVisible: false);
    final result = page.selectImage();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('页码 2'));
    await tester.pumpAndSettle();
    expect(await result, 1);
    await close(tester);
  });

  for (final invalidate in ['chapter', 'reload', 'reader']) {
    testWidgets('selection after $invalidate change is discarded',
        (tester) async {
      await mount(tester);
      final result = page.selectImage();
      await tester.pumpAndSettle();
      switch (invalidate) {
        case 'chapter':
          logic.order++;
        case 'reload':
          logic.resetPreloadState();
        case 'reader':
          StateController.remove<ComicReadingPageLogic>();
      }
      await tester.tap(find.text('页码 1'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      await close(tester);
    });
  }

  for (final size in [
    const Size(320, 568),
    const Size(568, 320),
    const Size(1280, 800),
  ]) {
    testWidgets('large-text selection remains scrollable at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await mount(tester, count: 12, originalVisible: false, textScale: 2);
      final result = page.selectImage();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('页码 12'), 200,
          scrollable: find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(Scrollable)));
      await tester
          .ensureVisible(find.byKey(const ValueKey('image-selection-11')));
      await tester.pumpAndSettle();
      expect(find.text('页码 12').hitTestable(), findsOneWidget);
      await tester.tap(find.text('页码 12'));
      await tester.pumpAndSettle();
      expect(await result, 11);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }
}

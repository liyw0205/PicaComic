import 'dart:async';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
import 'package:pica_comic/tools/translations.dart';

R34VideoBrief _video(int id, [String? title]) => R34VideoBrief(
    title: title ?? 'Video $id',
    cover: '',
    id: '$id/fixture',
    duration: '03:20',
    info: '720p');

class _Network extends Rule34VideoNetwork {
  _Network() : super.withLoader((_, __) async => const Res.error('Unused'));

  final lists = <(String, int, R34Sort, CancelToken?)>[];
  final searches = <(String, int, R34Sort, CancelToken?)>[];
  final categories = <(int, CancelToken?)>[];
  Future<Res<List<R34VideoBrief>>> Function(int, R34Sort)? listLoader;
  Future<Res<List<R34Category>>> Function(int)? categoryLoader;

  @override
  Future<Res<List<R34VideoBrief>>> getList(String path, int page,
      {R34Sort sort = R34Sort.latest, CancelToken? cancelToken}) async {
    lists.add((path, page, sort, cancelToken));
    return await listLoader?.call(page, sort) ?? Res([_video(1)], subData: 1);
  }

  @override
  Future<Res<List<R34VideoBrief>>> search(String keyword, int page,
      {R34Sort sort = R34Sort.latest, CancelToken? cancelToken}) async {
    searches.add((keyword, page, sort, cancelToken));
    return await listLoader?.call(page, sort) ?? Res([_video(2)], subData: 1);
  }

  @override
  Future<Res<List<R34Category>>> getCategories(int page,
      {CancelToken? cancelToken}) async {
    categories.add((page, cancelToken));
    return await categoryLoader?.call(page) ??
        const Res(
            [R34Category('Fixture category', '/categories/fixture/', '', '2')],
            subData: 1);
  }
}

void main() {
  AppTranslation.translations = const {};
  late _Network network;
  setUp(() => network = _Network());

  Future<void> open(WidgetTester tester, {String? keyword}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: R34VideoListPage(
        network: network,
        keyword: keyword,
        onOpenVideo: (_, __) {},
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('list sort cancels the old request and rejects late results',
      (tester) async {
    final pending = Completer<Res<List<R34VideoBrief>>>();
    network.listLoader = (_, sort) async => sort == R34Sort.latest
        ? await pending.future
        : Res([_video(3)], subData: 1);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: R34VideoListPage(network: network, onOpenVideo: (_, __) {})));
    await tester.pump();
    final oldToken = network.lists.single.$4!;
    await tester.tap(find.byKey(const Key('r34-sort')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('最高评分').last);
    await tester.pump();
    await tester.pump();
    expect(oldToken.isCancelled, isTrue);
    pending.complete(Res([_video(9, 'Stale result')], subData: 1));
    await tester.pumpAndSettle();
    expect(find.text('Video 3'), findsOneWidget);
    expect(find.text('Stale result'), findsNothing);
    expect(network.lists.last.$2, 1);
    expect(network.lists.last.$3, R34Sort.topRated);
  });

  testWidgets('failed pagination preserves items and retries the same page',
      (tester) async {
    var attempts = 0;
    network.listLoader = (page, _) async {
      if (page == 1) return Res([_video(1)], subData: 3);
      if (++attempts == 1) return const Res.error('Fixture pagination error');
      return Res([_video(1), _video(2)], subData: 2);
    };
    await open(tester);
    expect(find.byType(VideoBrowseShell<R34VideoBrief>), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-load-more')));
    await tester.pumpAndSettle();
    expect(find.text('Video 1'), findsOneWidget);
    expect(find.text('Fixture pagination error'), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(network.lists.map((request) => request.$2), [1, 2, 2]);
    expect(find.text('Video 1'), findsOneWidget);
    expect(find.text('Video 2'), findsOneWidget);
    expect(find.byKey(const Key('r34-load-more')), findsNothing);
  });

  testWidgets('empty pages terminate and repeated taps issue one request',
      (tester) async {
    final pending = Completer<Res<List<R34VideoBrief>>>();
    network.listLoader = (page, _) async =>
        page == 1 ? Res([_video(1)], subData: 10) : await pending.future;
    await open(tester);
    await tester.tap(find.byKey(const Key('r34-load-more')));
    await tester.tap(find.byKey(const Key('r34-load-more')));
    await tester.pump();
    expect(network.lists.map((request) => request.$2), [1, 2]);
    pending.complete(const Res([], subData: 10));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('r34-load-more')), findsNothing);
    expect(find.text('Video 1'), findsOneWidget);
  });

  testWidgets(
      'search routes keyword and sort without calling the list endpoint',
      (tester) async {
    await open(tester, keyword: 'fixture terms');
    expect(network.lists, isEmpty);
    expect(network.searches.single.$1, 'fixture terms');
    expect(network.searches.single.$2, 1);
    expect(find.text('Video 2'), findsOneWidget);
  });

  testWidgets('dispose cancels a request and ignores its late completion',
      (tester) async {
    final pending = Completer<Res<List<R34VideoBrief>>>();
    network.listLoader = (_, __) => pending.future;
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: R34VideoListPage(network: network, onOpenVideo: (_, __) {})));
    await tester.pump();
    final token = network.lists.single.$4!;
    await tester.pumpWidget(const SizedBox());
    expect(token.isCancelled, isTrue);
    pending.complete(Res([_video(1)], subData: 1));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh failure retains items and retry replaces the first page',
      (tester) async {
    var requests = 0;
    network.listLoader = (_, __) async {
      return switch (++requests) {
        1 => Res([_video(1)], subData: 1),
        2 => const Res.error('Fixture refresh error'),
        _ => Res([_video(2)], subData: 1),
      };
    };
    await open(tester);
    // Refresh icon is removed; pull-to-refresh drives the refresh path.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Video 1'), findsOneWidget);
    expect(find.text('Fixture refresh error'), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(network.lists.map((request) => request.$2), [1, 1, 1]);
    expect(find.text('Video 1'), findsNothing);
    expect(find.text('Video 2'), findsOneWidget);
  });

  testWidgets('source browse omits duplicate search and category actions',
      (tester) async {
    await open(tester);
    expect(find.byTooltip('搜索'), findsNothing);
    expect(find.byTooltip('分类'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('popular navigation menu uses its endpoint and initial sort',
      (tester) async {
    await open(tester);
    final latest = tester.getTopLeft(find.text('最新').first);
    final popular = tester.getTopLeft(find.text('热门'));
    final topRated = tester.getTopLeft(find.text('最高评分').first);
    expect(popular.dy, closeTo(latest.dy, 1));
    expect(topRated.dy, closeTo(latest.dy, 1));
    expect(popular.dx, greaterThan(latest.dx));
    expect(topRated.dx, greaterThan(popular.dx));
    await tester.tap(find.text('热门'));
    await tester.pumpAndSettle();
    // Switching section must stay in place (no pushed R34VideoListPage route).
    expect(find.byType(R34VideoListPage), findsOneWidget);
    await tester.pumpAndSettle();
    expect(network.lists.last.$1, Rule34VideoNetwork.popularPath);
    expect(network.lists.last.$3, R34Sort.mostViewed);
  });

  testWidgets('route pop cancels categories before reverse animation finishes',
      (tester) async {
    final pending = Completer<Res<List<R34Category>>>();
    network.categoryLoader = (_) => pending.future;
    await open(tester);
    final context = tester.element(find.byType(R34VideoListPage));
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) =>
            R34CategoryPage(network: network, onOpenVideo: (_, __) {}))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final token = network.categories.single.$2!;
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    expect(token.isCancelled, isTrue);
    pending.complete(const Res(
        [R34Category('Late category', '/categories/late/', '', '1')],
        subData: 1));
    await tester.pumpAndSettle();
    expect(find.text('Late category'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('initial errors retry without advancing and empty results stop',
      (tester) async {
    var requests = 0;
    network.listLoader = (_, __) async => ++requests == 1
        ? const Res.error('Fixture first page error')
        : const Res([], subData: 1);
    await open(tester);
    expect(find.text('Fixture first page error'), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(network.lists.map((request) => request.$2), [1, 1]);
    expect(find.byKey(const Key('r34-load-more')), findsNothing);
    expect(find.text('空'), findsOneWidget);
  });

  testWidgets('category selection opens its path and forwards video selection',
      (tester) async {
    R34VideoBrief? selected;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: R34CategoryPage(
          network: network, onOpenVideo: (_, video) => selected = video),
    ));
    await tester.pumpAndSettle();
    expect(network.categories.single.$1, 1);
    await tester.tap(find.text('Fixture category'));
    await tester.pumpAndSettle();
    expect(network.lists.single.$1, '/categories/fixture/');
    await tester.tap(find.text('Video 1'));
    expect(selected?.id, '1/fixture');
  });

  testWidgets('mobile long titles and enlarged text stay within bounds',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    network.listLoader = (_, __) async => Res([
          _video(1,
              'A very long video title with more words than fit on one line'),
          _video(2, 'Second video')
        ], subData: 1);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!),
        home: R34VideoListPage(network: network, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(find.text('Second video'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation is in-source section tabs above sort',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: R34VideoListPage(network: network, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byKey(const Key('r34-navigation-menu')), findsOneWidget);
    final gridTop = tester.getTopLeft(find.text('Video 1')).dy;
    await tester.ensureVisible(find.text('最高评分').first);
    await tester.tap(find.text('最高评分').first);
    await tester.pumpAndSettle();
    expect(network.lists.last.$1, Rule34VideoNetwork.topRatedPath);
    expect(tester.getTopLeft(find.text('Video 1')).dy, gridTop);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 1280.0]) {
    testWidgets(
        'filters overlay the grid and dismiss correctly at width $width',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await open(tester);
      expect(find.byKey(const Key('r34-sort')), findsOneWidget);
      expect(find.byTooltip('筛选'), findsNothing);
      final sortLabels = find.descendant(
          of: find.byType(GridView), matching: find.text('最高评分'));
      expect(sortLabels, findsNothing);
      final gridTop = tester.getTopLeft(find.text('Video 1')).dy;
      await tester.tap(find.byKey(const Key('r34-sort')));
      await tester.pumpAndSettle();
      expect(sortLabels, findsOneWidget);
      expect(tester.getTopLeft(find.text('Video 1')).dy, gridTop);
      final panel = tester.getRect(sortLabels);
      expect(panel.left, greaterThanOrEqualTo(0));
      expect(panel.right, lessThanOrEqualTo(width));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(sortLabels, findsNothing);
      expect(find.byType(R34VideoListPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('r34-sort')));
      await tester.pumpAndSettle();
      await tester.tap(sortLabels);
      await tester.pumpAndSettle();
      expect(network.lists.last.$3, R34Sort.topRated);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'navigation scrolls without moving global tabs or repeating titles',
      (tester) async {
    network.listLoader = (_, __) async =>
        Res(List.generate(30, (index) => _video(index + 1)), subData: 1);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Column(children: [
          const Text('Global sources'),
          Expanded(
              child:
                  R34VideoListPage(network: network, onOpenVideo: (_, __) {})),
        ])));
    await tester.pumpAndSettle();
    final global = tester.getTopLeft(find.text('Global sources'));
    expect(find.text('Rule34Video'), findsNothing);
    expect(find.byKey(const Key('r34-navigation-menu')).hitTestable(),
        findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Global sources')), global);
    expect(find.byKey(const Key('r34-navigation-menu')).hitTestable(),
        findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('r34-navigation-menu')).hitTestable(),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 800.0, 1280.0]) {
    testWidgets('cover renders at a stable 16:9 ratio for width $width',
        (tester) async {
      const url = 'https://rule34video.com/fixture-cover.jpg';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final image = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
        final picture = recorder.endRecording();
        try {
          return await picture.toImage(16, 9);
        } finally {
          picture.dispose();
        }
      });
      for (var w = 64; w <= 1600; w += 64) {
        final key = ResizeImage(CachedImageProvider(url),
            width: w, policy: ResizeImagePolicy.fit);
        PaintingBinding.instance.imageCache.putIfAbsent(
            key,
            () => OneFrameImageStreamCompleter(
                Future.value(ImageInfo(image: image!.clone()))));
      }
      network.listLoader = (_, __) async => const Res([
            R34VideoBrief(
                title: 'Video cover',
                cover: url,
                id: '1/fixture',
                duration: '03:20',
                info: '720p')
          ], subData: 1);
      await open(tester);
      final cover = find.byType(VideoCover);
      expect(cover, findsOneWidget);
      final size = tester.getSize(cover);
      expect(size.width / size.height, closeTo(16 / 9, 0.001));
      final provider =
          (tester.widget<VideoCover>(cover).image as CachedImageProvider);
      expect(provider.url, url);
      expect(provider.headers?['Referer'], '${Rule34VideoNetwork.baseUrl}/');
      final coverImages = tester
          .widgetList<Image>(
              find.descendant(of: cover, matching: find.byType(Image)))
          .toList();
      expect(coverImages, isNotEmpty);
      expect(coverImages.every((image) => image.fit == BoxFit.cover), isTrue);
      // VideoCover must decode at slot width (ResizeImage) rather than decoding
      // full-resolution covers into the bounded memory cache.
      expect(coverImages.every((image) => image.image is ResizeImage), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      // Drain any background retry timers triggered by eviction during teardown.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 30));
      }
    });
  }
}

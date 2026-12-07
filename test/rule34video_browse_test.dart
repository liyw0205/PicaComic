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
    await tester.tap(find.byKey(const Key('r34-refresh')));
    await tester.pumpAndSettle();
    expect(find.text('Video 1'), findsOneWidget);
    expect(find.text('Fixture refresh error'), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(network.lists.map((request) => request.$2), [1, 1, 1]);
    expect(find.text('Video 1'), findsNothing);
    expect(find.text('Video 2'), findsOneWidget);
  });

  testWidgets(
      'search control rejects blank input and navigates with trimmed terms',
      (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('r34-search-input')), '   ');
    await tester.tap(find.byKey(const Key('r34-search-submit')));
    await tester.pumpAndSettle();
    expect(network.searches, isEmpty);
    expect(find.byKey(const Key('r34-search-input')), findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('r34-search-input')), '  fixture terms  ');
    final submit = tester
        .widget<FilledButton>(find.byKey(const Key('r34-search-submit')))
        .onPressed!;
    await tester.tap(find.byKey(const Key('r34-search-submit')));
    submit();
    await tester.pumpAndSettle();
    expect(network.searches.single.$1, 'fixture terms');
    expect(find.text('Video 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('popular menu uses its endpoint and initial view sort',
      (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('浏览'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门').last);
    await tester.pumpAndSettle();
    expect(network.lists.last.$1, Rule34VideoNetwork.popularPath);
    expect(network.lists.last.$3, R34Sort.mostViewed);
  });

  testWidgets('route pop cancels categories before reverse animation finishes',
      (tester) async {
    final pending = Completer<Res<List<R34Category>>>();
    network.categoryLoader = (_) => pending.future;
    await open(tester);
    await tester.tap(find.byTooltip('分类'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final token = network.categories.single.$2!;
    await tester.tap(find.byTooltip('Back'));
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
      PaintingBinding.instance.imageCache.putIfAbsent(
          const CachedImageProvider(url),
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image!))));
      network.listLoader = (_, __) async => const Res([
            R34VideoBrief(
                title: 'Video cover',
                cover: url,
                id: '1/fixture',
                duration: '03:20',
                info: '720p')
          ], subData: 1);
      await open(tester);
      final cover = find.byType(AnimatedImage);
      expect(cover, findsOneWidget);
      final size = tester.getSize(cover);
      expect(size.width / size.height, closeTo(16 / 9, 0.001));
      final provider =
          (tester.widget<AnimatedImage>(cover).image as CachedImageProvider);
      expect(provider.url, url);
      expect(provider.headers?['Referer'], '${Rule34VideoNetwork.baseUrl}/');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
  }
}

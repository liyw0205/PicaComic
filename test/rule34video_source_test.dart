import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/rule34video.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/rule34video/browse_page.dart';
import 'package:pica_comic/pages/rule34video/playback.dart';
import 'package:pica_comic/pages/rule34video/video_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'rule34video_network_test.dart' show videoFixture;
import 'support/rule34video_player_fakes.dart';

class _SettingsData extends Appdata {
  @override
  Future<void> updateSettings([bool syncData = true]) async {}
}

const _brief = R34VideoBrief(
    title: 'Source fixture',
    cover: '',
    id: '42/fixture',
    duration: '1:23',
    info: '95%',
    hd: true);

const _card =
    '''<div class="item thumb"><a class="th" href="/video/42/fixture/">
<span class="thumb_title">Source fixture</span><span class="time">1:23</span>
</a></div>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Appdata oldData;
  late List<ComicSource> oldSources;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('r34-source-');
    App.dataPath = root.path;
    AppTranslation.translations = const {};
    const fontDirectory = String.fromEnvironment('R34_CAPTURE_FONT_DIR');
    if (fontDirectory.isNotEmpty) {
      for (final (family, name) in [
        ('Roboto', 'Roboto-Regular.ttf'),
        ('MaterialIcons', 'MaterialIcons-Regular.otf'),
      ]) {
        final loader = FontLoader(family)
          ..addFont(File('$fontDirectory/$name')
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)));
        await loader.load();
      }
    }
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    oldData = appdata;
    oldSources = ComicSource.sources;
    appdata = _SettingsData()..settings[82] = '000000';
    ComicSource.sources = [];
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    rule34video.invalidateRequests();
    appdata = oldData;
    ComicSource.sources = oldSources;
  });

  void activate() {
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
    ComicSource.sources = [rule34video];
  }

  test('source definition wires real video entry points without comic pages',
      () {
    expect(ComicSourceContract.validateDefinition(rule34video), isEmpty);
    // Sources registered after Rule34Video must not displace its own entry.
    expect(ComicSource.builtIn, contains(same(rule34video)));
    expect(rule34video.isBuiltIn, isTrue);
    expect(rule34video.account, isNotNull);
    expect(rule34video.favoriteData, isNotNull);
    expect(rule34video.favoriteData!.addOrDelFavorite, isNotNull);
    expect(rule34video.loadComicPages, isNull);
    expect(rule34video.loadComicInfo, isNull);
    expect(rule34video.explorePages.single.title, 'Rule34Video');
    expect(rule34video.categoryData!.key, rule34videoKey);
    expect(rule34video.searchPageData!.loadPage, isNotNull);
    expect(rule34video.searchPageData!.createSession, isNotNull);
    expect(rule34video.searchPageData!.enableLanguageFilter, isFalse);
    expect(_brief.subTitle, isEmpty);
    expect(rule34video.searchPageData!.searchOptions!.single.options.keys,
        R34Sort.values.map((sort) => sort.value));
  });

  test(
      'new and old installs leave Rule34Video disabled and preserve all six flags',
      () {
    final defaults = Appdata().settings;
    expect(appdata.appSettings.isComicSourceEnabled(rule34videoKey), isFalse);
    expect(defaults[67].split(','), isNot(contains(rule34videoKey)));
    expect(defaults[77].split(','), isNot(contains('Rule34Video')));
    for (var bits = 0; bits < 64; bits++) {
      final flags = bits.toRadixString(2).padLeft(6, '0');
      appdata.settings = SettingsSchema.decode(
          [
            ...defaults.take(rule34videoEnabledSettingIndex),
          ]..[82] = flags,
          defaults,
          strict: true);
      expect(appdata.appSettings.isComicSourceEnabled(rule34videoKey), isFalse);
      for (var index = 0; index < builtInSourceSettingsOrder.length; index++) {
        expect(
            appdata.appSettings
                .isComicSourceEnabled(builtInSourceSettingsOrder[index]),
            flags[index] == '1');
      }
      appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
      expect(appdata.settings[82], flags);
      appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
      expect(appdata.settings[82], flags);
    }
  });

  test(
      'invalid new flag falls back or fails strict validation; six slots stay strict',
      () {
    final defaults = Appdata().settings;
    final invalid = List.of(defaults)..[rule34videoEnabledSettingIndex] = 'yes';
    expect(
        SettingsSchema.decode(
            invalid, defaults)[rule34videoEnabledSettingIndex],
        '0');
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
    invalid[rule34videoEnabledSettingIndex] = '0';
    invalid[82] = '1111111';
    expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
        throwsFormatException);
  });

  test(
      'enable flag survives persistence and init without overwriting old flags',
      () async {
    activate();
    await File('${root.path}/settings')
        .writeAsString(jsonEncode(appdata.settings));
    final loaded = Appdata();
    appdata = loaded;
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.appSettings.isComicSourceEnabled(rule34videoKey), isTrue);
    expect(loaded.settings[82], '000000');
    await ComicSource.init();
    expect(ComicSource.sources, [rule34video]);
    loaded.appSettings.setComicSourceEnabled(rule34videoKey, false);
    await ComicSource.init();
    expect(ComicSource.sources, isEmpty);
  });

  testWidgets('registered builders return specialized pages and tiles',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      expect(rule34video.explorePages.single.overridePageBuilder!(context),
          isA<R34VideoListPage>());
      expect(rule34video.categoryData!.overridePageBuilder!(context),
          isA<R34CategoryPage>());
      expect(rule34video.comicPageBuilder!(context, _brief.id, _brief.cover),
          isA<R34VideoPage>());
      final linked = rule34video.comicPageBuilder!(
              context, 'https://rule34video.com/video/${_brief.id}/', null)
          as R34VideoPage;
      expect(linked.id, _brief.id);
      expect(rule34video.comicTileBuilderOverride!(context, _brief, null),
          isA<R34VideoTile>());
      expect(
          rule34video.searchPageData!.customResultsBuilder!(
              'fixture', ['rating'], const SliverToBoxAdapter()),
          isA<R34SearchResults>());
      return const SizedBox();
    })));
  });

  testWidgets(
      'source toggle adds explore, category and favorite entries then disables cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: const Scaffold(
            body: SingleChildScrollView(child: ComicSourceSettings()))));
    final switchFinder = find.descendant(
        of: find.byKey(const ValueKey('settings-built-in-source-rule34video')),
        matching: find.byType(Switch));
    expect(tester.widget<Switch>(switchFinder).value, isFalse);
    await tester.runAsync(() => tester.tap(switchFinder));
    for (var i = 0;
        i < 100 && !appdata.appSettings.explorePages.contains('Rule34Video');
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(ComicSource.sources, [rule34video]);
    expect(
        appdata.appSettings.explorePages
            .where((title) => title == 'Rule34Video'),
        hasLength(1));
    expect(
        appdata.appSettings.categoryPages.where((key) => key == rule34videoKey),
        hasLength(1));
    expect(appdata.appSettings.networkFavorites, contains(rule34videoKey));
    expect(appdata.settings[82], '000000');
    final client = Rule34VideoNetwork();
    await tester.runAsync(() => tester.tap(switchFinder));
    await tester.pumpAndSettle();
    expect(ComicSource.sources, isEmpty);
    expect(client.isAvailable, isFalse);
    expect(appdata.appSettings.explorePages, isNot(contains('Rule34Video')));
    expect(appdata.appSettings.categoryPages, isNot(contains(rule34videoKey)));
    expect(tester.takeException(), isNull);
  });

  test('disabled default client and search sessions never invoke a page loader',
      () async {
    final client = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, __) =>
            throw StateError('Disabled source reached network'));
    expect(
        (await client.getList(Rule34VideoNetwork.latestPath, 1)).error, isTrue);
    expect((await client.search('fixture', 1)).error, isTrue);
    expect((await client.getCategories(1)).error, isTrue);
    expect((await client.getVideo(_brief.id)).error, isTrue);
    expect(
        (await rule34video.searchPageData!.loadPage!('fixture', 1, [])).error,
        isTrue);
    expect(
        (await rule34video.searchPageData!.createSession!(0)('fixture', 1, []))
            .error,
        isTrue);
  });

  test('off-on reuse cancels old transport and cannot revive its response',
      () async {
    activate();
    final pending = Completer<Res<String>>();
    CancelToken? token;
    var calls = 0;
    final client = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, cancellation) {
      calls++;
      token = cancellation;
      return pending.future;
    });
    final loading = client.getVideo(_brief.id);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    ComicSource.sources.clear();
    activate();
    expect(token!.isCancelled, isTrue);
    expect(client.isAvailable, isFalse);
    pending.complete(const Res(videoFixture));
    expect((await loading).error, isTrue);
    expect((await client.getVideo(_brief.id)).error, isTrue);
    expect(calls, 1);
    expect(Rule34VideoNetwork().isAvailable, isTrue);
  });

  test(
      'init invalidates an in-flight request even when the singleton is re-added',
      () async {
    activate();
    final pending = Completer<Res<String>>();
    CancelToken? token;
    final client = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, cancellation) {
      token = cancellation;
      return pending.future;
    });
    final loading = client.search('fixture', 1);
    await ComicSource.init();
    expect(ComicSource.find(rule34videoKey), same(rule34video));
    expect(client.isAvailable, isFalse);
    expect(token!.isCancelled, isTrue);
    pending.complete(const Res('<div id="list_items">$_card</div>'));
    expect((await loading).error, isTrue);
  });

  test('same-key replacement rejects a successful old page', () async {
    activate();
    final pending = Completer<Res<String>>();
    final client = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, __) => pending.future);
    final loading = client.getCategories(1);
    ComicSource.sources = [
      ComicSource.named(
          name: 'replacement', key: rule34videoKey, filePath: 'fixture')
    ];
    pending.complete(const Res('<div id="list_items"></div>'));
    expect((await loading).error, isTrue);
  });

  testWidgets('deactivation removes loaded video tiles and cancels paging',
      (tester) async {
    activate();
    final pending = Completer<Res<String>>();
    final tokens = <CancelToken>[];
    var calls = 0;
    final network =
        Rule34VideoNetwork.forSource(rule34video, pageLoader: (_, token) {
      tokens.add(token!);
      return ++calls == 1
          ? Future.value(Res('<div id="list_items">$_card</div>'
              '<div class="pagination"><a href="/latest-updates/3/">Last</a></div>'))
          : pending.future;
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: R34VideoListPage(network: network, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(find.text(_brief.title), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-load-more')));
    await tester.pump();
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    await tester.pump();
    expect(tokens.last.isCancelled, isTrue);
    expect(find.text(_brief.title), findsNothing);
    pending.complete(const Res('<div id="list_items"></div>'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'search preserves its shared header through loading, failure and retry',
      (tester) async {
    var calls = 0;
    final network = Rule34VideoNetwork.withLoader((url, _) async {
      expect(url, contains('/search/fixture/'));
      expect(url, contains('sort_by=rating'));
      if (++calls == 1) return const Res.error('Fixture failure');
      return const Res('<div id="list_items">$_card</div>');
    });
    final key = GlobalKey();
    Widget page() => MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: R34SearchResults(
                key: key,
                keyword: 'fixture',
                sort: R34Sort.topRated,
                network: network,
                header: const SliverToBoxAdapter(
                    child: Text('Shared search header')))));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('Shared search header'), findsOneWidget);
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(find.text(_brief.title), findsOneWidget);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });

  test('disabling closes a streaming player but not local playback', () async {
    activate();
    final network = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, __) async => const Res(videoFixture));
    final platform = FakeR34Platform();
    final playback =
        R34Playback(id: _brief.id, network: network, platform: platform);
    await playback.load();
    expect(playback.value.isPlaying, isTrue);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    await playback.close();
    expect(playback.value.hasError, isTrue);
    expect(platform.disposed, [1]);
    playback.dispose();

    activate();
    final local = File('${root.path}/local.mp4');
    await local.writeAsBytes([1]);
    final localPlatform = FakeR34Platform();
    final localPlayback = R34Playback(
        id: _brief.id,
        localFile: local.path,
        network: Rule34VideoNetwork(),
        platform: localPlatform);
    await localPlayback.load();
    expect(localPlayback.isLocal, isTrue);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    expect(localPlayback.value.hasError, isFalse);
    expect(localPlayback.value.isPlaying, isTrue);
    await localPlayback.close();
    localPlayback.dispose();
  });

  testWidgets(
      'video tile preserves extra-menu IDs and does not call a stale menu',
      (tester) async {
    activate();
    String? selected;
    final client = Rule34VideoNetwork();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
          body: SizedBox(
              width: 320,
              height: 300,
              child: R34VideoTile(
                  video: _brief,
                  network: client,
                  addonMenuOptions: [
                    ComicTileMenuOption('Fixture command', Icons.bookmark,
                        (id) => selected = id)
                  ]))),
    ));
    await tester.longPress(find.text(_brief.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixture command'));
    await tester.pumpAndSettle();
    expect(selected, _brief.id);
    selected = null;
    await tester.longPress(find.text(_brief.title));
    await tester.pumpAndSettle();
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    await tester.tap(find.text('Fixture command'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(find.byType(SimpleDialog), findsNothing);
  });

  test(
      'deactivation during player metadata loading never creates a native player',
      () async {
    activate();
    final pending = Completer<Res<String>>();
    CancelToken? token;
    final client = Rule34VideoNetwork.forSource(rule34video,
        pageLoader: (_, cancellation) {
      token = cancellation;
      return pending.future;
    });
    final platform = FakeR34Platform();
    final player =
        R34Playback(id: _brief.id, network: client, platform: platform);
    final loading = player.load();
    for (var i = 0; i < 100 && token == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(token, isNotNull);
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, false);
    activate();
    pending.complete(const Res(videoFixture));
    await loading;
    expect(token!.isCancelled, isTrue);
    expect(player.value.hasError, isTrue);
    expect(platform.sources, isEmpty);
    await player.close();
    player.dispose();
  });

  for (final size in [
    const Size(320, 740),
    const Size(844, 390),
    const Size(1280, 800)
  ]) {
    testWidgets(
        'shared search video layout fits enlarged text at ${size.width}',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const url = 'https://rule34video.com/source-fixture-cover.jpg';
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
      final client =
          Rule34VideoNetwork.withLoader((_, __) async => const Res('''
<div id="list_items"><div class="item thumb"><a class="th" href="/video/42/fixture/">
<img class="thumb" src="$url"/><span class="thumb_title">Source fixture</span>
<span class="time">1:23</span><div class="quality"></div><span class="rating">95%</span>
</a></div></div>'''));
      await tester.pumpWidget(RepaintBoundary(
        key: const Key('source-capture'),
        child: MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!),
          home: Scaffold(
              body: R34SearchResults(
                  keyword: 'fixture',
                  sort: R34Sort.latest,
                  network: client,
                  header: const SliverToBoxAdapter(
                      child: Padding(
                          padding: EdgeInsets.all(8),
                          child: Text('Rule34Video'))))),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final cover = tester.getRect(find.byType(AnimatedImage));
      final title = tester.getRect(find.text(_brief.title));
      expect(cover.width / cover.height, closeTo(16 / 9, 0.001));
      expect(cover.bottom, lessThanOrEqualTo(title.top));
      expect(title.right, lessThanOrEqualTo(size.width));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('source-capture')));
      await tester.runAsync(() async {
        final frame = await boundary.toImage(pixelRatio: 1);
        try {
          final data =
              (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          // Sample the middle band of the cover, away from the top-left HD
          // badge and the bottom scrim/duration pill overlays.
          for (final point in [
            Offset(cover.left + cover.width * 0.25,
                cover.top + cover.height * 0.5),
            cover.center,
            Offset(cover.left + cover.width * 0.75,
                cover.top + cover.height * 0.5),
          ]) {
            final offset =
                (point.dy.floor() * frame.width + point.dx.floor()) * 4;
            expect(data.getUint8(offset), greaterThan(200));
            expect(data.getUint8(offset + 1), lessThan(100));
          }
          const captureDir = String.fromEnvironment('R34_SOURCE_CAPTURE_DIR');
          if (captureDir.isNotEmpty) {
            final png =
                (await frame.toByteData(format: ui.ImageByteFormat.png))!;
            final file =
                File('$captureDir/r34-source-${size.width.toInt()}.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(png.buffer.asUint8List());
          }
        } finally {
          frame.dispose();
        }
      });
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    });
  }
}

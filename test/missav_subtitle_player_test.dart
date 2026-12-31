import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/subtitle.dart';
import 'package:pica_comic/network/missav/subtitle_cache.dart';
import 'package:pica_comic/network/missav/subtitle_translation.dart';
import 'package:pica_comic/pages/missav/player_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/missav_webview_fixture.dart';

class _SessionSource extends ComicSource {
  _SessionSource()
      : super.named(
            name: 'MissAV',
            key: missavKey,
            filePath: 'built-in',
            account: AccountConfig.named(logout: () {}));
  @override
  Future<void> saveData() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory temp;
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late InAppWebViewPlatform? previousPlatform;
  late MissAvTestWebViewPlatform platform;
  late MissAvNetwork network;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('pica_subtitle_player_');
    App.dataPath = temp.path;
  });

  tearDownAll(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SecretStoreRegistry.configure(MemorySecretStore());
    previousData = appdata;
    previousSources = ComicSource.sources;
    previousPlatform = InAppWebViewPlatform.instance;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    final source = _SessionSource();
    ComicSource.sources = [source];
    network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options),
        browserSessions: MissAvBrowserSessions());
    platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
  });

  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    if (previousPlatform != null)
      InAppWebViewPlatform.instance = previousPlatform;
  });

  Future<void> pumpPlayer(WidgetTester tester, String id) async {
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn/$id',
      'initialized': true,
      'ready': true,
      'paused': true,
      'currentTime': 0.5,
      'duration': 100,
    };
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvPlayerPage(
            video: MissAvVideo(
                brief: MissAvVideoBrief(id: id, title: 'Player', cover: ''),
                url: 'https://missav.ai/cn/$id'),
            network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // The cache/config reads are real file/secret I/O, not fake timers. Each
    // await resumes in the fake zone, so alternate real time with pumps.
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
  }

  testWidgets('cached source subtitle loads automatically at player start',
      (tester) async {
    await tester.runAsync(() => MissAvSubtitleCache('${temp.path}/subtitles')
        .save(
            'missav:SSIS-001',
            MissAvSubtitleCacheRecord(
                name: 'English',
                original: const [MissAvSubtitleCue(0, 1000, 'Cached source')],
                updatedAt: DateTime.now())));
    final probeCache = MissAvSubtitleCache.forAppData();
    expect(probeCache, isNotNull);
    final probeRecord = await tester.runAsync(
        () => probeCache!.load('missav:SSIS-001'));
    expect(probeRecord?.original.single.text, 'Cached source');
    await pumpPlayer(tester, 'SSIS-001');
    expect(find.text('Cached source'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('matching cached translation replaces the source at player start',
      (tester) async {
    const config = TranslationConfig(
        'https://example.test/v1', 'model', 'key', '简体中文');
    final digest = subtitleTranslationDigest(config);
    await tester.runAsync(() async {
      await config.save();
      await MissAvSubtitleCache('${temp.path}/subtitles').save(
          'missav:SSIS-002',
          MissAvSubtitleCacheRecord(
              name: 'English',
              language: 'en',
              original: const [MissAvSubtitleCue(0, 1000, 'Hello')],
              translated: const [MissAvSubtitleCue(0, 1000, '你好')],
              translationDigest: digest,
              translationTarget: config.target,
              updatedAt: DateTime.now()));
    });
    await pumpPlayer(tester, 'SSIS-002');
    expect(find.text('你好'), findsOneWidget);
    expect(find.text('Hello'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/missav/player_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _Controller extends PlatformInAppWebViewController {
  _Controller()
      : super.implementation(
            const PlatformInAppWebViewControllerCreationParams(id: 1));
  Map<String, Object?> snapshot = {'pending': true};
  final requests = <Map<String, dynamic>>[];
  @override
  Future<dynamic> evaluateJavascript(
          {required String source, ContentWorld? contentWorld}) async =>
      jsonEncode(snapshot);
  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript(
      {required String functionBody,
      Map<String, dynamic> arguments = const {},
      ContentWorld? contentWorld}) async {
    requests.add(arguments);
    return CallAsyncJavaScriptResult(value: {
      'url': arguments['url'],
      'status': 200,
      'body': '<meta property="og:title" content="Browser detail">',
    });
  }

  @override
  void dispose({bool isKeepAlive = false}) {}
}

class _Platform extends InAppWebViewPlatform {
  final controller = _Controller();
  int creations = 0;
  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
          PlatformInAppWebViewWidgetCreationParams params) =>
      _PlatformWidget(params, this);
}

class _PlatformWidget extends PlatformInAppWebViewWidget {
  _PlatformWidget(super.params, this.platform) : super.implementation();
  final _Platform platform;
  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      InAppWebViewController.fromPlatform(platform: controller) as T;
  @override
  Widget build(BuildContext context) =>
      _View(params: params, platform: platform);
  @override
  void dispose() {}
}

class _View extends StatefulWidget {
  const _View({required this.params, required this.platform});
  final PlatformInAppWebViewWidgetCreationParams params;
  final _Platform platform;
  @override
  State<_View> createState() => _ViewState();
}

class _ViewState extends State<_View> {
  @override
  void initState() {
    super.initState();
    widget.platform.creations++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.params.onWebViewCreated?.call(
            widget.params.controllerFromPlatform!(widget.platform.controller));
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      const SizedBox(key: Key('fixture-browser'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late InAppWebViewPlatform? previousPlatform;
  late _Platform platform;
  late MissAvNetwork network;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    previousPlatform = InAppWebViewPlatform.instance;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    final source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
    network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options),
        browserSessions: MissAvBrowserSessions());
    platform = _Platform();
    InAppWebViewPlatform.instance = platform;
  });
  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
    if (previousPlatform != null)
      InAppWebViewPlatform.instance = previousPlatform;
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: MissAvBrowseBody(
                path: '/cn', rendered: true, network: network))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  Future<void> poll(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pump();
    }
  }

  testWidgets('verification stays in the same interactive browser and recovers',
      (tester) async {
    platform.controller.snapshot = {
      'challenge': true,
      'url': 'https://missav.ai/cn'
    };
    await open(tester);
    await poll(tester, 5);
    final shield = find.ancestor(
        of: find.byKey(const Key('fixture-browser')),
        matching: find.byType(IgnorePointer));
    expect(tester.widget<IgnorePointer>(shield.first).ignoring, isFalse);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    expect(platform.creations, 1);
    await poll(tester, 40);
    expect(find.text('页面数据加载超时'), findsNothing);
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn',
      'ready': 'interactive',
      'cards': 0,
      'sdkReady': true,
      'html': '',
      'more': false
    };
    await poll(tester, 1);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 8);
    expect(find.text('没有结果'), findsOneWidget);
    expect(platform.creations, 1);
    expect(tester.widget<IgnorePointer>(shield.first).ignoring, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'gateway failure is reported directly without a verification loop',
      (tester) async {
    platform.controller.snapshot = {'error': 'HTTP 502'};
    await open(tester);
    await poll(tester, 2);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('first detail request executes in the rendered list browser',
      (tester) async {
    platform.controller.snapshot = {
      'url': 'https://missav.ai/cn',
      'ready': 'interactive',
      'cards': 0,
      'sdkReady': true,
      'html': '',
      'more': false
    };
    await open(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await poll(tester, 4);
    final result = await network.getDetail('ssis-001');
    expect(result.error, isFalse);
    expect(result.data.brief.title, 'Browser detail');
    expect(platform.controller.requests, hasLength(1));
    expect(platform.controller.requests.single['method'], 'GET');
    expect(platform.controller.requests.single['url'],
        'https://missav.ai/cn/ssis-001');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  Future<void> openPlayer(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: MissAvPlayerPage(
            video: const MissAvVideo(
                brief: MissAvVideoBrief(
                    id: 'ssis-001', title: 'Fixture', cover: ''),
                url: 'https://missav.ai/cn/ssis-001'),
            network: network)));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  testWidgets('player verification keeps its browser and exposes it to input',
      (tester) async {
    platform.controller.snapshot = {'challenge': true};
    await openPlayer(tester);
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    expect(platform.creations, 1);
    platform.controller.snapshot = {'initialized': true, 'ready': false};
    await poll(tester, 4);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(platform.creations, 1);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('player 502 is an HTTP failure, not a verification prompt',
      (tester) async {
    platform.controller.snapshot = {'error': 'HTTP 502'};
    await openPlayer(tester);
    await poll(tester, 2);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

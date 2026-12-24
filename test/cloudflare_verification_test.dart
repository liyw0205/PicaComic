import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' hide Cookie;
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pica_comic/tools/translations.dart';

import 'cloudflare_verification_regression.dart' as browser;
import 'support/missav_webview_fixture.dart';

class _SessionAdapter implements HttpClientAdapter {
  _SessionAdapter(this.status, {this.challenge = false});
  final int status;
  final bool challenge;
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    request = options;
    return ResponseBody.fromString(
        '<html><body>Video detail</body></html>', status,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
          if (challenge) 'cf-mitigated': ['challenge'],
        });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  final uri = Uri.parse('https://missav.ai/ja/new-releases?page=1');
  group('fresh Cloudflare session confirmation', () {
    test('browser-verified page closes via WebView session without Dio probe',
        () async {
      final withClearance = await verifiedCloudflareCookies(
        uri: uri,
        readCookies: () async => [Cookie('cf_clearance', 'old-clearance')],
        isVerifiedPage: () async => true,
        allowWithoutClearance: true,
      );
      expect(withClearance, hasLength(1));
      final withoutClearance = await verifiedCloudflareCookies(
        uri: uri,
        readCookies: () async => [],
        isVerifiedPage: () async => true,
        allowWithoutClearance: true,
      );
      expect(withoutClearance, isEmpty);
    });

    test('unverified challenge page never closes even with old clearance',
        () async {
      final cookies = await verifiedCloudflareCookies(
        uri: uri,
        readCookies: () async => [Cookie('cf_clearance', 'old-clearance')],
        isVerifiedPage: () async => false,
      );
      expect(cookies, isNull);
    });
    test(
        'challenge error retains the effective request UA after stringification',
        () async {
      SharedPreferences.setMockInitialValues({});
      final dio = Dio()
        ..httpClientAdapter = _SessionAdapter(403, challenge: true)
        ..interceptors.add(CloudflareInterceptor());
      try {
        await dio.getUri(uri,
            options: Options(headers: {'User-Agent': 'detail-UA'}));
        fail('Expected a challenge');
      } on CloudflareException catch (error) {
        final restored = CloudflareException.fromString(error.toString());
        expect(restored?.requestOptions.headers['User-Agent'], 'detail-UA');
        expect(restored?.requestOptions.uri, uri);
      } finally {
        dio.close(force: true);
      }
    });
    test(
        'verified UA is reused when the server did not issue a clearance cookie',
        () async {
      SharedPreferences.setMockInitialValues({});
      final uaUri = Uri.parse('https://ua-cache.example.test/videos/1');
      await saveCloudflareUserAgent(uaUri, 'verified-UA');
      final adapter = _SessionAdapter(200);
      final dio = Dio()
        ..httpClientAdapter = adapter
        ..interceptors.add(CloudflareInterceptor());
      try {
        await dio.getUri(uaUri,
            options: Options(headers: {'User-Agent': 'old-UA'}));
        expect(adapter.request?.headers['User-Agent'], 'verified-UA');
      } finally {
        dio.close(force: true);
      }
    });
  });
  testWidgets(
      'WebView completion accepts a fresh wrapper and rejects disposed view',
      (tester) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MissAvTestWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
    addTearDown(() {
      if (previous != null) InAppWebViewPlatform.instance = previous;
    });
    InAppWebViewController? created;
    InAppWebViewController? completed;
    await tester.pumpWidget(MaterialApp(
        home: AppWebview(
      initialUrl: uri.toString(),
      cacheEnabled: false,
      showBrowserActions: false,
      showRefreshButton: true,
      onStarted: (controller) => created = controller,
      onLoadStop: (controller) => completed = controller,
    )));
    await tester.pump();
    await tester.pump();
    final view =
        tester.widget<InAppWebView>(find.byType(InAppWebView)).platform.params;
    final wrapper =
        InAppWebViewController.fromPlatform(platform: platform.controller);
    expect(identical(created, wrapper), isFalse);
    view.onLoadStop!(wrapper, WebUri(uri.toString()));
    expect(identical(completed, created), isTrue,
        reason: 'plugin callback wrappers may differ for the same native view');
    expect(view.initialSettings?.cacheEnabled, isFalse);
    expect(view.initialSettings?.cacheMode, CacheMode.LOAD_NO_CACHE);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    completed = null;
    view.onLoadStop!(wrapper, WebUri(uri.toString()));
    expect(completed, isNull,
        reason: 'late callbacks from a disposed view are ignored');
  });
  group('Cloudflare browser completion', () {
    for (var i = 0; i < browser.browserCases.length; i++) {
      final index = i;
      test(browser.browserCases[index].name, () {
        final engine = FlutterQjs();
        try {
          final result = engine.evaluate(
              browser.browserFixture(index, cloudflareVerificationScript(uri)));
          expect(result, browser.browserCases[index].expected);
        } finally {
          engine.close();
          engine.port.close();
        }
      });
    }
    for (var i = 0; i < browser.documentCases.length; i++) {
      final index = i;
      test(browser.documentCases[index].name, () {
        final engine = FlutterQjs();
        try {
          final result = engine.evaluate(browser.documentFixture(
              index, cloudflareVerificationScript(uri)));
          expect(result, browser.documentCases[index].expected);
        } finally {
          engine.close();
          engine.port.close();
        }
      });
    }

    test('normalizes mobile and desktop boolean results', () {
      expect(isCloudflareVerificationResult(true), isTrue);
      expect(isCloudflareVerificationResult('true'), isTrue);
      for (final value in [false, 'false', null, '', 1]) {
        expect(isCloudflareVerificationResult(value), isFalse);
      }
    });
    test('ignores stale stage but blocks a visible active challenge', () {
      final engine = FlutterQjs();
      try {
        final script = cloudflareVerificationScript(uri);
        expect(
            engine.evaluate(browser.stageFixture(script,
                visible: false, text: 'Verifying')),
            isTrue);
        expect(
            engine.evaluate(
                browser.stageFixture(script, visible: true, text: '')),
            isTrue);
        expect(
            engine.evaluate(
                browser.stageFixture(script, visible: true, text: 'Verifying')),
            isFalse);
      } finally {
        engine.close();
        engine.port.close();
      }
    });

    test('JSON API document is verified only after the challenge clears', () {
      final engine = FlutterQjs();
      try {
        final api = Uri.parse(
            'https://api.iwara.tv/videos?page=0&limit=32&sort=date&rating=all');
        final script = cloudflareVerificationScript(api);
        String fixture({required int status, required String text}) => '''
(() => {
  const location = {origin: ${jsonEncode(api.origin)}};
  const window = {};
  const performance = {getEntriesByType: () => [{
    responseStart: 100, domInteractive: 200, responseStatus: $status
  }]};
  const document = {
    readyState: 'complete',
    contentType: 'application/json',
    title: '',
    body: {innerText: ${jsonEncode(text)}},
    querySelector: () => null
  };
  return ($script);
})()''';
        expect(engine.evaluate(fixture(status: 200, text: '{"results":[]}')),
            isTrue);
        expect(engine.evaluate(fixture(status: 403, text: '{"results":[]}')),
            isFalse);
        expect(
            engine.evaluate(fixture(status: 200, text: 'not json')), isFalse);
      } finally {
        engine.close();
        engine.port.close();
      }
    });
  });

  group('Cloudflare route ownership', () {
    late GlobalKey<NavigatorState> mainNavigator;
    late GlobalKey<NavigatorState>? previousMainNavigator;

    setUp(() {
      previousMainNavigator = App.mainNavigatorKey;
      mainNavigator = GlobalKey<NavigatorState>();
      App.mainNavigatorKey = mainNavigator;
    });
    tearDown(() => App.mainNavigatorKey = previousMainNavigator);

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        home: Navigator(
          key: mainNavigator,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Home'))),
        ),
      ));
      mainNavigator.currentState!.push<void>(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Video list'))));
      await tester.pumpAndSettle();
    }

    testWidgets('returns to the original native page and retries once',
        (tester) async {
      await open(tester);
      final route = AppPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Verification')));
      final coordinator = CloudflareVerificationCoordinator();
      var verified = false;
      var retries = 0;
      final pending = coordinator.run(uri, () async {
        await App.navigatorKey.currentState!.push(route);
        return verified;
      }, onVerified: () => retries++);
      await tester.pumpAndSettle();
      expect(find.text('Verification'), findsOneWidget);
      verified = true;
      App.closeRoute(route);
      App.closeRoute(route);
      await tester.pumpAndSettle();
      expect(await pending, isTrue);
      expect(retries, 1);
      expect(find.text('Video list'), findsOneWidget);
      expect(mainNavigator.currentState!.canPop(), isTrue);
      expect(App.navigatorKey.currentState!.canPop(), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not pop a newer dialog while closing verification',
        (tester) async {
      await open(tester);
      final root = App.navigatorKey.currentState!;
      final route = AppPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Verification')));
      final pending = root.push(route);
      await tester.pumpAndSettle();
      final dialog = showDialog<void>(
          context: root.context,
          builder: (_) => const AlertDialog(content: Text('Other dialog')));
      await tester.pumpAndSettle();
      App.closeRoute(route);
      await tester.pumpAndSettle();
      await pending;
      expect(find.text('Other dialog'), findsOneWidget);
      expect(find.text('Verification'), findsNothing);
      root.pop();
      await tester.pumpAndSettle();
      await dialog;
      expect(find.text('Video list'), findsOneWidget);
      expect(mainNavigator.currentState!.canPop(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('manual cancellation does not retry or close the native page',
        (tester) async {
      await open(tester);
      final route = AppPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Verification')));
      var retries = 0;
      final pending = CloudflareVerificationCoordinator().run(uri, () async {
        await App.navigatorKey.currentState!.push(route);
        return false;
      }, onVerified: () => retries++);
      await tester.pumpAndSettle();
      App.navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(await pending, isFalse);
      App.closeRoute(route);
      await tester.pumpAndSettle();
      expect(retries, 0);
      expect(find.text('Video list'), findsOneWidget);
      expect(mainNavigator.currentState!.canPop(), isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/network/cloudflare_session.dart';

import 'cloudflare_verification_regression.dart' as browser;

void main() {
  final uri = Uri.parse('https://missav.ai/ja/new-releases?page=1');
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
        expect(engine.evaluate(fixture(status: 200, text: 'not json')),
            isFalse);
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

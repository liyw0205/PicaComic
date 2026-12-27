import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/site_icon_cache.dart';
import 'package:pica_comic/tools/translations.dart';

final _pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUpAll(() {
    AppTranslation.translations = const {};
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('site-icons-');
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test('icon validation accepts real image bytes and rejects HTML/JSON pages',
      () {
    expect(SiteIconCache.isValidIconBytes(_pngBytes), isTrue);
    expect(
        SiteIconCache.isValidIconBytes(utf8.encode(
            '<!DOCTYPE html><html><body>Just a moment...</body></html>')),
        isFalse);
    expect(
        SiteIconCache.isValidIconBytes(utf8.encode('{"error":"cloudflare"}')),
        isFalse);
    expect(SiteIconCache.isValidIconBytes(List<int>.filled(128, 0)), isFalse);
  });

  test(
      'valid favicon is cached on disk and invalid error pages are never cached',
      () async {
    var calls = 0;
    final cacheDir = Directory('${root.path}/site_icons');
    final cache = SiteIconCache(
      cacheDirectory: cacheDir,
      httpGet: (uri, token) async {
        calls++;
        return SiteIconHttpResponse(statusCode: 200, bytes: _pngBytes);
      },
    );
    final origin = 'https://example-cdn.test';
    final first = await cache.load(origin);
    expect(first, isNotNull);
    expect(calls, 1);
    final files = root
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.contains('site_icons'))
        .toList();
    expect(files, hasLength(1));

    final secondCache = SiteIconCache(
      cacheDirectory: cacheDir,
      httpGet: (uri, token) async =>
          throw StateError('Network must not be used for cached icon'),
    );
    final cached = await secondCache.load(origin);
    expect(cached, first);

    var badCalls = 0;
    final badCache = SiteIconCache(
      cacheDirectory: Directory('${root.path}/bad-cache'),
      httpGet: (uri, token) async {
        badCalls++;
        if (uri.path == '/') {
          return SiteIconHttpResponse(
              statusCode: 200,
              bytes: utf8.encode('<html><body>no icon link here</body></html>'),
              contentType: 'text/html');
        }
        return SiteIconHttpResponse(
            statusCode: 403,
            bytes: utf8.encode('<html>Cloudflare challenge</html>'),
            contentType: 'text/html');
      },
    );
    final badOrigin = 'https://cf-blocked.test';
    expect(await badCache.load(badOrigin), isNull);
    expect(badCalls, greaterThanOrEqualTo(1));
    final badDir = Directory('${root.path}/bad-cache');
    final saved = badDir.existsSync()
        ? badDir.listSync().whereType<File>().toList()
        : <File>[];
    expect(saved, isEmpty);
  });

  test('falls back to homepage icon link when favicon.ico is an error page',
      () async {
    final requested = <Uri>[];
    final cacheDir = Directory('${root.path}/site_icons');
    final cache = SiteIconCache(
      cacheDirectory: cacheDir,
      httpGet: (uri, token) async {
        requested.add(uri);
        if (uri.path == '/favicon.ico') {
          return SiteIconHttpResponse(
              statusCode: 200,
              bytes: utf8.encode('<html>redirect page</html>'),
              contentType: 'text/html');
        }
        if (uri.path == '/') {
          return SiteIconHttpResponse(
              statusCode: 200,
              bytes: utf8.encode(
                  '<html><head><link rel="icon" type="image/png" href="/assets/icon.png"></head></html>'),
              contentType: 'text/html');
        }
        return SiteIconHttpResponse(statusCode: 200, bytes: _pngBytes);
      },
    );
    final bytes = await cache.load('https://icons.example.test');
    expect(bytes, isNotNull);
    expect(requested.map((u) => u.path),
        containsAll(['/favicon.ico', '/', '/assets/icon.png']));
  });

  testWidgets('cloudflare edge buttons paginate and follow page source scope',
      (tester) async {
    final center = CloudflareChallengeCenter.instance;
    final origins = <String>[
      for (var i = 0; i < 12; i++) 'https://site$i.example.test'
    ];
    final hanimeOrigin = 'https://hanime1.me';
    addTearDown(() {
      for (final origin in [...origins, hanimeOrigin]) {
        center.complete(origin);
      }
      center.setScope(CloudflareScope.none);
    });
    for (final origin in origins) {
      center.enqueue(CloudflareException('$origin/video'));
    }
    center.enqueue(CloudflareException('$hanimeOrigin/watch?v=1'));

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const OverlayWidget(Scaffold(body: Text('body'))),
    ));
    await tester.pumpAndSettle();

    // Aggregate all challenges in scope (hanime also allowed via all scope).
    center.setScope(const CloudflareScope.all());
    await tester.pumpAndSettle();

    final indicator = find.byKey(const Key('cloudflare-edge-page-indicator'));
    expect(indicator, findsOneWidget);
    expect(find.text('1/4'), findsOneWidget);
    expect(find.byKey(ValueKey('cloudflare-edge-$hanimeOrigin')), findsNothing);

    await tester.tap(find.byKey(const Key('cloudflare-edge-next')));
    await tester.pumpAndSettle();
    expect(find.text('2/4'), findsOneWidget);

    // Switching page scope hides other pages' challenges and resets to page 1.
    center.setScope(const CloudflareScope.sources({'hanime'}));
    await tester.pumpAndSettle();
    expect(indicator, findsNothing);
    expect(
        find.byKey(ValueKey('cloudflare-edge-$hanimeOrigin')), findsOneWidget);
    for (final origin in origins) {
      expect(find.byKey(ValueKey('cloudflare-edge-$origin')), findsNothing);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

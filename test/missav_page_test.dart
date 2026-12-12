import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/pages/missav/browse_page.dart';
import 'package:pica_comic/pages/missav/video_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter(this.respond);
  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      respond(options);
  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late ComicSource source;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
  });

  tearDown(() {
    ComicSource.sources = previousSources;
    appdata = previousData;
  });

  testWidgets(
      'native detail displays metadata and unauthenticated favorite action',
      (tester) async {
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              return ResponseBody.fromString('''
            <meta property="og:title" content="Fixture title">
            <div x-data="{ url: '/api/items/item-123/view' }"></div>
          ''', 200);
            }
            return ResponseBody.fromString(
                jsonEncode({'result': 'ok', 'user': null, 'saved': false}),
                200);
          }));

    await tester.pumpWidget(MaterialApp(
        home: MissAvVideoPage(
            id: 'https://missav.ai/dm26/en/ssis-001', network: network)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('Fixture title'), findsOneWidget);
    expect(find.text('登录收藏'), findsOneWidget);
    expect(find.byKey(const Key('missav-play')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('browse reports a disabled source instead of a permanent spinner',
      (tester) async {
    appdata.appSettings.setComicSourceEnabled(missavKey, false);
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter(
              (_) => throw StateError('request must not start')));

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MissAvBrowseBody(path: '/en/saved', network: network))));
    await tester.pump();
    await tester.pump();

    expect(find.text('漫画源已关闭或已变更'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('login reloads a detail that previously required authentication',
      (tester) async {
    var authenticated = false;
    var detailRequests = 0;
    source = ComicSource.named(
        name: 'MissAV',
        key: missavKey,
        filePath: 'built-in',
        account: AccountConfig.named(logout: () {}, loginActions: [
          AccountLoginAction(
              title: 'Login', onLogin: (_) async => authenticated = true),
        ]));
    ComicSource.sources = [source];
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              detailRequests++;
              return ResponseBody.fromString(
                  authenticated
                      ? '''<meta property="og:title" content="Authenticated detail">
                        <div x-data="{ url: '/api/items/item-123/view' }"></div>'''
                      : 'Unauthorized',
                  authenticated ? 200 : 401);
            }
            return ResponseBody.fromString(
                jsonEncode({'user': <String, Object?>{}, 'saved': false}), 200);
          }));

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    expect(detailRequests, 1);
    expect(find.text('Login expired'), findsOneWidget);

    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();

    expect(detailRequests, 2);
    expect(find.text('Authenticated detail'), findsOneWidget);
    expect(find.text('Login expired'), findsNothing);
    expect(find.text('收藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh cannot invalidate an in-flight favorite mutation',
      (tester) async {
    final write = Completer<ResponseBody>();
    var saved = false;
    var detailRequests = 0;
    var writes = 0;
    final network = MissAvNetwork.forTesting(
        source: source,
        dioFactory: (options) => Dio(options)
          ..httpClientAdapter = _FixtureAdapter((request) {
            if (request.uri.path.endsWith('/ssis-001')) {
              detailRequests++;
              return ResponseBody.fromString('''
                <meta property="og:title" content="Fixture title">
                <div x-data="{ url: '/api/items/item-123/view' }"></div>
              ''', 200);
            }
            if (request.method == 'POST') {
              writes++;
              return write.future;
            }
            return ResponseBody.fromString(
                jsonEncode({'user': <String, Object?>{}, 'saved': saved}), 200);
          }));

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: MissAvVideoPage(id: 'ssis-001', network: network)));
    await tester.pumpAndSettle();
    final favorite = find.byKey(const Key('missav-favorite'));
    await tester.ensureVisible(favorite);
    await tester.pumpAndSettle();
    await tester.tap(favorite);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(writes, 1);
    expect(detailRequests, 2);

    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump(const Duration(milliseconds: 20));
    await refresh;
    final requestsAfterRefresh = detailRequests;
    saved = true;
    write.complete(ResponseBody.fromString('', 201));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(requestsAfterRefresh, 2);
    expect(writes, 1);
    expect(find.text('取消收藏'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(favorite).onPressed, isNotNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

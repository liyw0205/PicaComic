import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/htmanga_network/account_session.dart';
import 'package:pica_comic/network/htmanga_network/htmanga_main_network.dart';
import 'package:pica_comic/network/htmanga_network/web_login.dart';
import 'package:pica_comic/pages/accounts_page.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/translations.dart';

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final started = Completer<void>();
  Completer<void>? responseGate;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    var cancelled = false;
    cancelFuture?.then((_) => cancelled = true);
    if (!started.isCompleted) started.complete();
    await responseGate?.future;
    if (cancelled) {
      throw DioException(
          requestOptions: options, type: DioExceptionType.cancel);
    }
    return ResponseBody.fromString(
      '<select name="favc_id"><option value="0">Default</option></select>',
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8']
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  const channel = MethodChannel('webview_window');
  const codec = StandardMethodCodec();
  late Directory root;
  late List<ComicSource> previousSources;
  var nextId = 100;
  var viewId = 0;
  final calls = <MethodCall>[];
  final activeWindows = <int>{};
  List<Map<String, Object?>> cookies = [];
  Completer<void>? cookieReadGate;
  Completer<void>? cookieReadStarted;

  Future<void> nativeClose(int id) async {
    if (!activeWindows.remove(id)) return;
    final reply = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'webview_window',
      codec.encodeMethodCall(MethodCall('onWindowClose', {'id': id})),
      (_) => reply.complete(),
    );
    await reply.future;
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pica-ht-login-page-');
    App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() {
    calls.clear();
    cookieReadGate = null;
    cookieReadStarted = null;
    previousSources = ComicSource.sources;
    cookies = [
      {
        'name': 'auth',
        'value': 'candidate',
        'domain': '.wnacg.com',
        'path': '/',
        'expires': 2000000000,
        'secure': true,
        'httpOnly': true,
        'sessionOnly': false,
      },
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'create':
          viewId = nextId++;
          activeWindows.add(viewId);
          return viewId;
        case 'getAllCookies':
          if (cookieReadStarted?.isCompleted == false) {
            cookieReadStarted!.complete();
          }
          await cookieReadGate?.future;
          return cookies;
        case 'close':
          await nativeClose((call.arguments as Map)['viewId'] as int);
          return null;
        case 'evaluateJavaScript':
          return '';
        default:
          return null;
      }
    });
  });
  tearDown(() async {
    for (final id in activeWindows.toList()) {
      await nativeClose(id);
    }
    ComicSource.sources = previousSources;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpUntil(WidgetTester tester, bool Function() completed) async {
    for (var step = 0; step < 60 && !completed(); step++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(completed(), isTrue,
        reason: 'Browser calls: ${calls.map((call) => call.method).join(",")}');
  }

  testWidgets('accounts page opens a browser and publishes the verified login',
      (tester) async {
    final jar = CookieJarSql(':memory:');
    final adapter = _Adapter();
    final completed = Completer<void>();
    late HtAccountSession session;
    final source = ComicSource.named(
      name: 'HT fixture',
      key: 'htmanga',
      filePath: 'built-in',
      account: AccountConfig.named(
        logout: () {},
        loginActions: [
          AccountLoginAction(
              title: '网页登录',
              onLogin: (context) async {
                try {
                  await htWebLogin(context,
                      session: session,
                      network: HtmangaNetwork.forTesting(
                          dioFactory: (options) =>
                              Dio(options)..httpClientAdapter = adapter));
                } finally {
                  completed.complete();
                }
              }),
        ],
      ),
    );
    session = HtAccountSession(
        source: source,
        cookieJar: jar,
        site: Uri.parse('https://www.wnacg.com'));
    ComicSource.sources = [source];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const OverlayWidget(AccountsPage()),
    ));
    await tester.tap(find.byKey(const Key('account-card-htmanga')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网页登录'));
    await pumpUntil(
        tester,
        () =>
            completed.isCompleted &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
    await tester.pumpAndSettle();

    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.headers['cookie'], 'auth=candidate');
    expect(calls.where((call) => call.method == 'create'), hasLength(1));
    expect(calls.where((call) => call.method == 'close'), hasLength(1));
    expect(source.data['account'], 'web');
    await tester.tap(find.byKey(const Key('account-card-htmanga')));
    await tester.pumpAndSettle();
    expect(find.text('退出登录'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://wnacg.com')),
        'auth=candidate');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    jar.dispose();
  });

  testWidgets(
      'native close discards a delayed verification and keeps the old account',
      (tester) async {
    final jar = CookieJarSql(':memory:');
    final adapter = _Adapter()..responseGate = Completer<void>();
    final source = ComicSource.named(
        name: 'HT fixture', key: 'htmanga', filePath: 'built-in')
      ..data['account'] = ['old', 'password'];
    jar.saveCookies([
      Cookie('auth', 'old')
        ..domain = '.wnacg.com'
        ..path = '/'
    ]);
    final session = HtAccountSession(
        source: source,
        cookieJar: jar,
        site: Uri.parse('https://www.wnacg.com'));
    ComicSource.sources = [source];
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (current) {
      context = current;
      return const SizedBox.shrink();
    })));
    final completed = Completer<void>();
    final pending = htWebLogin(context,
        session: session,
        network: HtmangaNetwork.forTesting(
            dioFactory: (options) => Dio(options)
              ..httpClientAdapter = adapter)).then((_) => completed.complete());
    await pumpUntil(tester, () => adapter.started.isCompleted);
    await nativeClose(viewId);
    adapter.responseGate!.complete();
    await pumpUntil(tester, () => completed.isCompleted);
    await pending;
    expect(source.data['account'], ['old', 'password']);
    expect(jar.loadForRequestCookieHeader(Uri.parse('https://wnacg.com')),
        'auth=old');
    expect(calls.where((call) => call.method == 'close'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    jar.dispose();
  });

  testWidgets(
      'desktop extraction preserves metadata and ignores reads after close',
      (tester) async {
    final desktop =
        DesktopWebview(initialUrl: 'https://www.wnacg.com/users-login.html');
    await desktop.open();
    final extracted = await desktop.getCookieList('https://www.wnacg.com/');
    expect(extracted.single.domain, '.wnacg.com');
    expect(extracted.single.path, '/');
    expect(extracted.single.expires!.millisecondsSinceEpoch, 2000000000000);
    expect(extracted.single.secure, isTrue);
    expect(extracted.single.httpOnly, isTrue);
    cookieReadGate = Completer<void>();
    cookieReadStarted = Completer<void>();
    final pending = desktop.getCookieList('https://www.wnacg.com/');
    await cookieReadStarted!.future;
    desktop.close();
    cookieReadGate!.complete();
    expect(await pending, isEmpty);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });
}

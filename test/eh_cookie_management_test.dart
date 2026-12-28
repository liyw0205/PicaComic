import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/built_in/ehentai.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/account_cookies.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/pages/accounts_page.dart';
import 'package:pica_comic/pages/ehentai/accounts.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory root;
  late SingleInstanceCookieJar jar;
  late EhNetwork network;
  late SingleInstanceCookieJar? previousJar;
  late EhNetwork? previousNetwork;
  late Appdata previousData;
  late Map<String, dynamic> previousSourceData;
  late List<ComicSource> previousSources;
  late Future<Object?> Function(MethodCall) clipboard;

  String valueFor(String host, String name) =>
      jar
          .loadForRequest(Uri.https(host))
          .where((cookie) => cookie.name == name)
          .firstOrNull
          ?.value ??
      '';

  Future<void> showCookies(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: const CookieManagementPage(),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> openCookieManagementFromAccounts(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const OverlayWidget(AccountsPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(CookieManagementView), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing);
    await tester.tap(find.byKey(const Key('account-card-ehentai')));
    await tester.pumpAndSettle();
    final entry = find.byKey(const Key('account-cookies-ehentai'));
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(CookieManagementPage), findsOneWidget);
  }

  Future<void> edit(WidgetTester tester, String value) async {
    final button = find.byIcon(Icons.edit_outlined);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), value);
    await tester.pump();
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('确定'));
      await DataMaintenance.waitForIdle();
    });
    await tester.pumpAndSettle();
  }

  setUp(() async {
    await DataMaintenance.waitForIdle();
    root = await Directory.systemTemp.createTemp('eh-cookie-management-');
    previousJar = SingleInstanceCookieJar.instance;
    previousNetwork = EhNetwork.cache;
    previousData = appdata;
    previousSourceData = ehentai.data;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    ehentai.data = {'account': 'ok', 'name': 'fixture-user'};
    ComicSource.sources = [ehentai];
    SingleInstanceCookieJar.instance = null;
    jar = SingleInstanceCookieJar('${root.path}/cookies.sqlite');
    for (final host in ['e-hentai.org', 'exhentai.org']) {
      jar.saveFromResponse(Uri.https(host), [
        Cookie('ipb_member_id', '12345'),
        Cookie('ipb_pass_hash', 'fixture-hash'),
        Cookie('igneous', 'old-igneous'),
      ]);
    }
    EhNetwork.cache = null;
    network = EhNetwork();
    clipboard = (_) async => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) {
      if (call.method == 'Clipboard.setData') return clipboard(call);
      return Future<Object?>.value();
    });
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    jar.dispose();
    SingleInstanceCookieJar.instance = previousJar;
    EhNetwork.cache = previousNetwork;
    appdata = previousData;
    ehentai.data = previousSourceData;
    ComicSource.sources = previousSources;
    await root.delete(recursive: true);
  });

  testWidgets('a second-site write failure preserves both sites and memory',
      (tester) async {
    final observer = sqlite3.open(jar.path);
    observer.execute('''
      CREATE TRIGGER reject_igneous BEFORE INSERT ON cookies
      WHEN NEW.name = 'igneous' AND NEW.value = 'next-igneous'
        AND NEW.domain IN ('e-hentai.org', '.e-hentai.org')
      BEGIN SELECT RAISE(ABORT, 'injected cookie write failure'); END;
    ''');
    addTearDown(observer.dispose);
    final previousHeader = network.cookiesStr;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const Scaffold(body: CookieManagementView()),
    ));
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'next-igneous');
    await confirm(tester);
    expect(find.text('Cookie 保存失败，原值未改变'), findsOneWidget);
    final uncaught = tester.takeException();

    for (final host in ['exhentai.org', 'e-hentai.org']) {
      expect(
          jar
              .loadForRequest(Uri.https(host))
              .singleWhere((cookie) => cookie.name == 'igneous')
              .value,
          'old-igneous',
          reason: '$host must retain its old value after a failed save');
    }
    expect(network.igneous, 'old-igneous');
    expect(network.cookiesStr, previousHeader);
    expect(uncaught, isNull);
  });

  testWidgets('the real account entry opens an independent management page',
      (tester) async {
    await openCookieManagementFromAccounts(tester);
    expect(find.text('e-hentai.org'), findsOneWidget);
    expect(find.text('********'), findsNWidgets(3));
    expect(find.text('fixture-hash'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(CookieManagementPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('show and hide never reveal other fields', (tester) async {
    await showCookies(tester);
    await tester
        .tap(find.byKey(const ValueKey('eh-cookie-show-ipb_pass_hash')));
    await tester.pump();
    expect(find.text('fixture-hash'), findsOneWidget);
    expect(find.text('12345'), findsNothing);
    expect(find.text('old-igneous'), findsNothing);
    await tester
        .tap(find.byKey(const ValueKey('eh-cookie-show-ipb_pass_hash')));
    await tester.pump();
    expect(find.text('fixture-hash'), findsNothing);
  });

  testWidgets('refresh and reentry read the database instead of stale memory',
      (tester) async {
    await openCookieManagementFromAccounts(tester);
    jar.saveFromResponse(Uri.https('e-hentai.org'), [
      Cookie('igneous', 'fresh-igneous'),
    ]);
    expect(network.igneous, 'old-igneous');
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('eh-cookie-show-igneous')));
    await tester.pump();
    expect(find.text('fresh-igneous'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    jar.saveFromResponse(Uri.https('e-hentai.org'), [
      Cookie('igneous', 'reentry-igneous'),
    ]);
    await openCookieManagementFromAccounts(tester);
    await tester.tap(find.byKey(const ValueKey('eh-cookie-show-igneous')));
    await tester.pump();
    expect(find.text('reentry-igneous'), findsOneWidget);
    Object? copied;
    clipboard = (call) async {
      copied = call.arguments;
      return null;
    };
    await tester.tap(find.byKey(const ValueKey('eh-cookie-copy-igneous')));
    await tester.pumpAndSettle();
    expect(copied, {'text': 'reentry-igneous'});
  });

  testWidgets('refresh follows the current EH or EX site', (tester) async {
    await showCookies(tester);
    appdata.settings[20] = '1';
    jar.saveFromResponse(Uri.https('exhentai.org'), [
      Cookie('igneous', 'ex-igneous'),
    ]);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump();
    expect(find.text('exhentai.org'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('eh-cookie-show-igneous')));
    await tester.pump();
    expect(find.text('ex-igneous'), findsOneWidget);
  });

  testWidgets('confirm saves both sites and the image request header',
      (tester) async {
    await showCookies(tester);
    await edit(tester, 'next-igneous');
    await confirm(tester);
    for (final host in ['e-hentai.org', 'exhentai.org']) {
      expect(valueFor(host, 'igneous'), 'next-igneous');
      expect(valueFor(host, 'ipb_member_id'), '12345');
      expect(valueFor(host, 'ipb_pass_hash'), 'fixture-hash');
    }
    expect(network.igneous, 'next-igneous');
    expect(network.cookiesStr, contains('igneous=next-igneous'));
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('cancel keeps the original values and an empty confirm deletes',
      (tester) async {
    await showCookies(tester);
    await edit(tester, 'cancelled-igneous');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(valueFor('e-hentai.org', 'igneous'), 'old-igneous');
    expect(network.igneous, 'old-igneous');
    await edit(tester, '');
    await confirm(tester);
    expect(valueFor('e-hentai.org', 'igneous'), isEmpty);
    expect(valueFor('exhentai.org', 'igneous'), isEmpty);
    expect(network.igneous, isEmpty);
    expect(network.cookiesStr, isNot(contains('igneous=')));
  });

  testWidgets('invalid values cannot be confirmed', (tester) async {
    await showCookies(tester);
    await edit(tester, 'invalid;value');
    final confirm =
        tester.widget<TextButton>(find.widgetWithText(TextButton, '确定'));
    expect(confirm.onPressed, isNull);
    expect(valueFor('e-hentai.org', 'igneous'), 'old-igneous');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('copy waits for the platform result before reporting success',
      (tester) async {
    final pending = Completer<Object?>();
    clipboard = (_) => pending.future;
    await showCookies(tester);
    await tester
        .tap(find.byKey(const ValueKey('eh-cookie-copy-ipb_pass_hash')));
    await tester.pump();
    expect(find.text('已复制'), findsNothing);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('已复制'), findsOneWidget);
  });

  testWidgets('copy failure is reported without logging credentials',
      (tester) async {
    final logStart = LogManager.logs.length;
    clipboard = (_) async => throw PlatformException(
        code: 'injected', message: 'fixture-hash old-igneous');
    await showCookies(tester);
    await tester
        .tap(find.byKey(const ValueKey('eh-cookie-copy-ipb_pass_hash')));
    await tester.pumpAndSettle();
    expect(find.text('Cookie 复制失败'), findsOneWidget);
    expect(find.text('已复制'), findsNothing);
    final logs =
        LogManager.logs.skip(logStart).map((log) => log.content).join();
    expect(logs, contains('PlatformException'));
    expect(logs, isNot(contains('fixture-hash')));
    expect(logs, isNot(contains('old-igneous')));
  });

  for (final invalidate in ['close', 'logout']) {
    testWidgets('late copy completion after $invalidate has no success message',
        (tester) async {
      final pending = Completer<Object?>();
      clipboard = (_) => pending.future;
      await showCookies(tester);
      await tester
          .tap(find.byKey(const ValueKey('eh-cookie-copy-ipb_pass_hash')));
      await tester.pump();
      if (invalidate == 'close') {
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      } else {
        ehentai.data.remove('account');
      }
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('closing a queued edit prevents its later write', (tester) async {
    await showCookies(tester);
    await edit(tester, 'next-igneous');
    late Completer<void> gate;
    late Future<void> maintenance;
    await tester.runAsync(() async {
      gate = Completer<void>();
      maintenance = DataMaintenance.run(() => gate.future);
      await Future<void>.delayed(Duration.zero);
      await tester.tap(find.text('确定'));
    });
    await tester.pump();
    expect(find.text('保存中'), findsOneWidget);
    final context = tester.element(find.byType(AlertDialog));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      gate.complete();
      await maintenance;
      await DataMaintenance.waitForIdle();
    });
    await tester.pumpAndSettle();
    expect(valueFor('e-hentai.org', 'igneous'), 'old-igneous');
    expect(valueFor('exhentai.org', 'igneous'), 'old-igneous');
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty records remain viewable but cannot be edited',
      (tester) async {
    jar.deleteAll();
    await showCookies(tester);
    expect(find.text('未设置'), findsNWidgets(3));
    expect(
        tester
            .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.edit_outlined))
            .onPressed,
        isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow large-text layout and its dialog remain usable',
      (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await showCookies(tester, scale: 2.5);
    await edit(tester, 'next-igneous');
    await confirm(tester);
    expect(valueFor('exhentai.org', 'igneous'), 'next-igneous');
    expect(tester.takeException(), isNull);
  });

  for (final invalidate in [
    'logout',
    'account',
    'source removal',
    'source replacement',
    'data',
    'appdata',
    'cookie jar',
  ]) {
    test('the network factory rejects queued edits after $invalidate',
        () async {
      final manager = network.createAccountCookieManager();
      final old = manager.read();
      final gate = Completer<void>();
      final entered = Completer<void>();
      final maintenance = DataMaintenance.run(() async {
        entered.complete();
        await gate.future;
      });
      await entered.future;
      final result = expectLater(manager.saveIgneous(old, 'next-igneous'),
          throwsA(isA<EhCookieSessionChanged>()));
      SingleInstanceCookieJar? replacement;
      switch (invalidate) {
        case 'logout':
          ehentai.data.remove('account');
        case 'account':
          ehentai.data['account'] = 'other-account';
        case 'source removal':
          ComicSource.sources = [];
        case 'source replacement':
          ComicSource.sources = [
            ComicSource.named(
                name: 'replacement', key: 'ehentai', filePath: 'unused'),
          ];
        case 'data':
          ehentai.data = Map.of(ehentai.data);
        case 'appdata':
          appdata = Appdata();
        case 'cookie jar':
          SingleInstanceCookieJar.instance = null;
          replacement =
              SingleInstanceCookieJar('${root.path}/replacement.sqlite');
      }
      gate.complete();
      await maintenance;
      await result;
      replacement?.dispose();
      expect(valueFor('e-hentai.org', 'igneous'), 'old-igneous');
      expect(valueFor('exhentai.org', 'igneous'), 'old-igneous');
      expect(network.igneous, 'old-igneous');
    });
  }
}

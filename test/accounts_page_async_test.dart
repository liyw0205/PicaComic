import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/accounts_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/comic_source/built_in/missav.dart' as built_in;

class _LogoutSource extends ComicSource {
  _LogoutSource(Future<void> Function() logout)
      : super.named(
            name: 'Logout test',
            key: 'logout-test',
            filePath: 'built-in',
            account: AccountConfig.named(logout: logout));
  int saves = 0;
  @override
  Future<void> saveData() async => saves++;
}

class _AccountChanges extends ValueNotifier<int> {
  _AccountChanges() : super(0);
  bool get observed => hasListeners;
}

ComicSource accountSource(LoginFunction? login) => ComicSource.named(
      name: 'Test account',
      key: 'account-test',
      filePath: 'built-in',
      account: AccountConfig.named(login: login, logout: () {}),
    )..data['account'] = ['user', 'password'];

Future<void> showAccounts(WidgetTester tester, ComicSource source) async {
  ComicSource.sources = [source];
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(splashFactory: NoSplash.splashFactory),
    home: const OverlayWidget(AccountsPage()),
  ));
  await tester.pumpAndSettle();
}

Future<void> openActions(WidgetTester tester) async {
  await tester.pumpAndSettle();
  for (final title in [
    '重新登录',
    '退出登录',
    '登录',
    '网页登录',
    '重新网页登录',
    '更换 Cookie',
    'Cookie 登录'
  ]) {
    expect(find.widgetWithText(ListTile, title), findsNothing);
  }
  await tester
      .tap(find.byKey(Key('account-card-${ComicSource.sources.single.key}')));
  await tester.pumpAndSettle();
  expect(find.byType(BottomSheet), findsOneWidget);
}

Future<void> clearAccounts(WidgetTester tester) async {
  hideAllMessages();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  expect(tester.takeException(), isNull);
}

void main() {
  AppTranslation.translations = const {};
  late List<ComicSource> previousSources;
  setUp(() => previousSources = ComicSource.sources);
  tearDown(() => ComicSource.sources = previousSources);

  testWidgets(
      'login hints link to accounts without translating unrelated errors',
      (tester) async {
    ComicSource.sources = [];
    await tester.pumpWidget(const MaterialApp(
        home: OverlayWidget(Scaffold(
            body: NetworkError(message: '  NOT  login ', withAppbar: false)))));
    expect(find.text('未登录，请先在「账号管理」登录该来源'), findsOneWidget);
    await tester.tap(find.text('去账号管理登录'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountsPage), findsOneWidget);
    showToast(message: 'Exception: Login expired and re-login failed');
    showToast(message: 'Login service unavailable');
    await tester.pump();
    expect(find.text('登录已过期且自动重新登录失败，请前往「账号管理」重新登录'), findsOneWidget);
    expect(find.text('Login service unavailable'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await clearAccounts(tester);
  });

  testWidgets(
      'account popup scopes challenges to its visible group and restores the parent',
      (tester) async {
    final center = CloudflareChallengeCenter.instance;
    ComicSource.sources = [
      for (final key in ['nhentai', 'hanime'])
        ComicSource.named(
            name: key,
            key: key,
            filePath: 'built-in',
            account: AccountConfig.named(logout: () {}))
    ];
    for (final url in [
      'https://nhentai.net',
      'https://hanime1.me',
      'https://missav.ai'
    ]) {
      center.enqueue(CloudflareException(url));
      addTearDown(() => center.complete(url));
    }
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: Text('parent'))));
    final parent = tester.element(find.text('parent'));
    showPopUpWidget(parent, const AccountsPage());
    await tester.pumpAndSettle();
    expect(center.visiblePending.map((c) => c.sourceKey), ['nhentai']);
    await tester.tap(find.text('视频账号'));
    await tester.pumpAndSettle();
    expect(center.visiblePending.map((c) => c.sourceKey), ['hanime']);
    Navigator.of(parent).pop();
    await tester.pumpAndSettle();
    expect(center.visiblePending, isEmpty);
  });

  testWidgets('MissAV distinguishes logged-in state from the web login action',
      (tester) async {
    final previous = Map<String, dynamic>.from(built_in.missav.data);
    addTearDown(() => built_in.missav.data = previous);
    built_in.missav.data = {'account': 'web'};
    await showAccounts(tester, built_in.missav);
    await tester.tap(find.text('视频账号'));
    await tester.pumpAndSettle();
    expect(find.text('已登录'), findsOneWidget);
    expect(find.text('登录状态'), findsOneWidget);
    await openActions(tester);
    expect(find.text('重新网页登录'), findsOneWidget);
    expect(find.text('更换 Cookie'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
    expect(find.text('登录'), findsNothing);
    await clearAccounts(tester);
    built_in.missav.data = {};
    await showAccounts(tester, built_in.missav);
    await tester.tap(find.text('视频账号'));
    await tester.pumpAndSettle();
    await openActions(tester);
    expect(find.text('网页登录'), findsOneWidget);
    expect(find.text('Cookie 登录'), findsOneWidget);
    expect(find.text('已登录'), findsNothing);
    // The shared account login form handles email/password (and Cloudflare
    // verification), so MissAV exposes the standard "登录" entry too.
    expect(find.text('登录'), findsOneWidget);
    await clearAccounts(tester);
  });

  testWidgets('shared login page offers Cloudflare verification for API challenges',
      (tester) async {
    var calls = 0;
    final source = ComicSource.named(
      name: 'CF account',
      key: 'cf-account-test',
      filePath: 'built-in',
      account: AccountConfig.named(
        login: (_, __) async {
          calls++;
          return Res.error(const CloudflareException(
                  'https://missav.ai/api/items/dapsnqhh/view')
              .toString());
        },
        logout: () {},
      ),
    );
    await showAccounts(tester, source);
    await tester
        .tap(find.byKey(Key('account-card-${source.key}')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '登录'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).at(0), 'user@example.com');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    // The failure is a CF challenge from an API endpoint, so the page keeps the
    // form and exposes the shared verification entry instead of a plain toast.
    expect(find.byKey(const Key('login-cf-verify')), findsOneWidget);
    expect(find.text('需要进行Cloudflare验证'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    await clearAccounts(tester);
  });

  testWidgets('account checks recover state and live changes expose logout',
      (tester) async {
    final changes = _AccountChanges();
    var checks = 0;
    late ComicSource source;
    source = ComicSource.named(
        name: 'Cookie account',
        key: 'cookie-test',
        filePath: 'built-in',
        account: AccountConfig.named(
            logout: () {},
            refreshLogin: () async {
              checks++;
              source.data['account'] = 'cookie';
            },
            loginStateChanges: changes));
    await showAccounts(tester, source);
    expect(checks, 1);
    await openActions(tester);
    expect(find.text('退出登录'), findsOneWidget);
    source.data.remove('account');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    changes.value++;
    await tester.pump();
    expect(find.text('退出登录'), findsNothing);
    expect(find.text('未登录，点击登录'), findsOneWidget);
    await clearAccounts(tester);
    expect(changes.observed, false);
    changes.dispose();
  });

  for (final asynchronous in [false, true]) {
    testWidgets(
        'relogin recovers from a ${asynchronous ? 'future' : 'sync'} error',
        (tester) async {
      var calls = 0;
      await showAccounts(tester, accountSource((username, password) {
        expect([username, password], ['user', 'password']);
        calls++;
        if (calls > 1) return Future.value(const Res(true));
        if (asynchronous) return Future.error(StateError('login failed'));
        throw StateError('login failed');
      }));

      await openActions(tester);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('网络错误'), findsOneWidget);
      await openActions(tester);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(calls, 2);
      expect(find.text('重新登录成功'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await clearAccounts(tester);
    });
  }

  testWidgets(
      'relogin ignores duplicate taps and resets after a rejected result',
      (tester) async {
    final pending = Completer<Res<bool>>();
    var calls = 0;
    await showAccounts(tester, accountSource((_, __) {
      calls++;
      return calls == 1 ? pending.future : Future.value(const Res(true));
    }));
    await openActions(tester);
    await tester.tap(find.text('重新登录'));
    await tester.tap(find.text('重新登录'));
    await tester.pump();
    expect(calls, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    pending.complete(const Res.error('Rejected'));
    await tester.pump();
    expect(find.text('Rejected'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await openActions(tester);
    await tester.tap(find.text('重新登录'));
    await tester.pump();
    expect(calls, 2);
    await clearAccounts(tester);
  });

  for (final throws in [false, true]) {
    testWidgets(
        'late relogin ${throws ? 'error' : 'success'} ignores a new page',
        (tester) async {
      final pending = Completer<Res<bool>>();
      await showAccounts(tester, accountSource((_, __) => pending.future));
      await openActions(tester);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());

      final current = Completer<Res<bool>>();
      await showAccounts(tester, accountSource((_, __) => current.future));
      await openActions(tester);
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      if (throws) {
        pending.completeError(StateError('old request'));
      } else {
        pending.complete(const Res(true));
      }
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('重新登录成功'), findsNothing);
      expect(find.text('网络错误'), findsNothing);
      expect(tester.takeException(), isNull);

      current.complete(const Res(true));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('重新登录成功'), findsOneWidget);
      await clearAccounts(tester);
    });
  }

  testWidgets(
      'relogin rejects malformed saved credentials without calling login',
      (tester) async {
    var calls = 0;
    final source = accountSource((_, __) async {
      calls++;
      return const Res(true);
    })
      ..data['account'] = ['user'];
    await showAccounts(tester, source);
    await openActions(tester);
    await tester.tap(find.text('重新登录'));
    await tester.pump();
    expect(calls, 0);
    expect(find.text('无数据'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await clearAccounts(tester);
  });

  testWidgets('web-only accounts have no relogin action', (tester) async {
    await showAccounts(tester, accountSource(null));
    await openActions(tester);
    expect(find.text('重新登录'), findsNothing);
    expect(find.text('退出登录'), findsOneWidget);
    await clearAccounts(tester);
  });

  testWidgets('logout awaits cleanup and prevents duplicate submissions',
      (tester) async {
    final pending = Completer<void>();
    var calls = 0;
    final source = _LogoutSource(() {
      calls++;
      return pending.future;
    })
      ..data['account'] = 'web';
    await showAccounts(tester, source);
    await openActions(tester);
    await tester.tap(find.text('退出登录'));
    await tester.tap(find.text('退出登录'));
    await tester.pump();
    expect(calls, 1);
    expect(source.saves, 0);
    expect(source.isLogin, isTrue);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.complete();
    await tester.pump();
    expect(source.saves, 1);
    expect(source.isLogin, isFalse);
    await clearAccounts(tester);
  });

  testWidgets('failed logout remains retryable without claiming success',
      (tester) async {
    var calls = 0;
    final source = _LogoutSource(() async {
      if (++calls == 1) throw StateError('native cleanup failed');
    })
      ..data['account'] = 'web';
    await showAccounts(tester, source);
    await openActions(tester);
    await tester.tap(find.text('退出登录'));
    await tester.pump();
    expect(source.isLogin, isTrue);
    expect(source.saves, 0);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('退出登录失败：StateError'), findsOneWidget);
    await openActions(tester);
    await tester.tap(find.text('退出登录'));
    await tester.pump();
    expect(calls, 2);
    expect(source.isLogin, isFalse);
    await clearAccounts(tester);
  });

  testWidgets(
      'independent login action is available without invoking password login',
      (tester) async {
    final completed = Completer<void>();
    var passwordCalls = 0;
    var webCalls = 0;
    final source = ComicSource.named(
      name: 'Test account',
      key: 'account-action-test',
      filePath: 'built-in',
      account: AccountConfig.named(
        login: (_, __) async {
          passwordCalls++;
          return const Res(true);
        },
        loginActions: [
          AccountLoginAction(
              title: '网页登录',
              onLogin: (_) {
                webCalls++;
                return completed.future;
              }),
        ],
        logout: () {},
      ),
    );
    await showAccounts(tester, source);

    await openActions(tester);
    expect(find.text('登录'), findsOneWidget);
    expect(find.text('网页登录'), findsOneWidget);
    await tester.tap(find.text('网页登录'));
    await tester.pump();
    expect(webCalls, 1);
    expect(passwordCalls, 0);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    completed.complete();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await clearAccounts(tester);
  });

  testWidgets('an existing web account keeps the independent login action',
      (tester) async {
    var calls = 0;
    final source = ComicSource.named(
      name: 'Test account',
      key: 'account-action-logged-test',
      filePath: 'built-in',
      account: AccountConfig.named(
        login: (_, __) async {
          calls++;
          return const Res(true);
        },
        loginActions: [
          AccountLoginAction(title: '网页登录', onLogin: (_) async {}),
        ],
        logout: () {},
      ),
    )..data['account'] = 'web';
    await showAccounts(tester, source);

    await openActions(tester);
    expect(find.text('网页登录'), findsOneWidget);
    expect(find.text('重新登录'), findsNothing);
    expect(find.text('退出登录'), findsOneWidget);
    expect(calls, 0);
    await clearAccounts(tester);
  });
}

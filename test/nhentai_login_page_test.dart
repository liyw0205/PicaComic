import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/nhentai/login_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  AppTranslation.translations = const {};

  Future<void> open(
    WidgetTester tester, {
    required Future<void> Function(String, String, String, CancelToken) login,
    Future<String?> Function(CancelToken)? verify,
    Future<bool> Function(BuildContext)? cookieLogin,
    Future<bool> Function()? webLogin,
  }) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Builder(
          builder: (context) => TextButton(
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<bool>(
                  builder: (_) => NhentaiLoginPage(
                    login: login,
                    verify: verify ?? (_) async => 'fixture-captcha',
                    cookieLogin: cookieLogin ?? (_) async => false,
                    webLogin: webLogin ?? () async => false,
                  ),
                )),
                child: const Text('open'),
              )),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> fill(WidgetTester tester) async {
    await tester.enterText(find.byType(TextFormField).at(0), ' fixture-user ');
    await tester.enterText(
        find.byType(TextFormField).at(1), ' fixture-password ');
    await tester.tap(find.text('验证'));
    await tester.pumpAndSettle();
  }

  testWidgets('form validates blank credentials before submitting',
      (tester) async {
    var calls = 0;
    await open(tester, login: (_, __, ___, ____) async => calls++);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.text('验证'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('请输入用户名或邮箱'), findsOneWidget);
    expect(find.text('请输入密码'), findsOneWidget);
  });

  testWidgets('one submit preserves password spaces and closes on success',
      (tester) async {
    final pending = Completer<void>();
    var calls = 0;
    await open(tester, login: (username, password, captcha, cancelToken) {
      calls++;
      expect(username, 'fixture-user');
      expect(password, ' fixture-password ');
      expect(captcha, 'fixture-captcha');
      return pending.future;
    });
    await fill(tester);
    await tester.tap(find.text('登录'));
    await tester.tap(find.text('登录'), warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(NhentaiLoginPage), findsNothing);
  });

  testWidgets('failed login requires a fresh CAPTCHA and can retry',
      (tester) async {
    var calls = 0;
    var verification = 0;
    await open(tester,
        verify: (_) async => 'captcha-${++verification}',
        login: (_, __, captcha, ____) async {
          calls++;
          expect(captcha, 'captcha-$calls');
          if (calls == 1) throw const FormatException('fixture failure');
        });
    await fill(tester);
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.text('登录验证信息无效，请重新验证'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.text('验证'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(NhentaiLoginPage), findsNothing);
  });

  testWidgets('closing a pending login cancels and ignores a late failure',
      (tester) async {
    final pending = Completer<void>();
    CancelToken? cancellation;
    await open(tester, login: (_, __, ___, token) {
      cancellation = token;
      return pending.future;
    });
    await fill(tester);
    await tester.tap(find.text('登录'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(cancellation!.isCancelled, isTrue);
    pending.completeError(StateError('late fixture'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(NhentaiLoginPage), findsNothing);
  });

  for (final cookie in [true, false]) {
    testWidgets('${cookie ? 'cookie' : 'web'} fallback works without CAPTCHA',
        (tester) async {
      var calls = 0;
      await open(
        tester,
        login: (_, __, ___, ____) async => fail('unexpected API login'),
        cookieLogin: (_) async {
          calls++;
          return cookie;
        },
        webLogin: () async {
          calls++;
          return !cookie;
        },
      );
      final button = find.text(cookie ? 'Cookie 登录' : '通过网页登录');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byType(NhentaiLoginPage), findsNothing);
    });
  }

  testWidgets('form scrolls without overflow on a small viewport and keyboard',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    addTearDown(tester.view.reset);
    await open(tester, login: (_, __, ___, ____) async {});
    await tester.enterText(find.byType(TextFormField).at(1), 'fixture');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('通过网页登录'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('通过网页登录').hitTestable(), findsOneWidget);
  });
}

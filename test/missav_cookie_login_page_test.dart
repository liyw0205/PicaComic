import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/missav/cookie_login.dart';
import 'package:pica_comic/tools/translations.dart';

class _Network extends MissAvNetwork {
  _Network()
      : super.forTesting(
            source: ComicSource.named(
                name: 'MissAV', key: 'missav', filePath: 'test'),
            dioFactory: (options) => Dio(options));
  final pending = Completer<Res<bool>>();
  int calls = 0;
  String? input;
  bool Function()? current;
  @override
  Future<Res<bool>> loginWithCookies(String input,
      {bool Function()? isCurrent,
      Future<void> Function(List<Cookie>)? replaceNativeCookies}) {
    calls++;
    this.input = input;
    current = isCurrent;
    return pending.future;
  }
}

void main() {
  AppTranslation.translations = const {};

  Future<void> open(WidgetTester tester, _Network network,
      {double scale = 1}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: OverlayWidget(Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () =>
                        showMissAvCookieLogin(context, network: network),
                    child: const Text('Open')))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('missav-cookie-input')),
        'missav_session=fixture==; remember_web_fixture=remember');
  }

  Future<void> close(WidgetTester tester) async {
    hideAllMessages();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  }

  testWidgets('cookie validation blocks duplicates and keeps failed input',
      (tester) async {
    final network = _Network();
    await open(tester, network);
    await tester.tap(find.text('登录'));
    await tester.tap(find.text('登录'));
    await tester.pump();
    expect(network.calls, 1);
    expect(network.input, contains('fixture=='));
    network.pending.complete(const Res.error('Cookie 已失效或未登录'));
    await tester.pumpAndSettle();
    expect(find.text('Cookie 已失效或未登录'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        network.input);
    await close(tester);
  });

  testWidgets('a successful cookie login closes its dialog', (tester) async {
    final network = _Network();
    await open(tester, network);
    await tester.tap(find.text('登录'));
    await tester.pump();
    network.pending.complete(const Res(true));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Cookie 登录成功'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a closed dialog cannot accept a delayed login', (tester) async {
    final network = _Network();
    await open(tester, network);
    await tester.tap(find.text('登录'));
    await tester.pump();
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    expect(network.current!(), false);
    network.pending.complete(const Res(true));
    await tester.pumpAndSettle();
    expect(find.text('Cookie 登录成功'), findsNothing);
    await close(tester);
  });

  testWidgets('cookie dialog fits a small viewport with large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final network = _Network();
    await open(tester, network, scale: 2);
    expect(tester.takeException(), isNull);
    await close(tester);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/pages/update_dialog.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  setUpAll(() => AppTranslation.translations = {});
  testWidgets(
      'long release notes scroll on a small screen and dialog can close',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var disabled = false;
    final release = AppRelease.fromJson({
      'tag_name': 'v4.3.97',
      'body':
          '## **改进**\n\n- [x] [说明](https://example.org)\n\n${List.generate(40, (i) => '更新记录 $i').join('\n')}'
    });
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showReleaseUpdate(context, release,
                        onBackup: () {}, disableCheck: () => disabled = true),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('改进', findRichText: true), findsOneWidget);
    expect(find.textContaining('说明', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭更新检查'));
    await tester.pumpAndSettle();
    expect(disabled, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('history notes survive repeated expansion and list recycling',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final releases = [
      for (var i = 135; i >= 116; i--)
        AppRelease.fromJson({
          'tag_name': 'v4.3.$i',
          'body': '## Changes since v4.3.${i - 1}:\n- **更新记录 $i**',
        }),
    ];
    var loads = 0;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: ReleaseHistoryPage(loadPage: (page) async {
        expect(page, 1);
        loads++;
        return (releases: releases, more: false);
      }),
    ));
    await tester.pumpAndSettle();

    for (final tag in ['v4.3.135', 'v4.3.134']) {
      for (var attempt = 0; attempt < 3; attempt++) {
        await tester.tap(find.text(tag));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
            find
                .text('更新记录 ${tag.split('.').last}', findRichText: true)
                .hitTestable(),
            findsOneWidget);
        await tester.tap(find.text(tag));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text(tag));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    final list = find.byType(ListView);
    final listPosition = tester
        .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first)
        .position;
    listPosition.jumpTo(listPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('v4.3.135'), findsNothing);
    listPosition.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('更新记录 135', findRichText: true).hitTestable(),
        findsOneWidget);
    expect(find.text('更新记录 134', findRichText: true).hitTestable(),
        findsOneWidget);
    expect(loads, 1);
  });
}

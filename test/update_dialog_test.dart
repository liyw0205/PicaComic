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
      'body': List.generate(40, (i) => '更新记录 $i').join('\n')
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
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭更新检查'));
    await tester.pumpAndSettle();
    expect(disabled, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });
}

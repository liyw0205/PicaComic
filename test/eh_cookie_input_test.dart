import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/pages/ehentai/eh_user_cookie_parser.dart';
import 'package:pica_comic/pages/ehentai/eh_login_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  AppTranslation.translations = const {};

  testWidgets('EH autofill accepts a one-line Cookie copied from a browser',
      (tester) async {
    final controller = EhUserCookieParserController();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: OverlayWidget(
          Scaffold(body: EhUserCookieParser(controller: controller))),
    ));
    await tester.pump();
    controller.show();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField),
        'ipb_member_id=12345; ipb_pass_hash=fixture-hash; igneous=fixture-igneous');
    expect(controller.parse(), {
      'ipb_member_id': '12345',
      'ipb_pass_hash': 'fixture-hash',
      'igneous': 'fixture-igneous',
    });
    hideAllMessages();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('EH imports only known fields and keeps existing missing values',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: const OverlayWidget(EhLoginPage()),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'old-id');
    await tester.enterText(find.byType(TextField).at(1), 'old-hash');
    await tester.enterText(find.byType(TextField).at(2), 'old-igneous');
    final show = find.text('通过 cookie 身份信息快速填写');
    await tester.ensureVisible(show);
    await tester.tap(show);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(4),
        '{"ipb_member_id":"12345","ipb_pass_hash":"fixture-hash"}');
    await tester.ensureVisible(find.text('解析'));
    await tester.tap(find.text('解析'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).at(0)).controller!.text,
        '12345');
    expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        'fixture-hash');
    expect(
        tester.widget<TextField>(find.byType(TextField).at(2)).controller!.text,
        'old-igneous');
    await tester.enterText(find.byType(TextField).at(4),
        'not_ipb_member_id=wrong; unknown=fixture');
    await tester.tap(find.text('解析'));
    await tester.pump();
    expect(
        tester.widget<TextField>(find.byType(TextField).at(0)).controller!.text,
        '12345');
    expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        'fixture-hash');
    hideAllMessages();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });
}

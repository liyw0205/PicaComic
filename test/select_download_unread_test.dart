import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/select_download_eps.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  AppTranslation.translations = const {};
  final submitted = <List<int>>[], unreadSubmitted = <List<int>>[];
  Finder tool(String label) => find.ancestor(
      of: find.byTooltip(label), matching: find.byType(IconButton));
  Future<void> open(WidgetTester tester,
          {List<String> names = const ['One', 'Two', 'Three', 'Four'],
          List<int> downloaded = const [1],
          List<int>? read = const [0]}) =>
      tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body: SelectDownloadChapter(names, submitted.add, downloaded,
                readEps: read, finishUnreadSelect: unreadSubmitted.add)),
      ));
  setUp(() {
    submitted.clear();
    unreadSubmitted.clear();
  });

  testWidgets('unread tool selects only valid undownloaded unread chapters',
      (tester) async {
    await open(tester, read: [0, -1, 99]);
    await tester.tap(tool('选择未读'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    expect(submitted, isEmpty);
    expect(unreadSubmitted, isEmpty);
    await tester.tap(find.text('下载选择'));
    expect(unreadSubmitted, [
      [2, 3]
    ]);
    expect(submitted, isEmpty);
  });
  testWidgets('unknown history is not interpreted as trusted read chapters',
      (tester) async {
    await open(tester, read: []);
    await tester.tap(tool('选择未读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载选择'));
    expect(unreadSubmitted, [
      [0, 2, 3]
    ]);
  });
  testWidgets('translation and marking selectors hide unread without data',
      (tester) async {
    await open(tester, read: null);
    expect(tool('选择未读'), findsNothing);
    await tester.tap(find.text('下载全部'));
    expect(submitted, [
      [0, 2, 3]
    ]);
  });
  testWidgets('empty unread candidates disable the tool', (tester) async {
    await open(tester, read: [0, 2, 3]);
    expect(tester.widget<IconButton>(tool('选择未读')).onPressed, isNull);
    await tester.tap(find.text('下载全部'));
    expect(submitted, [
      [0, 2, 3]
    ]);
  });
  testWidgets('download all keeps its meaning after unread selection',
      (tester) async {
    await open(tester);
    await tester.tap(tool('选择未读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载全部'));
    expect(submitted, [
      [0, 2, 3]
    ]);
    expect(unreadSubmitted, isEmpty);
  });
  testWidgets('manual changes permit deliberate selection of a read chapter',
      (tester) async {
    await open(tester);
    await tester.tap(tool('选择未读'));
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载选择'));
    expect(submitted, [
      [0, 2, 3]
    ]);
    expect(unreadSubmitted, isEmpty);
  });
  for (final label in ['全选', '反选', '清空选择']) {
    testWidgets('$label restores the original manual selection contract',
        (tester) async {
      await open(tester);
      await tester.tap(tool('选择未读'));
      await tester.pumpAndSettle();
      await tester.tap(tool(label));
      if (label == '清空选择') await tester.tap(find.text('One'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载选择'));
      expect(unreadSubmitted, isEmpty);
      expect(submitted, [
        label == '全选' ? [0, 2, 3] : [0]
      ]);
    });
  }
  testWidgets('newly read chapters are removed from an unread-only selection',
      (tester) async {
    final read = <int>[0];
    await open(tester, read: read);
    await tester.tap(tool('选择未读'));
    await tester.pumpAndSettle();
    read.add(2);
    await open(tester, read: read);
    await tester.tap(find.text('下载选择'));
    expect(unreadSubmitted, [
      [3]
    ]);
  });
  testWidgets('manual read selection survives changes to the read status',
      (tester) async {
    await open(tester, read: []);
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    await open(tester, read: [2]);
    await tester.tap(find.text('下载选择'));
    expect(submitted, [
      [2]
    ]);
  });
  testWidgets(
      'loss of trusted status clears unread selection instead of guessing',
      (tester) async {
    await open(tester);
    await tester.tap(tool('选择未读'));
    await tester.pumpAndSettle();
    await open(tester, read: null);
    expect(find.byIcon(Icons.done), findsNothing);
    expect(tool('选择未读'), findsNothing);
    expect(unreadSubmitted, isEmpty);
  });
}

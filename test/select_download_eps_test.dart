import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/select_download_eps.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};

  Finder button(String label) => find.ancestor(
        of: find.text(label),
        matching: find.byType(FilledButton),
      );

  Finder tool(String label) => find.ancestor(
        of: find.byTooltip(label),
        matching: find.byType(IconButton),
      );

  Future<void> open(WidgetTester tester, List<String> chapters,
      List<int> downloaded, void Function(List<int>) onSubmit,
      {double textScale = 1,
      String title = '下载漫画',
      String allLabel = '下载全部',
      String selectedLabel = '下载选择'}) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SelectDownloadChapter(chapters, onSubmit, downloaded,
            title: title, allLabel: allLabel, selectedLabel: selectedLabel),
      ),
    ));
  }

  testWidgets('download selection requires an available selected chapter',
      (tester) async {
    List<int>? selected;
    await open(tester, ['Chapter 1', 'Chapter 2'], [1],
        (chapters) => selected = chapters);

    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);

    await tester.tap(find.text('Chapter 1'));
    await tester.pump();
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNotNull);

    await tester.tap(find.text('下载选择'));
    expect(selected, [0]);
  });

  testWidgets('deselecting the last chapter prevents an empty submission',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['Chapter 1'], [], submissions.add);
    await tester.tap(find.text('Chapter 1'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNotNull);

    await tester.tap(find.text('Chapter 1'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
    await tester.tap(find.text('下载选择'));
    expect(submissions, isEmpty);
  });

  testWidgets('downloaded chapters cannot be selected again', (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['Chapter 1', 'Chapter 2'], [1], submissions.add);

    await tester.tap(find.text('Chapter 2'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.download_done), findsOneWidget);
    expect(find.byIcon(Icons.done), findsNothing);
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
    await tester.tap(find.text('下载选择'));
    expect(submissions, isEmpty);
  });

  testWidgets('download all submits only undownloaded chapters in order',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['Chapter 1', 'Chapter 2', 'Chapter 3', 'Chapter 4'],
        [1, 3], submissions.add);
    await tester.tap(find.text('Chapter 3'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下载全部'));

    expect(submissions, [
      [0, 2]
    ]);
  });

  for (final empty in [false, true]) {
    testWidgets('no downloadable chapters disables both buttons (empty=$empty)',
        (tester) async {
      final submissions = <List<int>>[];
      await open(tester, empty ? [] : ['Chapter 1', 'Chapter 2'],
          empty ? [] : [0, 1], submissions.add);

      expect(tester.widget<FilledButton>(button('下载全部')).onPressed, isNull);
      expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
      await tester.tap(find.text('下载全部'));
      await tester.tap(find.text('下载选择'));
      expect(submissions, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('select all selects only available chapters without submitting',
      (tester) async {
    final submissions = <List<int>>[];
    await open(
        tester, ['One', 'Two', 'Three', 'Four'], [1, 3], submissions.add);
    await tester.tap(tool('全选'));
    await tester.pumpAndSettle();

    expect(submissions, isEmpty);
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    expect(find.byIcon(Icons.download_done), findsNWidgets(2));
    expect(tester.widget<IconButton>(tool('全选')).onPressed, isNull);
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [0, 2]
    ]);
  });

  testWidgets('clear selection does not submit and permits selection again',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['One', 'Two', 'Three'], [1], submissions.add);
    expect(tester.widget<IconButton>(tool('清空选择')).onPressed, isNull);
    await tester.tap(tool('全选'));
    await tester.pumpAndSettle();
    await tester.tap(tool('清空选择'));
    await tester.pumpAndSettle();

    expect(submissions, isEmpty);
    expect(find.byIcon(Icons.done), findsNothing);
    expect(find.byIcon(Icons.download_done), findsOneWidget);
    expect(tester.widget<IconButton>(tool('清空选择')).onPressed, isNull);
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
    await tester.tap(tool('全选'));
    await tester.pumpAndSettle();
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [0, 2]
    ]);
  });

  testWidgets('invert excludes downloaded chapters and restores on repetition',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['One', 'Two', 'Three', 'Four'], [1], submissions.add);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(tool('反选'));
    await tester.pumpAndSettle();
    expect(submissions, isEmpty);
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [2, 3]
    ]);

    await tester.tap(tool('反选'));
    await tester.pumpAndSettle();
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [2, 3],
      [0]
    ]);
  });

  testWidgets('manual selection submits ascending chapter indexes',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['One', 'Two', 'Three'], [], submissions.add);
    await tester.tap(find.text('Three'));
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [0, 2]
    ]);
  });

  testWidgets('callback mutation cannot alter the active selection',
      (tester) async {
    final names = ['One', 'Two', 'Three'];
    final submissions = <List<int>>[];
    void submit(List<int> values) {
      submissions.add(List.of(values));
      values.clear();
      values.add(999);
    }

    await open(tester, names, [], submit);
    await tester.tap(find.text('One'));
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    await tester.tap(button('下载选择'));
    await open(tester, List.of(names), [], submit);
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [0, 2],
      [0, 2]
    ]);

    await tester.tap(button('下载全部'));
    await open(tester, names, [], submit);
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [0, 2],
      [0, 2],
      [0, 1, 2],
      [0, 2]
    ]);
  });

  testWidgets('download updates remove only newly unavailable selection',
      (tester) async {
    final names = ['One', 'Two', 'Three'];
    final submissions = <List<int>>[];
    await open(tester, names, [], submissions.add);
    await tester.tap(find.text('One'));
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();

    await open(tester, names, [0, 1], submissions.add);
    expect(find.byIcon(Icons.done), findsOneWidget);
    expect(find.byIcon(Icons.download_done), findsNWidgets(2));
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [2]
    ]);
  });

  testWidgets(
      'in-place download updates are pruned and removal does not select',
      (tester) async {
    final names = ['One', 'Two', 'Three'];
    final downloaded = <int>[];
    final submissions = <List<int>>[];
    await open(tester, names, downloaded, submissions.add);
    await tester.tap(find.text('One'));
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    downloaded.add(0);
    await open(tester, names, downloaded, submissions.add);
    expect(find.byIcon(Icons.done), findsOneWidget);
    downloaded.clear();
    await open(tester, names, downloaded, submissions.add);
    expect(find.byIcon(Icons.download_done), findsNothing);
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [2]
    ]);
  });

  for (final replacement in [
    ['Three', 'Two', 'One'],
    ['One'],
    ['One', 'Two', 'Three', 'Four'],
    ['One', 'Renamed', 'Three'],
  ]) {
    testWidgets(
        'chapter content changes clear positional selection $replacement',
        (tester) async {
      final submissions = <List<int>>[];
      await open(tester, ['One', 'Two', 'Three'], [], submissions.add);
      await tester.tap(find.text('Three'));
      await tester.pumpAndSettle();
      await open(tester, replacement, [], submissions.add);
      expect(find.byIcon(Icons.done), findsNothing);
      expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
      expect(submissions, isEmpty);
    });
  }

  testWidgets('in-place chapter reordering clears positional selection',
      (tester) async {
    final names = ['One', 'Two'];
    await open(tester, names, [], (_) {});
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    names.setAll(0, ['Two', 'One']);
    await open(tester, names, [], (_) {});
    expect(find.byIcon(Icons.done), findsNothing);
    expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
  });

  for (final empty in [false, true]) {
    testWidgets(
        'batch tools disable when no chapters are available (empty=$empty)',
        (tester) async {
      final names = empty ? <String>[] : ['One', 'Two'];
      await open(tester, names, [], (_) {});
      if (!empty) {
        await tester.tap(find.text('One'));
        await tester.pumpAndSettle();
      }
      await open(tester, names, empty ? [] : [0, 1], (_) {});
      for (final label in ['全选', '清空选择', '反选']) {
        expect(tester.widget<IconButton>(tool(label)).onPressed, isNull);
      }
      expect(tester.widget<FilledButton>(button('下载全部')).onPressed, isNull);
      expect(tester.widget<FilledButton>(button('下载选择')).onPressed, isNull);
      expect(find.byIcon(Icons.done), findsNothing);
    });
  }

  testWidgets(
      'invalid and duplicate downloaded indexes cannot enter submission',
      (tester) async {
    final submissions = <List<int>>[];
    await open(
        tester, ['One', 'Two', 'Three'], [-1, 0, 0, 99], submissions.add);
    await tester.tap(tool('全选'));
    await tester.pumpAndSettle();
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [1, 2]
    ]);
  });

  testWidgets('custom translation labels retain explicit submission commands',
      (tester) async {
    final submissions = <List<int>>[];
    await open(tester, ['One', 'Two'], [], submissions.add,
        title: '预翻译章节', allLabel: '翻译全部', selectedLabel: '翻译所选');
    expect(find.text('下载全部'), findsNothing);
    expect(find.text('下载选择'), findsNothing);
    expect(find.text('预翻译章节'), findsOneWidget);
    await tester.tap(tool('反选'));
    await tester.pumpAndSettle();
    expect(submissions, isEmpty);
    await tester.tap(button('翻译所选'));
    await tester.tap(button('翻译全部'));
    expect(submissions, [
      [0, 1],
      [0, 1]
    ]);
  });

  testWidgets('orientation and text size changes preserve selected chapters',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final names = ['One', 'Two', 'Three'];
    final submissions = <List<int>>[];
    await open(tester, names, [], submissions.add);
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(568, 320);
    await open(tester, names, [], submissions.add, textScale: 2);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(320, 568);
    await open(tester, names, [], submissions.add);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(button('下载选择'));
    expect(submissions, [
      [2]
    ]);
  });

  test('batch selection tooltips have Traditional Chinese and English entries',
      () {
    final translations =
        jsonDecode(File('assets/translation.json').readAsStringSync()) as Map;
    expect(translations['zh_TW']['清空选择'], '清空選擇');
    expect(translations['zh_TW']['反选'], '反選');
    expect(translations['en_US']['清空选择'], 'Clear selection');
    expect(translations['en_US']['反选'], 'Invert selection');
  });

  for (final size in [
    const Size(320, 568),
    const Size(568, 320),
    const Size(1280, 800)
  ]) {
    testWidgets(
        'large text and batch tools fit the original bottom sheet $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final submissions = <List<int>>[];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        builder: (_) => SelectDownloadChapter(
                            List.generate(20, (i) => 'Chapter ${i + 1}'),
                            submissions.add,
                            const [1],
                            title: 'Select chapters for translation',
                            allLabel: 'Translate all',
                            selectedLabel: 'Translate selected')),
                    child: const Text('Open')))),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final scrollable = find.descendant(
          of: find.byType(SelectDownloadChapter),
          matching: find.byType(Scrollable));
      await tester.scrollUntilVisible(tool('全选'), 80, scrollable: scrollable);
      await tester.tap(tool('全选'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(submissions, isEmpty);
      for (final label in ['全选', '清空选择', '反选']) {
        final rect = tester.getSize(tool(label));
        expect(rect.width, greaterThanOrEqualTo(48));
        expect(rect.height, greaterThanOrEqualTo(48));
      }
      await tester.scrollUntilVisible(button('Translate selected'), 80,
          scrollable: scrollable, maxScrolls: 100);
      await tester.pumpAndSettle();
      final all = tester.getRect(button('Translate all'));
      final selected = tester.getRect(button('Translate selected'));
      expect(all.overlaps(selected), isFalse);
      expect(all.bottom, lessThanOrEqualTo(size.height));
      expect(selected.bottom, lessThanOrEqualTo(size.height));
      await tester.tap(button('Translate selected'));
      expect(submissions.single, [
        for (var i = 0; i < 20; i++)
          if (i != 1) i
      ]);
    });
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:photo_view/photo_view.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/pages/image_favorites.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late Directory directory;
  late String path;
  late String imagePath;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pica_image_groups_ui_');
    path = '${directory.path}/history.db';
    imagePath = '${directory.path}/fixture.png';
    await File(imagePath)
        .writeAsBytes(image.encodePng(image.Image(width: 8, height: 12)));
    await HistoryManager().init(databasePath: path, importLegacy: false);
    final db = sqlite3.open(path);
    for (final row in [
      ('nhentai-a', 'Alpha', 1),
      ('nhentai-a', 'Alpha', 2),
      ('nhentai-b', 'Beta', 1),
      ('unknown', 'Unknown', 1)
    ]) {
      db.execute('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
          [row.$1, row.$2, imagePath, 1, row.$3, '{}']);
    }
    db.dispose();
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    HistoryManager().close();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await directory.delete(recursive: true);
  });

  void write(String sql, [List<Object?> args = const []]) {
    final db = sqlite3.open(path);
    try {
      db.execute(sql, args);
    } finally {
      db.dispose();
    }
  }

  Future<void> open(WidgetTester tester,
      {bool realImages = false,
      Size size = const Size(800, 600),
      double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => OverlayWidget(MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!)),
      home: ImageFavoritesPage(
          tileBuilder: realImages
              ? null
              : (_, image) =>
                  Center(child: Text('tile-${image.id}-${image.page}'))),
    ));
    await tester.pumpAndSettle();
  }

  void testGroupsWidgets(
      String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      // SQLite maintenance and file image decoding share real asynchronous
      // work; keep their queue outside per-test FakeAsync scopes.
      await tester.runAsync(() async {
        try {
          await body(tester);
        } finally {
          hideAllMessages();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
          await DataMaintenance.waitForIdle();
        }
      });
    });
  }

  Future<void> groups(WidgetTester tester) async {
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
  }

  testGroupsWidgets(
      'single and grouped views share data while filters and search '
      'keep their own display scope', (tester) async {
    await open(tester);
    expect(find.text('tile-nhentai-a-1'), findsOneWidget);
    await groups(tester);
    expect(find.text('漫画 (3)'), findsOneWidget);
    expect(find.text('2 张'), findsOneWidget);
    expect(find.text('tile-nhentai-a-1'), findsNothing);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '2');
    await tester.enterText(find.byType(TextFormField).last, '1');
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('范围无效'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).last, '2');
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('漫画 (1)'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);
    await tester.tap(find.text('单图'));
    await tester.pumpAndSettle();
    expect(find.text('tile-nhentai-b-1'), findsOneWidget);
    await groups(tester);
    expect(find.text('漫画 (1)'), findsOneWidget);
    expect(ImageFavoriteManager.length, 4);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets(
      'group navigation preserves query and sorting when returning',
      (tester) async {
    await open(tester);
    await groups(tester);
    await tester.tap(find.byTooltip('排序'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('收藏数量从少到多'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Beta')).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('Alpha')).dy));
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Alpha');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('漫画 (1)'), findsOneWidget);
    await tester.tap(find.text('Alpha').last);
    await tester.pumpAndSettle();
    expect(find.text('tile-nhentai-a-1'), findsOneWidget);
    expect(find.text('tile-nhentai-a-2'), findsOneWidget);
    expect(find.text('tile-nhentai-b-1'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('漫画 (1)'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Alpha');
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets(
      'whole-group deletion confirms exact counts and preserves '
      'new images added while the dialog is open', (tester) async {
    await open(tester);
    await groups(tester);
    await tester.tap(find.byTooltip('选择漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选漫画的图片收藏'));
    await tester.pumpAndSettle();
    expect(find.text('删除所选漫画的图片收藏 (1 部漫画，2 张)？'), findsOneWidget);
    write('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
        ['nhentai-a', 'Alpha', imagePath, 1, 3, '{}']);
    await tester.tap(find.widgetWithText(TextButton, '确认'));
    await tester.pumpAndSettle();
    expect(ImageFavoriteManager.length, 3);
    expect(ImageFavoriteManager.exist('nhentai-a', 1, 3), isTrue);
    expect(ImageFavoriteManager.exist('nhentai-b', 1, 1), isTrue);
    expect(await File(imagePath).exists(), isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('漫画 (3)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets(
      'single-image bulk deletion rolls back on failure and retries',
      (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('选择图片'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选图片'));
    await tester.pumpAndSettle();
    expect(find.text('删除所选图片收藏 (1)？'), findsOneWidget);
    write('''create trigger reject_bulk before delete on image_favorites
      begin select raise(abort, 'fixture failure'); end;''');
    await tester.tap(find.widgetWithText(TextButton, '确认'));
    await tester.pumpAndSettle();
    expect(find.text('操作失败'), findsOneWidget);
    expect(ImageFavoriteManager.length, 4);
    write('drop trigger reject_bulk;');
    await tester.tap(find.widgetWithText(TextButton, '确认'));
    await tester.pumpAndSettle();
    expect(ImageFavoriteManager.length, 3);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets(
      'bulk deletion blocks duplicate actions and back, then '
      'closes only its own confirmation', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('选择图片'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选图片'));
    await tester.pumpAndSettle();
    final entered = Completer<void>();
    final gate = Completer<void>();
    final blocking = DataMaintenance.run(() async {
      entered.complete();
      await gate.future;
    });
    await entered.future;
    try {
      final action = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确认'))
          .onPressed!;
      action();
      action();
      await tester.pump();
      expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
              .onPressed,
          isNull);
      await App.navigatorKey.currentState!.maybePop<void>();
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      unawaited(showDialog<void>(
          context: tester.element(find.byType(AlertDialog)),
          builder: (_) => const AlertDialog(title: Text('Foreground dialog'))));
      await tester.pump();
    } finally {
      gate.complete();
      await blocking;
    }
    await tester.pumpAndSettle();
    expect(find.text('Foreground dialog'), findsOneWidget);
    expect(find.text('确认删除'), findsNothing);
    expect(ImageFavoriteManager.length, 3);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });

  testGroupsWidgets(
      'unknown-source favorites remain viewable from the local file',
      (tester) async {
    await open(tester, realImages: true);
    await groups(tester);
    await tester.tap(find.text('Unknown'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<IconButton>(find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == '原作品'))
            .onPressed,
        isNull);
    await tester.tap(find.byType(FavoriteImageTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await precacheImage(
        tester.widget<PhotoView>(find.byType(PhotoView)).imageProvider!,
        tester.element(find.byType(PhotoView)));
    await tester.pumpAndSettle();
    expect(find.text('图片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets(
      'group pages load beyond the first batch and preserve '
      'scroll position after returning from a book', (tester) async {
    write('delete from image_favorites;');
    final db = sqlite3.open(path);
    for (var i = 0; i < 130; i++) {
      final suffix = i.toString().padLeft(3, '0');
      db.execute('insert into image_favorites values (?, ?, ?, ?, ?, ?);',
          ['nhentai-z$suffix', 'Title $suffix', imagePath, 1, 1, '{}']);
    }
    db.dispose();
    await open(tester);
    await groups(tester);
    expect(find.text('漫画 (130)'), findsOneWidget);
    final scrollable = find.descendant(
        of: find.byType(GridView).last, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('Title 129'), 500,
        scrollable: scrollable, maxScrolls: 40);
    await tester.pumpAndSettle();
    final offset =
        tester.widget<GridView>(find.byType(GridView).last).controller!.offset;
    expect(offset, greaterThan(0));
    await tester.tap(find.text('Title 129'));
    await tester.pumpAndSettle();
    expect(find.text('tile-nhentai-z129-1'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
        tester.widget<GridView>(find.byType(GridView).last).controller!.offset,
        offset);
    expect(find.text('漫画 (130)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets('late queries cannot overwrite the newest keyword',
      (tester) async {
    await open(tester);
    await groups(tester);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    final entered = Completer<void>();
    final blocking = DataMaintenance.run(() async {
      entered.complete();
      await gate.future;
    });
    await entered.future;
    try {
      await tester.enterText(find.byType(TextField), 'Alpha');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Beta');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    } finally {
      gate.complete();
      await blocking;
    }
    await tester.pumpAndSettle();
    expect(find.text('漫画 (1)'), findsOneWidget);
    expect(find.text('Beta'), findsNWidgets(2));
    expect(find.text('Alpha'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets('original comic navigation uses explicit source identity',
      (tester) async {
    final previousSources = ComicSource.sources;
    ComicSource.sources = [
      ComicSource.named(
          name: 'Fixture',
          key: 'fixture',
          filePath: 'test',
          comicPageBuilder: (_, id, __) =>
              Scaffold(appBar: AppBar(), body: Text('original-$id')))
    ];
    addTearDown(() => ComicSource.sources = previousSources);
    write('insert into image_favorites values (?, ?, ?, ?, ?, ?);', [
      'legacy-id',
      'Explicit source',
      imagePath,
      1,
      1,
      jsonEncode({'sourceKey': 'fixture', 'comicId': 'real-comic'})
    ]);
    await open(tester);
    await groups(tester);
    await tester.tap(find.text('Explicit source'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('原作品'));
    await tester.pumpAndSettle();
    expect(find.text('original-real-comic'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testGroupsWidgets('narrow layout and large text keep group controls usable',
      (tester) async {
    await open(tester, size: const Size(320, 640), textScale: 1.6);
    await groups(tester);
    await tester.tap(find.byTooltip('选择漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择已加载的漫画'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    expect(find.text('最少收藏数量'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(640, 320);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

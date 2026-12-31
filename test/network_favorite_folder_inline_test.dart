import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  AppTranslation.translations = const {};

  testWidgets('multi-folder favorites open a folder inside the same page',
      (tester) async {
    final data = FavoriteData(
      key: 'test',
      title: 'Test',
      multiFolder: true,
      loadComic: (page, [folder]) async => Res(
        [
          CustomComic(
              'Folder comic $folder', '', '', '42', const [], '', 'test')
        ],
        subData: 1,
      ),
      loadFolders: ([_]) async =>
          const Res({'7': 'Folder seven', '8': 'Folder eight'}),
    );
    final source = ComicSource.named(
      name: 'test',
      key: 'test',
      filePath: 'test',
      favoriteData: data,
      comicTileBuilderOverride: (context, comic, _) => Text(comic.title),
    );
    ComicSource.sources.add(source);
    addTearDown(() => ComicSource.sources.remove(source));

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: NetworkFavoritePage(data),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Folder seven'));
    await tester.pumpAndSettle();

    // The folder content replaces the list in place: no new route is pushed,
    // the back button lives in the page header, and a route pop is not needed.
    expect(find.text('Folder comic 7'), findsOneWidget);
    expect(find.text('Folder seven'), findsOneWidget);
    expect(find.text('Folder eight'), findsNothing);
    expect(find.byTooltip('返回收藏夹列表'), findsOneWidget);
    expect(
        Navigator.of(tester.element(find.byType(NetworkFavoritePage))).canPop(),
        isFalse);

    await tester.tap(find.byTooltip('返回收藏夹列表'));
    await tester.pumpAndSettle();
    expect(find.text('Folder eight'), findsOneWidget);
    expect(find.text('Folder comic 7'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inline folder back button returns to the folder list',
      (tester) async {
    final data = FavoriteData(
      key: 'test',
      title: 'Test',
      multiFolder: true,
      loadComic: (page, [folder]) async => const Res([]),
      loadFolders: ([_]) async => const Res({'7': 'Folder seven'}),
    );
    final source = ComicSource.named(
      name: 'test',
      key: 'test',
      filePath: 'test',
      favoriteData: data,
    );
    ComicSource.sources.add(source);
    addTearDown(() => ComicSource.sources.remove(source));

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: NetworkFavoritePage(data),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Folder seven'));
    await tester.pumpAndSettle();
    expect(find.text('暂无收藏'), findsOneWidget);
    await tester.tap(find.byTooltip('返回收藏夹列表'));
    await tester.pumpAndSettle();
    expect(find.text('Folder seven'), findsOneWidget);
    expect(find.byTooltip('返回收藏夹列表'), findsNothing);
  });

  testWidgets('clearing the initial folder selection shows the folder list',
      (tester) async {
    final data = FavoriteData(
      key: 'test',
      title: 'Test',
      multiFolder: true,
      loadComic: (page, [folder]) async => const Res([]),
      loadFolders: ([_]) async => const Res({'7': 'Folder seven'}),
    );
    final source = ComicSource.named(
      name: 'test',
      key: 'test',
      filePath: 'test',
      favoriteData: data,
    );
    ComicSource.sources.add(source);
    addTearDown(() => ComicSource.sources.remove(source));

    Widget build(String? key) => MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: NetworkFavoritePage(
            data,
            key: const ValueKey('page'),
            initialFolderKey: key,
            initialFolderTitle: key == null ? null : 'Folder seven',
          ),
        );

    await tester.pumpWidget(build('7'));
    await tester.pumpAndSettle();
    expect(find.text('暂无收藏'), findsOneWidget);
    expect(find.text('Folder seven'), findsOneWidget);

    await tester.pumpWidget(build(null));
    await tester.pumpAndSettle();
    expect(find.text('暂无收藏'), findsNothing);
    expect(find.byTooltip('返回收藏夹列表'), findsNothing);
  });
}

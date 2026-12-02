import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/built_in/ehentai.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/network_search_page.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  test('EH folder and keyword are encoded once and all folders omit favcat',
      () {
    const base = 'https://example.com';
    expect(ehFavoritesUri(base, '-1', ' '), Uri.parse('$base/favorites.php'));
    expect(ehFavoritesUri(base, null, 'a').queryParameters, {'f_search': 'a'});
    expect(ehFavoritesUri(base, '3', '  x & 作者:+42  ').queryParameters,
        {'favcat': '3', 'f_search': 'x & 作者:+42'});
  });

  testWidgets('site results belong to the active query, folder and page',
      (tester) async {
    AppTranslation.translations = {};
    final pending = <(String, int), Completer<Res<List<BaseComic>>>>{};
    final seenFolders = <String?>[];
    final data = FavoriteData(
      key: 'test',
      title: 'Favorite',
      multiFolder: true,
      loadComic: (_, [folder]) => throw StateError('unexpected folder scan'),
      searchFavorites: (keyword, folder) {
        seenFolders.add(folder);
        return (page) => (pending[(keyword, page)] = Completer()).future;
      },
    );
    final source = ComicSource.named(
        name: 'test',
        key: 'test',
        filePath: 'test',
        comicTileBuilderOverride: (context, comic, options) => Text(comic.title));
    ComicSource.sources.add(source);
    addTearDown(() => ComicSource.sources.remove(source));
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: NetworkFavoriteSearchPage(data, 'test', 'Chosen folder',
            folderId: '7')));
    final field = find.byType(TextField);
    const old = ('old', 1);
    const fresh = ('fresh', 1);
    Future<void> submit(String word) async {
      await tester.enterText(field, word);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
    }

    BaseComic comic(String id) => CustomComic(id, '', '', id, [], '', 'test');
    await submit(old.$1);
    await submit(fresh.$1);
    pending[fresh]!.complete(Res([comic('current')], subData: 2));
    await tester.pumpAndSettle();
    pending[old]!.complete(Res([comic('stale')], subData: 8));
    await tester.pumpAndSettle();
    expect(find.text('current'), findsOneWidget);
    expect(find.text('stale'), findsNothing);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pump();
    pending[('fresh', 2)]!
        .complete(Res([comic('current'), comic('second')], subData: 2));
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    expect(find.text('current'), findsOneWidget);
    await tester.enterText(field, 'typing');
    await tester.pumpAndSettle();
    expect(find.text('current'), findsNothing);
    expect(seenFolders, ['7', '7']);
    expect(tester.takeException(), isNull);
  });
}

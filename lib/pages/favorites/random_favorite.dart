import 'dart:math';

import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/tools/translations.dart';

class _LocalComic extends CustomComic {
  _LocalComic(FavoriteItem item, String source)
      : super(item.name, item.author, item.coverPath, item.target, item.tags,
            '', source);

  @override
  bool get enableTagsTranslation =>
      const {'ehentai', 'hitomi', 'nhentai'}.contains(sourceKey);
}

typedef FavoritePick = ({String source, String id, String cover});

Iterable<FavoritePick> networkFavoritePicks(
    String source, Iterable<BaseComic> items) sync* {
  for (final item in items) {
    if (isBlocked(item) == null) {
      yield (source: source, id: item.id, cover: item.cover);
    }
  }
}

Iterable<FavoritePick> localFavoritePicks(Iterable<FavoriteItem> items) sync* {
  for (final item in items) {
    final source = item.type.comicSourceOrNull;
    if (source == null || isBlocked(_LocalComic(item, source.key)) != null) {
      continue;
    }
    yield (source: source.key, id: item.target, cover: item.coverPath);
  }
}

class FavoriteDraw {
  FavoriteDraw(Iterable<FavoritePick> picks, {Random? random})
      : _random = random ?? Random() {
    final seen = <(String, String)>{};
    for (final pick in picks) {
      if (seen.add((pick.source, pick.id))) _items.add(pick);
    }
  }

  final Random _random;
  final _items = <FavoritePick>[];
  int? _last;

  int get length => _items.length;

  FavoritePick? next() {
    if (_items.isEmpty) return null;
    final last = _last;
    var index = 0;
    if (last == null) {
      index = _random.nextInt(length);
    } else if (length > 1) {
      index = _random.nextInt(length - 1);
      if (index >= last) index++;
    }
    _last = index;
    return _items[index];
  }
}

void openRandomFavorite(BuildContext context, Iterable<FavoritePick> picks) {
  final draw = FavoriteDraw(picks);
  final first = draw.next();
  if (first == null) {
    showToast(message: '当前范围没有可打开的作品'.tl);
    return;
  }
  App.to(context, () => _RandomFavoritePage(draw, first));
}

class _RandomFavoritePage extends StatefulWidget {
  const _RandomFavoritePage(this.draw, this.first);

  final FavoriteDraw draw;
  final FavoritePick first;

  @override
  State<_RandomFavoritePage> createState() => _RandomFavoritePageState();
}

class _RandomFavoritePageState extends State<_RandomFavoritePage> {
  late var current = widget.first;

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Positioned.fill(
        child: ComicPage(
          key: ValueKey((current.source, current.id)),
          sourceKey: current.source,
          id: current.id,
          cover: current.cover,
        ),
      ),
      if (widget.draw.length > 1)
        Positioned(
          right: 16,
          bottom: 16,
          child: SafeArea(
            child: FloatingActionButton.small(
              heroTag: null,
              tooltip: '换一本'.tl,
              onPressed: () => setState(() => current = widget.draw.next()!),
              child: const Icon(Icons.shuffle),
            ),
          ),
        ),
    ]);
  }
}

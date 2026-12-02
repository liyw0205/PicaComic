import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/favorites/random_favorite.dart';

void main() {
  const first = (source: 'a', id: '1', cover: 'old');
  const duplicate = (source: 'a', id: '1', cover: 'new');
  const other = (source: 'b', id: '1', cover: 'new');

  test('empty and single favorite folders', () {
    expect(FavoriteDraw([]).next(), isNull);
    final draw = FavoriteDraw([first, duplicate]);
    expect(draw.length, 1);
    expect(draw.next(), first);
    expect(draw.next(), first);
  });

  test('repeated draws preserve source identity and avoid the previous work',
      () {
    final draw = FavoriteDraw([first, duplicate, other], random: Random(7));
    expect(draw.length, 2);
    var last = draw.next();
    for (var i = 0; i < 20; i++) {
      final next = draw.next();
      expect(next, isNot(last));
      expect([first, other], contains(next));
      last = next;
    }
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';

FollowUpdateSnapshot _snapshot(List<String>? ids,
        {String source = 'jm',
        String comic = 'book',
        String title = 'Book',
        String cover = 'cover',
        String? time,
        Map<String, String> titles = const {}}) =>
    FollowUpdateSnapshot(
      sourceKey: source,
      comicId: comic,
      title: title,
      cover: cover,
      chapters: ids == null
          ? null
          : [
              for (var i = 0; i < ids.length; i++)
                FollowUpdateChapter(
                    id: ids[i],
                    title: titles[ids[i]] ?? ids[i],
                    readerEpisode: i + 1),
            ],
      updatedAt: parseFollowUpdateTime(time),
    );

void main() {
  test('first reliable check establishes a baseline without new chapter alerts',
      () {
    final change = _snapshot(['one', 'two']).compareWith(null);
    expect(change.change, FollowUpdateChange.baseline);
    expect(change.added, isEmpty);
  });

  test('replacing one chapter at equal count detects added and removed IDs',
      () {
    final change =
        _snapshot(['one', 'three']).compareWith(_snapshot(['one', 'two']));
    expect(change.change, FollowUpdateChange.chaptersAdded);
    expect(change.added.map((chapter) => chapter.id), ['three']);
    expect(change.removed, ['two']);
    expect(change.reordered, isFalse);
    expect(change.added.single.readerEpisode, 2);
  });

  test('renaming reordering and deletion are information changes', () {
    final change = _snapshot(['three', 'one'], titles: {'one': 'Renamed'})
        .compareWith(_snapshot(['one', 'two', 'three']));
    expect(change.change, FollowUpdateChange.informationChanged);
    expect(change.added, isEmpty);
    expect(change.removed, ['two']);
    expect(change.renamed, ['one']);
    expect(change.reordered, isTrue);
  });

  test('inserting a chapter does not falsely reorder the existing chapters',
      () {
    final change =
        _snapshot(['one', 'new', 'two']).compareWith(_snapshot(['one', 'two']));
    expect(change.change, FollowUpdateChange.chaptersAdded);
    expect(change.added.single.id, 'new');
    expect(change.reordered, isFalse);
  });

  test('title cover and explicit timestamp changes do not create chapters', () {
    final old = _snapshot(['one'], time: '2026-12-01T00:00:00Z');
    for (final current in [
      _snapshot(['one'], title: 'Renamed'),
      _snapshot(['one'], cover: 'new-cover'),
      _snapshot(['one'], time: '2026-12-02T00:00:00Z'),
    ]) {
      final change = current.compareWith(old);
      expect(change.change, FollowUpdateChange.informationChanged);
      expect(change.added, isEmpty);
    }
  });

  test('timestamp-only checks classify changed metadata without chapter claims',
      () {
    final change = _snapshot(null, time: '2026-12-02T00:00:00Z')
        .compareWith(_snapshot(null, time: '2026-12-01T00:00:00Z'));
    expect(change.change, FollowUpdateChange.informationChanged);
    expect(change.timestampChanged, isTrue);
    expect(change.added, isEmpty);
  });

  test('newly supported chapter evidence does not notify all old chapters', () {
    final old = _snapshot(null, time: '2026-12-01T00:00:00Z');
    final change = _snapshot(['one', 'two'], time: '2026-12-01T00:00:00Z')
        .compareWith(old);
    expect(change.change, FollowUpdateChange.unchanged);
    expect(change.added, isEmpty);
  });

  test('missing chapter evidence cannot replace a known successful baseline',
      () {
    final old = _snapshot(['one', 'two']);
    final change =
        _snapshot(null, time: '2026-12-02T00:00:00Z').compareWith(old);
    expect(change.change, FollowUpdateChange.unavailable);
    expect(change.added, isEmpty);
    expect(old.chapters!.map((chapter) => chapter.id), ['one', 'two']);
  });

  test('sources with no evidence remain unavailable instead of succeeding', () {
    final unknown = _snapshot(null);
    expect(unknown.canCheck, isFalse);
    expect(unknown.compareWith(null).change, FollowUpdateChange.unavailable);
    expect(unknown.compareWith(_snapshot(null)).change,
        FollowUpdateChange.unavailable);
  });

  test('a complete empty snapshot reports deletion instead of new chapters',
      () {
    final change = _snapshot([]).compareWith(_snapshot(['one']));
    expect(change.change, FollowUpdateChange.informationChanged);
    expect(change.removed, ['one']);
    expect(change.added, isEmpty);
  });

  test('same ID across sources and different IDs cannot share a baseline', () {
    final old = _snapshot(['one']);
    expect(() => _snapshot(['one'], source: 'htmanga').compareWith(old),
        throwsFormatException);
    expect(() => _snapshot(['one'], comic: 'other').compareWith(old),
        throwsFormatException);
    expect(_snapshot(['one']).compareWith(old).change,
        FollowUpdateChange.unchanged);
  });

  test('snapshot round trip preserves identities navigation and UTC timestamps',
      () {
    final original =
        _snapshot(['id:one', 'id|two'], time: '2026-12-03T08:30:00+08:00');
    final restored = FollowUpdateSnapshot.fromJson(
        jsonDecode(jsonEncode(original.toJson())));
    expect(restored.key, original.key);
    expect(restored.updatedAt, DateTime.utc(2026, 12, 3, 0, 30));
    expect(restored.chapters![1].readerEpisode, 2);
    expect(restored.compareWith(original).change, FollowUpdateChange.unchanged);
    expect(() => restored.chapters!.clear(), throwsUnsupportedError);
  });

  test('duplicate or invalid chapter data cannot become a baseline', () {
    expect(() => _snapshot(['same', 'same']), throwsFormatException);
    expect(() => _snapshot(['']), throwsFormatException);
    expect(() => FollowUpdateChapter(id: 'one', title: '', readerEpisode: 0),
        throwsFormatException);
    final json = _snapshot(['one', 'two']).toJson();
    (json['chapters'] as List)[1]['readerEpisode'] = 1;
    expect(() => FollowUpdateSnapshot.fromJson(json), throwsFormatException);
  });

  test('timestamp validation requires an explicit zone and real calendar date',
      () {
    for (final value in [
      null,
      '',
      '2026-12-03',
      '2026-12-03T08:30:00',
      '2026-02-30T00:00:00Z',
      '2026-13-01T00:00:00Z',
      '2026-12-03T24:00:00Z',
      '2026-12-03T00:00:00+25:00',
      '2026-12-03T00:00:00+08:60',
    ]) {
      expect(parseFollowUpdateTime(value), isNull, reason: '$value');
    }
    expect(parseFollowUpdateTime('2024-02-29T23:59:59.123Z'),
        DateTime.utc(2024, 2, 29, 23, 59, 59, 123));
    final json = _snapshot(['one']).toJson()..['updatedAt'] = '2026-02-30';
    expect(() => FollowUpdateSnapshot.fromJson(json), throwsFormatException);
  });
}

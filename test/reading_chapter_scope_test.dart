import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  ChapterReadScope? scope(ReadingData data) => data.chapterReadScope;

  test('JM chapter states use real IDs instead of display positions', () {
    final data = JmReadingData('Title', '42', ['11', '22'], ['One', 'Two']);
    expect(scope(data)!.work, (source: 'jm', id: '42'));
    expect(scope(data)!.chapterKeys, ['s:11', 's:22']);
    final reordered = JmReadingData('Title', '42', ['22', '11'], ['X', 'Y']);
    expect(scope(reordered)!.chapterKeys, ['s:22', 's:11']);
  });

  test('legacy Picacg uses the complete ordered titles including duplicates',
      () {
    final titles = ['Same', 'Same', 'Three'];
    final data = PicacgReadingData('Title', '42', titles);
    titles[0] = 'Changed';
    final expected = ChapterReadScope.positional(
        (source: 'picacg', id: '42'), ['Same', 'Same', 'Three']);
    expect(scope(data)!.chapterKeys, expected.chapterKeys);
    expect(scope(data)!.length, 3);
    expect(scope(PicacgReadingData('Title', '42', titles))!.chapterKeys,
        isNot(expected.chapterKeys));
  });

  test('Picacg stable chapters do not use title identities', () {
    final data = PicacgReadingData.fromChapters(
        'Title', '42', {'a': 'Same', 'b': 'Same'});
    expect(scope(data)!.chapterKeys, ['s:a', 's:b']);
    expect(scope(data)!.work, (source: 'picacg', id: '42'));
  });

  test('custom source states are isolated even when the source is removed', () {
    final first = CustomReadingData('42', 'Title', null, {'a': 'One'},
        sourceKeyOverride: 'custom-a');
    final second = CustomReadingData('42', 'Title', null, {'a': 'One'},
        sourceKeyOverride: 'custom-b');
    expect(scope(first)!.work, (source: 'custom-a', id: '42'));
    expect(scope(second)!.work, (source: 'custom-b', id: '42'));
    expect(scope(first)!.chapterKeys, ['s:a']);
  });

  test('HT marks use their canonical source without changing network identity',
      () {
    final data = HtReadingData('Title', '42', {'a': 'One', 'b': 'Two'});
    expect(data.sourceKey, 'htManga');
    expect(scope(data)!.work, (source: 'htmanga', id: '42'));
    expect(scope(data)!.chapterKeys, ['s:a', 's:b']);
  });

  test('sources without chapter directories do not invent a chapter', () {
    expect(scope(NhentaiReadingData('Title', '42')), isNull);
    expect(scope(HtReadingData('Title', '42')), isNull);
    expect(
        scope(CustomReadingData('42', 'Title', null, null,
            sourceKeyOverride: 'custom')),
        isNull);
    expect(scope(PicacgReadingData('Title', '42', [])), isNull);
  });

  test('unknown book or chapter identities disable new chapter operations', () {
    expect(scope(JmReadingData('Title', '', ['a'], ['One'])), isNull);
    expect(scope(JmReadingData('Title', '42', [''], ['One'])), isNull);
    expect(
        scope(CustomReadingData('42', 'Title', null, {'a': 'One'},
            sourceKeyOverride: '')),
        isNull);
    expect(scope(CustomReadingData('42', 'Title', null, {'a': 'One'})), isNull);
    expect(
        scope(CustomReadingData('42', 'Title', null, {'a': 'One'},
            sourceKeyOverride: ' ')),
        isNull);
  });
}

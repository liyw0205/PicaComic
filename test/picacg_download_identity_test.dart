import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:sqlite3/sqlite3.dart';

const _id = 'abcdef1234567890abcdef12';
const _names = ['Same', 'Two', 'Three'];
const _ids = ['one', 'two', 'three'];

ComicItem _comic(List<String> names, List<String>? ids) => ComicItem(
      Profile('creator', '', '', 0, 0, 'author', '', false, null, null),
      'Fixture',
      '',
      '',
      'author',
      '',
      const [],
      const [],
      0,
      0,
      false,
      false,
      names.length,
      _id,
      3,
      '',
      List.of(names),
      const [],
      chapterIds: ids == null ? null : List.of(ids),
    );

class _Network extends PicacgNetwork {
  _Network() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);
  List<PicaEpisode> episodes = [
    for (var i = 0; i < _names.length; i++)
      PicaEpisode(_ids[i], _names[i], i + 1),
  ];
  bool failEpisodes = false, failPages = false;
  final pageRequests = <(String?, int)>[];

  @override
  Future<Res<List<PicaEpisode>>> getEpisodes(String id) async => failEpisodes
      ? const Res.error('fixture episodes failure')
      : Res(List.of(episodes));

  @override
  Future<Res<List<String>>> getComicContentForChapter(
      String id, String chapterId, int order) async {
    pageRequests.add((chapterId, order));
    return failPages
        ? const Res.error('fixture pages failure')
        : const Res(['https://fixture.test/page.jpg']);
  }

  @override
  Future<Res<List<String>>> getComicContent(String id, int order,
      {String? expectedChapterId}) async {
    pageRequests.add((expectedChapterId, order));
    return failPages
        ? const Res.error('fixture pages failure')
        : const Res(['https://fixture.test/page.jpg']);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = DownloadManager();
  late Directory root;
  late String oldPath;
  late PicacgNetwork? oldNetwork;
  late _Network network;

  setUp(() async {
    await manager.dispose();
    manager.downloading.clear();
    root = await Directory.systemTemp.createTemp('pica-download-identity-');
    oldPath = appdata.settings[22];
    appdata.settings[22] = root.path;
    oldNetwork = PicacgNetwork.cache;
    network = _Network();
    PicacgNetwork.cache = network;
  });

  tearDown(() async {
    await manager.dispose();
    manager.path = null;
    appdata.settings[22] = oldPath;
    PicacgNetwork.cache = oldNetwork;
    await root.delete(recursive: true);
  });

  DownloadedComic stored({List<String>? ids = const ['one', 'two']}) =>
      DownloadedComic(_comic(_names.take(2).toList(), ids),
          _names.take(2).toList(), 1, [0]);

  File getOldFile() => File('${root.path}/book/1/old.txt');

  Future<void> install(DownloadedComic item, {bool legacy = false}) async {
    final json = item.toJson();
    if (legacy) {
      (json['comicItem'] as Map)
        ..remove('eps')
        ..remove('chapterIds');
    }
    final db = sqlite3.open('${root.path}/download.db');
    db.execute('create table download (id text primary key, title text, '
        'subtitle text, time int, directory text, size int, json text)');
    db.execute('insert into download values (?, ?, ?, ?, ?, ?, ?)',
        [_id, 'Fixture', 'author', 1, 'book', 1, jsonEncode(json)]);
    db.dispose();
    final file = getOldFile();
    await file.create(recursive: true);
    await file.writeAsString('original chapter one');
    await manager.init();
  }

  PicDownloadingItem task(ComicItem comic, [List<int> selected = const [1]]) =>
      PicDownloadingItem(
          comic, List.of(selected), () {}, () {}, () async {}, _id)
        ..directory = 'book';

  PicDownloadingItem recovered(ComicItem comic) => PicDownloadingItem.fromMap({
        'type': 0,
        'id': _id,
        'comic': comic.toJson(),
        '_eps': comic.eps,
        '_downloadEps': [1],
        '_downloadedNum': 1,
        '_downloadingEp': 1,
        'index': 0,
        'directory': 'book',
        'finishedTasks': <String>[],
        'links': {
          '2': ['https://fixture.test/page.jpg']
        },
      }, () {}, () {}, () async {}, _id);

  Future<void> expectOriginal(List<String>? ids) async {
    expect(await getOldFile().readAsString(), 'original chapter one');
    final item = await manager.getComicOrNull(_id) as DownloadedComic;
    expect(item.downloadedEps, [0]);
    expect(item.comicItem.chapterIds, ids);
  }

  test('download rejects changed old IDs before requesting any new pages',
      () async {
    await install(stored());
    network.episodes[0] = const PicaEpisode('replacement', 'Same', 1);
    final downloading = task(_comic(_names, ['replacement', 'two', 'three']));
    await expectLater(downloading.getLinks(), throwsStateError);
    expect(network.pageRequests, isEmpty);
    await expectOriginal(['one', 'two']);
  });

  test('recovered completion rejects changed IDs without modifying old files',
      () async {
    await install(stored());
    final downloading =
        recovered(_comic(_names, ['replacement', 'two', 'three']));
    await expectLater(downloading.toDownloadedItem(), throwsStateError);
    await expectOriginal(['one', 'two']);
  });

  test(
      'legacy files remain unknown while safe supplemental downloads still work',
      () async {
    await install(stored(ids: null), legacy: true);
    final downloading = task(_comic(_names, _ids));
    expect(await downloading.getLinks(), {
      2: ['https://fixture.test/page.jpg']
    });
    expect(network.pageRequests, [('two', 2)]);
    final merged = await downloading.toDownloadedItem() as DownloadedComic;
    expect(merged.downloadedEps, [0, 1]);
    expect(merged.comicItem.chapterIds, isNull);
    expect(merged.chapters, _names);
    expect(downloading.comic.chapterIds, _ids);
    await expectOriginal(null);
    manager.updateComic(_id, (_) => merged);
    await manager.dispose();
    await manager.init();
    final reopened = await manager.getComicOrNull(_id) as DownloadedComic;
    expect(reopened.comicItem.chapterIdsFor(reopened.chapters), isNull);
    expect(reopened.downloadedEps, [0, 1]);
    expect(await getOldFile().readAsString(), 'original chapter one');
  });

  test('known IDs allow appended chapters and renamed labels', () async {
    await install(stored());
    network.episodes[0] = const PicaEpisode('one', 'Renamed', 1);
    final downloading = task(_comic(_names.take(2).toList(), ['one', 'two']));
    await downloading.getLinks();
    final merged = await downloading.toDownloadedItem() as DownloadedComic;
    expect(merged.comicItem.chapterIdsFor(merged.chapters), _ids);
    expect(merged.chapters, ['Renamed', 'Two', 'Three']);
    expect(merged.downloadedEps, [0, 1]);
    await expectOriginal(['one', 'two']);
  });

  test('completion rechecks a record changed after link loading', () async {
    await install(stored());
    final downloading = task(_comic(_names, _ids));
    await downloading.getLinks();
    manager.updateComic(_id, (_) => stored(ids: ['replacement', 'two']));
    await expectLater(downloading.toDownloadedItem(), throwsStateError);
    await expectOriginal(['replacement', 'two']);
  });

  test('new downloads retain complete IDs through task and comic JSON reopen',
      () async {
    await manager.init();
    await Directory('${root.path}/book').create(recursive: true);
    final downloading = task(_comic(_names, _ids));
    await downloading.getLinks();
    downloading.links = {
      2: ['https://fixture.test/page.jpg']
    };
    final restored = PicDownloadingItem.fromMap(
        jsonDecode(jsonEncode(downloading.toMap())),
        () {},
        () {},
        () async {},
        _id);
    final merged = await restored.toDownloadedItem() as DownloadedComic;
    final reopened =
        DownloadedComic.fromJson(jsonDecode(jsonEncode(merged.toJson())));
    expect(reopened.comicItem.chapterIdsFor(reopened.chapters), _ids);
    expect(reopened.downloadedEps, [1]);
  });

  for (final selected in [
    <int>[],
    [-1],
    [3],
    [1, 1]
  ]) {
    test('invalid selection $selected cannot request pages', () async {
      final downloading = task(_comic(_names, _ids), selected);
      await expectLater(downloading.getLinks(), throwsStateError);
      expect(network.pageRequests, isEmpty);
    });
  }

  for (final failure in ['episodes', 'pages']) {
    test('$failure failure leaves the complete task metadata unchanged',
        () async {
      final original = _comic(_names.take(2).toList(), ['one', 'two']);
      final before = jsonEncode(original.toJson());
      final downloading = task(original);
      network.failEpisodes = failure == 'episodes';
      network.failPages = failure == 'pages';
      await expectLater(downloading.getLinks(), throwsStateError);
      expect(jsonEncode(original.toJson()), before);
      expect(downloading.eps, isEmpty);
    });
  }

  test('legacy positional selection rejects changed titles before any pages',
      () async {
    final downloading = task(_comic(['Same', 'Old second'], null));
    await expectLater(downloading.getLinks(), throwsStateError);
    expect(network.pageRequests, isEmpty);
  });

  test('refresh never guesses IDs for known labels of legacy downloaded files',
      () {
    final previous = stored(ids: null);
    final updated =
        refreshPicacgDownloadedChapters(previous, _names, chapterIds: _ids);
    expect(updated.comicItem.chapterIds, isNull);
    expect(updated.downloadedEps, [0]);
    expect(previous.chapters, ['Same', 'Two']);
    expect(previous.comicItem.eps, ['Same', 'Two']);
  });

  test('refresh validates stable IDs and positions even for identical titles',
      () {
    final previous = stored();
    for (final ids in [
      <String>[],
      ['one', 'one', 'three'],
      ['one', '', 'three'],
      ['replacement', 'two', 'three']
    ]) {
      expect(
          () => refreshPicacgDownloadedChapters(previous, _names,
              chapterIds: ids),
          throwsStateError);
    }
    expect(() => refreshPicacgDownloadedChapters(previous, _names),
        throwsStateError);
    final updated =
        refreshPicacgDownloadedChapters(previous, _names, chapterIds: _ids);
    expect(updated.comicItem.chapterIds, _ids);
    expect(previous.comicItem.chapterIds, ['one', 'two']);
    previous.downloadedChapters = [0, 0];
    expect(
        () =>
            refreshPicacgDownloadedChapters(previous, _names, chapterIds: _ids),
        throwsStateError);
  });
}

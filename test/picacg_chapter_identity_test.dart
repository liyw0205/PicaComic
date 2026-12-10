import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/image_loader/file_image_loader.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/picacg_network/methods.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/picacg/comic_page.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:sqlite3/sqlite3.dart';

class _Network extends PicacgNetwork {
  _Network() : super.forTesting(cachedNetworkFactory: CachedNetwork.new);
  final episodes = <Map<String, dynamic>>[
    {'_id': 'one', 'title': 'Same', 'order': 1},
    {'_id': 'two', 'title': 'Same', 'order': 2},
    {'_id': 'three', 'title': 'Third', 'order': 3},
  ];
  int episodeRequests = 0;
  int readerRequests = 0;

  @override
  Future<Res<List<String>>> getComicContentForChapter(
      String id, String chapterId, int order) async {
    readerRequests++;
    return const Res(['https://fixture.test/new-page.jpg']);
  }

  @override
  Future<Res<Map<String, dynamic>>> get(String url,
      {CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool log = true}) async {
    final uri = Uri.parse(url);
    if (uri.path.endsWith('/eps')) {
      episodeRequests++;
      return Res({
        'data': {
          'eps': {
            'pages': 1,
            'page': 1,
            'total': episodes.length,
            'docs': episodes.reversed.map(Map<String, dynamic>.of).toList(),
          }
        }
      });
    }
    if (uri.path == '/comics/book') {
      return Res({
        'data': {
          'comic': {
            '_id': 'book',
            '_creator': const {
              '_id': 'creator',
              'exp': 0,
              'level': 1,
              'name': 'Creator',
            },
            'thumb': const {
              'fileServer': 'https://fixture.test',
              'path': 'cover.jpg'
            },
            'title': 'Book',
            'categories': const <String>[],
            'tags': const <String>[],
            'epsCount': episodes.length,
            'pagesCount': episodes.length,
            'updated_at': '2026-12-10',
          }
        }
      });
    }
    return const Res.error('No fixture for this request');
  }
}

ReadingData _ordinary(ComicItem comic) {
  final page = PicacgComicPage(comic.id, '');
  StateController.put(ComicPageLogic<ComicItem>()..data = comic, tag: page.tag);
  try {
    return page.translationBook!;
  } finally {
    StateController.remove<ComicPageLogic<ComicItem>>(page.tag);
  }
}

class _Reader extends PicacgReadingData {
  _Reader(ComicItem comic, {bool legacy = false})
      : super(comic.title, comic.id, comic.eps,
            chapterIds: legacy ? null : comic.chapterIdsFor(comic.eps));

  int imageRequests = 0;

  @override
  Stream<DownloadProgress> loadImageNetwork(
      int ep, int page, String url) async* {
    imageRequests++;
    yield DownloadProgress(1, 1, url, 'fixture-network');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('actual ordinary detail shares stable chapter states with follow-up',
      () async {
    final network = _Network();
    final result = await network.getComicInfo('book');
    expect(result.error, isFalse, reason: result.errorMessage);
    final ordinary = _ordinary(result.data);
    final follow = PicacgReadingData.fromChapters(
        'Book', 'book', {'one': 'Same', 'two': 'Same', 'three': 'Third'});
    expect(ordinary.chapterReadScope!.work, follow.chapterReadScope!.work);
    expect(ordinary.chapterReadScope!.chapterKeys,
        follow.chapterReadScope!.chapterKeys);
    expect(network.episodeRequests, 1);
  });

  test('download metadata preserves the same identities after JSON reopen',
      () async {
    final comic = (await _Network().getComicInfo('book')).data;
    final saved = DownloadedComic(comic, comic.eps, 1, [0, 1, 2]).toJson();
    final restored = DownloadedComic.fromJson(saved);
    expect(_ordinary(restored.comicItem).chapterReadScope!.chapterKeys,
        ['s:one', 's:two', 's:three']);
  });

  test('legacy repeated titles keep all reader chapters and original names',
      () {
    final data = PicacgReadingData('Book', 'book', ['Same', 'Same', 'Third']);
    expect(data.eps.length, data.chapterReadScope!.length);
    expect(data.eps.values, ['Same', 'Same', 'Third']);
  });

  test('legacy unique titles keep existing translation page cache identities',
      () {
    final data = PicacgReadingData('Book', 'book', ['One', 'Two']);
    expect(data.translationPage(1, 0).chapter, 'One');
    expect(data.translationPage(2, 0).chapter, 'Two');
  });

  test('only complete unique IDs in consecutive order are trusted', () {
    for (final episodes in [
      <PicaEpisode>[],
      [const PicaEpisode(null, 'One', 1)],
      [const PicaEpisode(' ', 'One', 1)],
      [const PicaEpisode('one', 'One', null)],
      [const PicaEpisode('one', 'One', 2)],
      [const PicaEpisode('one', 'One', 1), const PicaEpisode('one', 'Two', 2)],
      [const PicaEpisode('one', 'One', 1), const PicaEpisode('two', 'Two', 3)],
    ]) {
      expect(picacgChapterIds(episodes), isNull, reason: '$episodes');
    }
    final episodes = [
      const PicaEpisode('one', 'Same', 1),
      const PicaEpisode('two', 'Same', 2)
    ];
    final ids = picacgChapterIds(episodes)!;
    episodes.clear();
    expect(ids, ['one', 'two']);
    expect(() => ids.add('three'), throwsUnsupportedError);
  });

  test('missing API IDs retain all legacy titles without inventing stable IDs',
      () async {
    final network = _Network();
    network.episodes[1].remove('_id');
    final result = await network.getComicInfo('book');
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data.chapterIds, isNull);
    final data = _ordinary(result.data);
    expect(data.eps!.values, ['Same', 'Same', 'Third']);
    expect(
        data.chapterReadScope!.chapterKeys.every((key) => key.startsWith('p:')),
        isTrue);
  });

  test('legacy download JSON remains readable with unknown stable identities',
      () async {
    final comic = (await _Network().getComicInfo('book')).data;
    final saved = DownloadedComic(comic, comic.eps, 1, [0]).toJson();
    (saved['comicItem'] as Map)
      ..remove('eps')
      ..remove('chapterIds');
    final restored = DownloadedComic.fromJson(saved);
    expect(restored.comicItem.eps, isEmpty);
    expect(restored.comicItem.chapterIdsFor(restored.eps), isNull);
    final data = PicacgReadingData(restored.name, restored.id, restored.eps);
    expect(data.eps.length, 3);
    expect(
        data.chapterReadScope!.chapterKeys.every((key) => key.startsWith('p:')),
        isTrue);
  });

  group('stable readers verify local chapter identities', () {
    final manager = DownloadManager();
    late Directory root;
    late String oldPath;
    late PicacgNetwork? oldNetwork;
    late _Network network;
    late ComicItem comic;

    setUp(() async {
      await manager.dispose();
      manager.downloading.clear();
      root = await Directory.systemTemp.createTemp('pica-reader-identity-');
      oldPath = appdata.settings[22];
      appdata.settings[22] = root.path;
      oldNetwork = PicacgNetwork.cache;
      network = _Network();
      PicacgNetwork.cache = network;
      comic = (await network.getComicInfo('book')).data;
    });

    tearDown(() async {
      await manager.dispose();
      manager.path = null;
      appdata.settings[22] = oldPath;
      PicacgNetwork.cache = oldNetwork;
      await root.delete(recursive: true);
    });

    Future<void> install(List<String>? ids,
        {List<int> downloaded = const [0]}) async {
      final savedComic = ComicItem.fromJson(comic.toJson())..chapterIds = ids;
      final item = DownloadedComic(savedComic, comic.eps, 1, downloaded);
      final db = sqlite3.open('${root.path}/download.db');
      db.execute('create table download (id text primary key, title text, '
          'subtitle text, time int, directory text, size int, json text)');
      db.execute('insert into download values (?, ?, ?, ?, ?, ?, ?)',
          ['book', 'Book', '', 1, 'book', 1, jsonEncode(item.toJson())]);
      db.dispose();
      for (final index in downloaded) {
        final file = File('${root.path}/book/${index + 1}/0.jpg');
        await file.create(recursive: true);
        await file.writeAsBytes([1, 2, 3]);
      }
      await manager.init();
    }

    for (final ids in [
      null,
      ['replacement', 'two', 'three']
    ]) {
      test(
          'unknown or mismatched $ids files cannot stand in for a stable chapter',
          () async {
        await install(ids);
        final data = _Reader(comic);
        final result = await data.loadEp(1);
        expect(result.data, ['https://fixture.test/new-page.jpg']);
        expect(data.checkEpDownloaded(1), isFalse);
        expect(network.readerRequests, 1);
        expect(data.createImageProvider(1, 0, result.data.first),
            isA<StreamImageProvider>());
        expect((await data.loadImage(1, 0, result.data.first).first).savePath,
            'fixture-network');
        expect(data.imageRequests, 1);
        expect(
            await File('${root.path}/book/1/0.jpg').readAsBytes(), [1, 2, 3]);
      });
    }

    test('matching local IDs continue reading offline without network requests',
        () async {
      await install(['one', 'two', 'three']);
      final data = _Reader(comic);
      expect((await data.loadEp(1)).data, ['']);
      expect(data.checkEpDownloaded(1), isTrue);
      expect(network.readerRequests, 0);
      expect(data.createImageProvider(1, 0, ''), isA<FileImageProvider>());
      expect((await data.loadImage(1, 0, '').first).savePath,
          '${root.path}/book/1/0.jpg');
      expect(data.imageRequests, 0);
    });

    test('direct legacy offline reading remains available without guessed IDs',
        () async {
      await install(null);
      final data = _Reader(comic, legacy: true);
      expect((await data.loadEp(1)).data, ['']);
      expect(data.checkEpDownloaded(1), isTrue);
      expect(network.readerRequests, 0);
      expect(data.createImageProvider(1, 0, ''), isA<FileImageProvider>());
      expect(data.imageRequests, 0);
    });

    test('mixed local identities stay consistent across chapters and rereading',
        () async {
      await install(['replacement', 'two', 'three'], downloaded: [0, 1]);
      final data = _Reader(comic);
      expect(
          (await data.loadEp(1)).data, ['https://fixture.test/new-page.jpg']);
      expect((await data.loadEp(2)).data, ['']);
      expect(data.downloadedEps, [1]);
      expect(data.createImageProvider(1, 0, 'network'),
          isA<StreamImageProvider>());
      expect(data.createImageProvider(2, 0, ''), isA<FileImageProvider>());
      expect(
          (await data.loadEp(1)).data, ['https://fixture.test/new-page.jpg']);
      expect(data.downloadedEps, [1]);
      expect(network.readerRequests, 2);
    });

    test('disabling local chapters never uses matching downloaded files',
        () async {
      await install(['one', 'two', 'three']);
      final data = _Reader(comic)..useDownloadedChapters = false;
      expect(
          (await data.loadEp(1)).data, ['https://fixture.test/new-page.jpg']);
      expect(data.downloadedEps, isEmpty);
      expect(data.createImageProvider(1, 0, 'network'),
          isA<StreamImageProvider>());
      expect(network.readerRequests, 1);
    });

    test('rereading rechecks local metadata instead of retaining stale matches',
        () async {
      await install(['one', 'two', 'three']);
      final data = _Reader(comic);
      expect((await data.loadEp(1)).data, ['']);
      manager.updateComic('book', (item) {
        final old = item as DownloadedComic;
        final changed = ComicItem.fromJson(old.comicItem.toJson())
          ..chapterIds = ['replacement', 'two', 'three'];
        return DownloadedComic(
            changed, old.chapters, old.size, old.downloadedChapters);
      });
      expect(
          (await data.loadEp(1)).data, ['https://fixture.test/new-page.jpg']);
      expect(data.checkEpDownloaded(1), isFalse);
      expect(network.readerRequests, 1);
      expect(await File('${root.path}/book/1/0.jpg').readAsBytes(), [1, 2, 3]);
    });
  });
}

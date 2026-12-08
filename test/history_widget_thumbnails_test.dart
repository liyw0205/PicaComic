import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/history_widget_thumbnails.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';

class _Downloaded extends Fake implements DownloadedItem {
  _Downloaded(this.type);
  @override
  final DownloadType type;
}

class _Downloads extends Fake implements DownloadManager {
  _Downloads(this.path);
  @override
  String? path;
  final comics = <String, DownloadedItem>{};
  final ids = <String>[];
  @override
  bool isExists(String id) => comics.containsKey(id);
  @override
  Future<DownloadedItem?> getComicOrNull(String id) async {
    ids.add(id);
    return comics[id];
  }

  @override
  File getCover(String id) => File('$path/cover.png');
  @override
  String generateId(String source, String id) => '$source-$id';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, cache, output;
  late List<ComicSource> oldSources;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('widget-thumbnails-');
    cache = await Directory('${root.path}/cache').create();
    output = Directory('${root.path}/history_widget');
    oldSources = ComicSource.sources;
    ComicSource.sources = [];
  });
  tearDown(() async {
    ComicSource.sources = oldSources;
    await root.delete(recursive: true);
  });

  History reading(String id,
          {int type = 0, String cover = 'https://cover.invalid'}) =>
      History(HistoryType(type), DateTime(2026), 'Title', 'Subtitle', cover, 1,
          2, id, {1}, 10);
  Future<File> png({int width = 480, int height = 960}) async {
    final pixels = image.Image(width: width, height: height);
    image.fill(pixels, color: image.ColorRgb8(255, 32, 64));
    return File('${root.path}/original.png')
        .writeAsBytes(image.encodePng(pixels));
  }

  test('disabled video source resolves namespaced download ID and local cover',
      () async {
    final video = R34Video(
        id: '42/fixture',
        title: 'Video',
        poster: 'https://cover.invalid/video',
        sources: []);
    final downloads = _Downloads(root.path)
      ..comics['rule34video-42'] = R34DownloadedVideo(video, '720p', 1);
    final cover = await png(width: 160, height: 90);
    await cover.copy('${root.path}/cover.png');
    final resolver = HistoryWidgetCoverResolver(
        downloads: downloads,
        findCache: (_) => throw StateError('Download should be preferred'));
    final found =
        await resolver.resolve(History.fromModel(model: video, ep: 0, page: 0));
    expect(found!.path, '${root.path}/cover.png');
    expect(downloads.ids, ['rule34video-42']);
  });

  test(
      'video raw cache works offline and wrong downloaded type cannot supply cover',
      () async {
    final cover = await png();
    final cached = await cover.copy('${cache.path}/video.png');
    final video = R34Video(
        id: '42/fixture',
        title: 'Video',
        poster: 'https://cover.invalid/video',
        sources: []);
    final downloads = _Downloads(root.path)
      ..comics['rule34video-42'] = _Downloaded(DownloadType.picacg);
    await cover.copy('${root.path}/cover.png');
    final keys = <String>[];
    final resolver = HistoryWidgetCoverResolver(
        downloads: downloads,
        cacheDirectory: cache,
        findCache: (key) async {
          keys.add(key);
          return key == video.poster ? cached.path : null;
        });
    expect(
        (await resolver
                .resolve(History.fromModel(model: video, ep: 0, page: 0)))!
            .path,
        cached.path);
    expect(keys, ['rule34video${video.poster}', video.poster]);
  });

  test(
      'real decoder downsizes pixels, deduplicates PNG and leaves source intact',
      () async {
    final original = await png();
    final before = await original.readAsBytes();
    final thumbnails = HistoryWidgetThumbnails(output);
    final name = await thumbnails.create(original);
    expect(name, matches(RegExp(r'^[a-f0-9]{64}\.png$')));
    final bytes = await File('${output.path}/$name').readAsBytes();
    expect(bytes.length, lessThanOrEqualTo(HistoryWidgetThumbnails.maxBytes));
    final decoded = image.decodePng(bytes)!;
    expect((decoded.width, decoded.height), (84, 168));
    final pixel = decoded.getPixel(42, 84);
    expect([pixel.r, pixel.g, pixel.b], [255, 32, 64]);
    expect(await thumbnails.create(original), name);
    expect(await output.list().length, 1);
    expect(await original.readAsBytes(), before);
  });

  test('small inputs are not enlarged and all aspect ratios stay bounded',
      () async {
    for (final size in [(12, 16), (960, 480), (1, 5000), (5000, 1)]) {
      final name = await HistoryWidgetThumbnails(output)
          .create(await png(width: size.$1, height: size.$2));
      final decoded =
          image.decodePng(await File('${output.path}/$name').readAsBytes())!;
      expect(decoded.width, inInclusiveRange(1, 120));
      expect(decoded.height, inInclusiveRange(1, 168));
      if (size == (12, 16)) expect((decoded.width, decoded.height), size);
    }
  });

  test('empty, corrupt, oversized and extreme pixel inputs do not write PNG',
      () async {
    final thumbnails = HistoryWidgetThumbnails(output);
    final file = File('${root.path}/bad');
    await file.writeAsBytes([]);
    await expectLater(thumbnails.create(file), throwsFormatException);
    await file.writeAsBytes([1, 2, 3]);
    await expectLater(thumbnails.create(file), throwsA(isA<Exception>()));
    final opened = await file.open(mode: FileMode.write);
    await opened.truncate(HistoryWidgetThumbnails.maxSourceBytes + 1);
    await opened.close();
    await expectLater(thumbnails.create(file), throwsFormatException);
    await expectLater(thumbnails.create(await png(width: 40000, height: 1)),
        throwsA(isA<Exception>()));
    expect(await output.exists(), isFalse);
  });

  test('input and widget directory links cannot write into other directories',
      () async {
    final original = await png(width: 2, height: 2);
    final link = Link('${root.path}/linked.png');
    await link.create(original.path);
    await expectLater(HistoryWidgetThumbnails(output).create(File(link.path)),
        throwsA(isA<FileSystemException>()));
    await Link(output.path).create(cache.path);
    await expectLater(HistoryWidgetThumbnails(output).create(original),
        throwsA(isA<FileSystemException>()));
    expect(await cache.list().length, 0);
    expect(await original.exists(), isTrue);
  });

  test('prune keeps snapshot PNG and unrelated files, never follows links',
      () async {
    final thumbnails = HistoryWidgetThumbnails(output);
    final name = await thumbnails.create(await png(width: 2, height: 2));
    final removedName = '${List.filled(64, 'b').join()}.png';
    await File('${output.path}/$removedName').writeAsBytes([1]);
    final outside = File('${root.path}/outside').writeAsBytes([7]);
    final linkedName = '${List.filled(64, 'c').join()}.png';
    await Link('${output.path}/$linkedName').create((await outside).path);
    await File('${output.path}/foreign.png').writeAsBytes([9]);
    final staging =
        await Directory('${output.path}/.pica-export-abandoned').create();
    await File('${staging.path}/output.tmp').writeAsBytes([3]);
    final entry = HistoryWidgetEntry.fromHistory(reading('id'));
    final snapshot = HistoryWidgetSnapshot(updatedAt: DateTime(2026), entries: [
      HistoryWidgetEntry.fromMap({...entry.toMap(), 'thumbnail': name})
    ]);
    await thumbnails.prune(snapshot);
    expect(await File('${output.path}/$name').exists(), isTrue);
    expect(await File('${output.path}/$removedName').exists(), isFalse);
    expect(await File('${output.path}/foreign.png').readAsBytes(), [9]);
    expect(await (await outside).readAsBytes(), [7]);
    expect(await staging.exists(), isFalse);
    await thumbnails.prune(null);
    expect(await File('${output.path}/$name').exists(), isFalse);
  });

  test('binary write failure reports failure and leaves original bytes intact',
      () async {
    final original = await png(width: 2, height: 2);
    final before = await original.readAsBytes();
    final thumbnails = HistoryWidgetThumbnails(output,
        writeBytes: (_, __) async => throw const FileSystemException('full'));
    await expectLater(
        thumbnails.create(original), throwsA(isA<FileSystemException>()));
    expect(await original.readAsBytes(), before);
    expect(await output.list().length, 0);
  });

  test(
      'builtin cache key matches source prefix and legacy URL without requests',
      () async {
    final cached = await File('${cache.path}/cover').writeAsBytes([1]);
    final keys = <String>[];
    final resolver = HistoryWidgetCoverResolver(
      cacheDirectory: cache,
      findCache: (key) async {
        keys.add(key);
        return key == 'https://cover.invalid' ? cached.path : null;
      },
    );
    expect((await resolver.resolve(reading('id')))!.path, cached.path);
    expect(keys, ['picacghttps://cover.invalid', 'https://cover.invalid']);
  });

  test('custom sources never fall back to another source raw URL cache',
      () async {
    final source =
        ComicSource.named(name: 'Custom', key: 'widget_custom', filePath: '');
    ComicSource.sources = [source];
    final keys = <String>[];
    final resolver = HistoryWidgetCoverResolver(
        cacheDirectory: cache,
        findCache: (key) async {
          keys.add(key);
          return null;
        });
    expect(await resolver.resolve(reading('id', type: source.intKey)), isNull);
    expect(keys, ['widget_customhttps://cover.invalid']);
    keys.clear();
    ComicSource.sources = [];
    expect(await resolver.resolve(reading('id', type: source.intKey)), isNull);
    expect(keys, isEmpty);
  });

  test('cached paths outside their root or symlink targets are not covers',
      () async {
    final outside = await File('${root.path}/outside').writeAsBytes([1]);
    final resolver = HistoryWidgetCoverResolver(
        cacheDirectory: cache, findCache: (_) async => outside.path);
    expect(await resolver.resolve(reading('id')), isNull);
    final link = Link('${cache.path}/cover');
    await link.create(outside.path);
    final linked = HistoryWidgetCoverResolver(
        cacheDirectory: cache, findCache: (_) async => link.path);
    expect(await linked.resolve(reading('id')), isNull);
  });

  test('every builtin download ID is checked against its completed source type',
      () async {
    final downloads = _Downloads(root.path);
    final cover = await File('${root.path}/cover.png').writeAsBytes([1]);
    final targets = [
      'id',
      'https://e-hentai.org/g/123/key/',
      '123',
      'https://hitomi.la/galleries/123.html',
      '123',
      '123'
    ];
    final ids = ['id', '123', 'jm123', 'hitomi123', 'Ht123', 'nhentai123'];
    final resolver = HistoryWidgetCoverResolver(
        downloads: downloads,
        findCache: (_) async => fail('completed cover should avoid cache'));
    for (var type = 0; type < 6; type++) {
      downloads.comics[ids[type]] = _Downloaded(DownloadType.values[type]);
      expect((await resolver.resolve(reading(targets[type], type: type)))!.path,
          cover.path);
    }
    expect(downloads.ids, ids);
    downloads.comics['id'] = _Downloaded(DownloadType.nhentai);
    final mismatched = HistoryWidgetCoverResolver(
        downloads: downloads, findCache: (_) async => null);
    expect(await mismatched.resolve(reading('id')), isNull);
  });

  test('custom completed cover requires both stable key and original comic ID',
      () async {
    final source =
        ComicSource.named(name: 'Custom', key: 'widget_custom', filePath: '');
    ComicSource.sources = [source];
    final downloads = _Downloads(root.path);
    await File('${root.path}/cover.png').writeAsBytes([1]);
    final comic = CustomDownloadedItem(0, [1], null, 'widget_custom-id',
        'Title', '', [], source.key, source.name, '', 'id');
    downloads.comics[comic.id] = comic;
    final resolver = HistoryWidgetCoverResolver(
        downloads: downloads, findCache: (_) async => null);
    expect(
        await resolver.resolve(reading('id', type: source.intKey)), isNotNull);
    downloads.comics[comic.id] = CustomDownloadedItem(0, [1], null, comic.id,
        'Other', '', [], 'other', 'Other source', '', 'id');
    expect(await resolver.resolve(reading('id', type: source.intKey)), isNull);
  });

  test('real local index cover stays offline and root removal stops resolution',
      () async {
    final media = await Directory('${root.path}/Book').create();
    final original = await File('${media.path}/1.png').writeAsBytes([1]);
    final index = LocalLibraryIndex('${root.path}/local.db');
    final images = LocalLibraryImages(
        documentAccess: (_) => fail('widget must not read document provider'));
    final location = LocalLibraryLocation.file(media.path, 'Book');
    final scope = await index.beginScan(location, LocalScanMode.book);
    final books = await LocalLibraryScanner(LocalFileDirectoryAccess())
        .scan(location.root, mode: LocalScanMode.book);
    await index.applyScan(scope, books);
    final book = index.books(index.roots.single.id).single;
    final resolver = HistoryWidgetCoverResolver(
        library: LocalLibrary(index, images),
        findCache: (_) async => fail('local file must not use cache'));
    expect((await resolver.resolve(reading(book.id, type: -1)))!.path,
        original.path);
    await index.remove(book.rootId);
    expect(await resolver.resolve(reading(book.id, type: -1)), isNull);
    expect(await original.readAsBytes(), [1]);
    index.close();
    images.close();
  });

  test('document covers use existing page cache and never open the provider',
      () async {
    const reference = 'content://provider/tree/books/document/books';
    const pageReference =
        'content://provider/tree/books/document/books%2F1.png';
    final location = LocalLibraryLocation.document(
        'content://provider/tree/books', reference, 'Book');
    final index = LocalLibraryIndex('${root.path}/documents.db');
    final images = LocalLibraryImages(
        documentAccess: (_) => fail('widget must not open document provider'));
    try {
      final scope = await index.beginScan(location, LocalScanMode.book);
      await index.applyScan(scope, [
        LocalScanBook(reference, 'Book', [
          LocalScanChapter(reference, 'Chapter', [
            const LocalDirectoryEntry(pageReference, '1.png',
                isDirectory: false)
          ])
        ])
      ]);
      final book = index.books(index.roots.single.id).single;
      final libraryRoot = index.root(book.rootId)!;
      final expectedKey = LocalLibraryImages.key(
          libraryRoot, book.chapters.single.pages.single);
      final cached = await File('${cache.path}/page.png').writeAsBytes([1]);
      final keys = <String>[];
      var available = true;
      final resolver = HistoryWidgetCoverResolver(
          library: LocalLibrary(index, images),
          cacheDirectory: cache,
          findCache: (key) async {
            keys.add(key);
            return available ? cached.path : null;
          });
      expect((await resolver.resolve(reading(book.id, type: -1)))!.path,
          cached.path);
      available = false;
      expect(await resolver.resolve(reading(book.id, type: -1)), isNull);
      expect(keys, [expectedKey, expectedKey]);
    } finally {
      index.close();
      images.close();
    }
  });
}

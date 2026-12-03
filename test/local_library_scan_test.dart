import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';

class _Access implements LocalDirectoryAccess {
  _Access(this.entries);
  final Map<String, List<LocalDirectoryEntry>> entries;
  final calls = <String>[];

  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    calls.add(directory);
    yield* Stream.fromIterable(entries[directory]!);
  }
}

LocalDirectoryEntry _directory(String reference, [String? name]) =>
    LocalDirectoryEntry(reference, name ?? reference, isDirectory: true);
LocalDirectoryEntry _file(String reference, [String? name]) =>
    LocalDirectoryEntry(reference, name ?? reference, isDirectory: false);

class _DelayedAccess implements LocalDirectoryAccess {
  final ready = Completer<void>(), release = Completer<void>();
  final calls = <String>[];
  bool closed = false;

  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    calls.add(directory);
    try {
      yield _directory('chapter');
      ready.complete();
      await release.future;
      yield _file('1.jpg');
    } finally {
      closed = true;
    }
  }
}

void main() {
  test('natural order is deterministic for zeroes, case and unbounded numbers',
      () {
    final names = [
      '10.jpg',
      '2.jpg',
      '1.jpg',
      '02.jpg',
      'a.jpg',
      'A.jpg',
      '${'9' * 80}.jpg',
      '1${'0' * 80}.jpg'
    ];
    final expected = [
      '1.jpg',
      '02.jpg',
      '2.jpg',
      '10.jpg',
      '${'9' * 80}.jpg',
      '1${'0' * 80}.jpg',
      'A.jpg',
      'a.jpg'
    ];
    for (final input in [names, names.reversed.toList()]) {
      expect(input.toList()..sort(compareLocalNames), expected);
    }
    for (final left in names) {
      for (final right in names) {
        expect(compareLocalNames(left, right).sign,
            -compareLocalNames(right, left).sign);
      }
    }
  });

  test('one book preserves root images alongside naturally ordered chapters',
      () async {
    final access = _Access({
      'root': [
        _directory('chapter10', '10'),
        _file('cover.jpg'),
        _directory('chapter2', '2'),
        _file('2.jpg'),
        _file('1.PNG'),
        _file('jpg'),
        _file('.secret.jpg'),
        _directory('hidden', '.hidden'),
        _directory('empty'),
        _file('readme.txt')
      ],
      'chapter2': [_file('2-10', '10.jpg'), _file('2-1', '1.jpg')],
      'chapter10': [_file('10-1', '1.webp')],
      'empty': []
    });
    final result = await LocalLibraryScanner(access)
        .scan(_directory('root', 'Book'), mode: LocalScanMode.book);
    final book = result.single;
    expect(book.title, 'Book');
    expect(book.chapters.map((chapter) => chapter.reference),
        ['root', 'chapter2', 'chapter10']);
    expect(book.chapters.first.pages.map((page) => page.name),
        ['1.PNG', '2.jpg', 'cover.jpg']);
    expect(
        book.chapters[1].pages.map((page) => page.name), ['1.jpg', '10.jpg']);
    expect(book.pageCount, 6);
    expect(book.cover.reference, 'cover.jpg');
    expect(access.calls, ['root', 'chapter2', 'chapter10', 'empty']);
    expect(() => result.clear(), throwsUnsupportedError);
    expect(() => book.chapters.clear(), throwsUnsupportedError);
    expect(() => book.chapters.first.pages.clear(), throwsUnsupportedError);
  });

  test('collection scans books and chapters without duplicating loose pages',
      () async {
    final access = _Access({
      'root': [_directory('book10'), _file('cover.jpg'), _directory('book2')],
      'book2': [_file('b2-p1', '1.jpg'), _directory('b2-chapter', 'chapter')],
      'b2-chapter': [_file('b2-p2', '2.jpg')],
      'book10': [_file('b10-p1', '1.jpg')]
    });
    final result = await LocalLibraryScanner(access)
        .scan(_directory('root'), mode: LocalScanMode.collection);
    expect(result.map((book) => book.reference), ['root', 'book2', 'book10']);
    expect(result.map((book) => book.pageCount), [1, 2, 1]);
    expect(result[1].chapters.map((chapter) => chapter.reference),
        ['book2', 'b2-chapter']);
    expect(result[1].cover.reference, 'b2-p1');
  });

  test('document references stay opaque and do not become file paths',
      () async {
    const root = 'content://provider/tree/opaque';
    const child = 'content://provider/document/opaque%3A2';
    final access = _Access({
      root: [_file(child, '2.jpg')]
    });
    final result = await LocalLibraryScanner(access)
        .scan(_directory(root, 'Book'), mode: LocalScanMode.book);
    expect(result.single.reference, root);
    expect(result.single.chapters.single.pages.single.reference, child);
    await expectLater(
        LocalFileDirectoryAccess().list(root).toList(), throwsArgumentError);
  });

  test('empty and non-image directories do not invent books', () async {
    final access = _Access({
      'root': [_directory('empty'), _file('readme.txt')],
      'empty': []
    });
    expect(
        await LocalLibraryScanner(access)
            .scan(_directory('root'), mode: LocalScanMode.book),
        isEmpty);
  });

  test('a file cannot be used as scan root', () async {
    final access = _Access({});
    await expectLater(
        LocalLibraryScanner(access)
            .scan(_file('1.jpg'), mode: LocalScanMode.book),
        throwsArgumentError);
    expect(access.calls, isEmpty);
  });

  test(
      'entry budget includes hidden and irrelevant files across the whole scan',
      () async {
    final access = _Access({
      'root': [_directory('chapter'), _file('.hidden')],
      'chapter': [_file('readme.txt'), _file('1.jpg')]
    });
    await expectLater(
        LocalLibraryScanner(access, maxEntries: 3)
            .scan(_directory('root'), mode: LocalScanMode.book),
        throwsA(
            isA<LocalScanLimit>().having((error) => error.limit, 'limit', 3)));
    expect(
        () => LocalLibraryScanner(access, maxEntries: 0), throwsArgumentError);
  });

  test('cancellation before scanning makes no adapter calls', () async {
    final access = _Access({});
    await expectLater(
        LocalLibraryScanner(access).scan(_directory('root'),
            mode: LocalScanMode.book, isCancelled: () => true),
        throwsA(isA<LocalScanCancelled>()));
    expect(access.calls, isEmpty);
  });

  test('cancellation discards partial scan and closes the enumeration',
      () async {
    final access = _DelayedAccess();
    var cancelled = false;
    final pending = LocalLibraryScanner(access).scan(_directory('root'),
        mode: LocalScanMode.book, isCancelled: () => cancelled);
    await access.ready.future;
    cancelled = true;
    final assertion = expectLater(pending, throwsA(isA<LocalScanCancelled>()));
    access.release.complete();
    await assertion;
    expect(access.closed, isTrue);
    expect(access.calls, ['root']);
  });

  for (final invalid in [
    _file('', '1.jpg'),
    _file('root', '1.jpg'),
    _file('x', ''),
    _file('x', '..'),
    _file('x', 'dir/1.jpg'),
    _file('x', 'dir\\1.jpg'),
    _file('duplicate', '1.jpg')
  ]) {
    test(
        'malformed or duplicate directory entries reject the complete scan ${invalid.name}',
        () async {
      final access = _Access({
        'root': [_file('duplicate', '2.jpg'), invalid]
      });
      await expectLater(
          LocalLibraryScanner(access)
              .scan(_directory('root'), mode: LocalScanMode.book),
          throwsFormatException);
    });
  }

  test('filesystem scan reads file URIs and ignores symbolic links', () async {
    final root = await Directory.systemTemp.createTemp('local-library-');
    final outside = await Directory.systemTemp.createTemp('local-outside-');
    addTearDown(() async {
      await root.delete(recursive: true);
      await outside.delete(recursive: true);
    });
    await File('${root.path}/2.jpg').writeAsString('fixture');
    await File('${root.path}/1.jpg').writeAsString('fixture');
    await File('${outside.path}/secret.jpg').writeAsString('fixture');
    await Link('${root.path}/linked').create(outside.path);
    final result = await LocalLibraryScanner(LocalFileDirectoryAccess()).scan(
        _directory(root.uri.toString(), 'Book'),
        mode: LocalScanMode.book);
    expect(result.single.pageCount, 2);
    expect(result.single.chapters.single.pages.map((page) => page.name),
        ['1.jpg', '2.jpg']);
    expect(await File('${outside.path}/secret.jpg').exists(), isTrue);
    await expectLater(
        LocalLibraryScanner(LocalFileDirectoryAccess())
            .scan(_directory('${root.path}/missing'), mode: LocalScanMode.book),
        throwsA(isA<FileSystemException>()));
  }, skip: Platform.isWindows);
}

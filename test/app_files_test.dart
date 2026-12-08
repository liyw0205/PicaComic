import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app_files.dart';

void main() {
  late Directory fixture;
  late Directory data;
  late Directory outside;
  late AppFileRoot root;

  setUp(() async {
    fixture = await Directory.systemTemp.createTemp('pica-app-files-');
    data = await Directory('${fixture.path}/data').create();
    outside = await Directory('${fixture.path}/outside').create();
    root = AppFileRoot(AppFileArea.data, data.path);
  });

  tearDown(() => fixture.delete(recursive: true));

  AppFilesSession session({
    AppFileRoot? from,
    List<String> segments = const [],
    String query = '',
    int pageSize = 60,
    int scanLimit = 512,
  }) {
    final value = AppFilesSession(
      AppFileLocation(from ?? root, segments: segments),
      query: query,
      pageSize: pageSize,
      scanLimit: scanLimit,
    );
    addTearDown(value.cancel);
    return value;
  }

  Future<List<AppFileEntry>> drain(AppFilesSession value) async {
    final entries = <AppFileEntry>[];
    var hasMore = true;
    var calls = 0;
    while (hasMore) {
      expect(calls++, lessThan(10000));
      final page = await value.nextPage();
      entries.addAll(page.entries);
      hasMore = page.hasMore;
    }
    return entries;
  }

  Matcher failure(AppFilesFailure value) => throwsA(isA<AppFilesException>()
      .having((error) => error.failure, 'failure', value));

  test('missing roots fail without creating directories or revealing paths',
      () async {
    final missing = '${fixture.path}/missing';
    final value = session(from: AppFileRoot(AppFileArea.data, missing));
    await expectLater(value.nextPage(), failure(AppFilesFailure.unavailable));
    expect(await Directory(missing).exists(), isFalse);
    try {
      await value.nextPage();
      fail('The failed session must remain invalid');
    } on AppFilesException catch (error) {
      expect(error.toString(), isNot(contains(fixture.path)));
    }
  });

  test('validates absolute roots, component boundaries and depth', () {
    for (final path in ['', 'relative', 'https://example.org/data']) {
      expect(() => AppFileRoot(AppFileArea.data, path), throwsArgumentError);
    }
    for (final name in ['', '.', '..', '../outside', 'a/b', r'a\b', '\u0000']) {
      expect(
          () => AppFileLocation(root, segments: [name]), throwsArgumentError);
    }
    expect(() => AppFileLocation(root, segments: List.filled(33, 'directory')),
        throwsArgumentError);
    expect(() => AppFileLocation(root, segments: ['\u6d4b' * 86]),
        throwsArgumentError);
    final parts = ['one'];
    final location = AppFileLocation(root, segments: parts);
    parts[0] = '..';
    expect(location.segments, ['one']);
    expect(location.child('two').parent!.segments, ['one']);
    expect(AppFileLocation(root).parent, isNull);
    expect(() => location.segments.add('two'), throwsUnsupportedError);
  });

  test('names with percent escapes, spaces, Unicode and URL syntax stay local',
      () async {
    const names = ['%2e%2e', '%2Foutside', 'a?b#c', '\u6d4b\u8bd5', 'a b'];
    for (final name in names) {
      await File('${data.path}/$name').writeAsString('synthetic');
    }
    final entries = await drain(session());
    expect(entries.map((entry) => entry.name).toSet(), names.toSet());
    for (final entry in entries) {
      expect(entry.path, '${data.path}/${entry.name}');
      expect(entry.kind, AppFileKind.file);
      expect(entry.sizeBytes, 9);
    }
  });

  test('pages are immutable, bounded and contain each direct entry once',
      () async {
    for (var i = 0; i < 17; i++) {
      await File('${data.path}/entry-$i').writeAsBytes([i]);
    }
    final nested = await Directory('${data.path}/folder').create();
    await File('${nested.path}/not-recursive').writeAsBytes([1, 2, 3]);
    final value = session(pageSize: 3, scanLimit: 4);
    final first = await value.nextPage();
    expect(first.entries.length, 3);
    expect(first.scannedEntries, lessThanOrEqualTo(4));
    expect(() => first.entries.clear(), throwsUnsupportedError);
    final all = [...first.entries, ...await drain(value)];
    expect(all.length, 18);
    expect(all.map((entry) => entry.name).toSet().length, 18);
    expect(all.any((entry) => entry.name == 'not-recursive'), isFalse);
    expect(
        all.singleWhere((entry) => entry.name == 'folder').sizeBytes, isNull);
    final exhausted = await value.nextPage();
    expect(exhausted.entries, isEmpty);
    expect(exhausted.hasMore, isFalse);
    expect(exhausted.scannedEntries, 0);
    expect(exhausted.totalScannedEntries, 18);
  });

  test('search is case insensitive, literal and confined to the current folder',
      () async {
    for (final name in ['MATCH-one', 'match-two', '[match]', 'different']) {
      await File('${data.path}/$name').writeAsString('synthetic');
    }
    final nested = await Directory('${data.path}/nested').create();
    await File('${nested.path}/match-hidden').writeAsString('synthetic');
    expect(
        (await drain(session(query: '  MaTcH  ')))
            .map((entry) => entry.name)
            .toSet(),
        {'MATCH-one', 'match-two', '[match]'});
    expect((await drain(session(query: '[match]'))).single.name, '[match]');
    expect(
        (await drain(session(segments: ['nested'], query: 'match')))
            .single
            .name,
        'match-hidden');
  });

  test('a no-match batch retains continuation and obeys the scan budget',
      () async {
    for (var i = 0; i < 131; i++) {
      await File('${data.path}/entry-$i').writeAsBytes([1]);
    }
    final value = session(query: 'absent', pageSize: 2, scanLimit: 32);
    var scanned = 0;
    var batches = 0;
    var hasMore = true;
    while (hasMore) {
      final page = await value.nextPage();
      expect(page.entries, isEmpty);
      expect(page.scannedEntries, lessThanOrEqualTo(32));
      scanned += page.scannedEntries;
      expect(page.totalScannedEntries, scanned);
      hasMore = page.hasMore;
      if (batches++ == 0) expect(hasMore, isTrue);
    }
    expect(scanned, 131);
    expect(batches, 5);
  });

  test('static links have no target metadata, ownership or browse capability',
      () async {
    final target = File('${outside.path}/synthetic');
    await target.writeAsBytes(List.filled(777, 1));
    await Link('${data.path}/fonts').create(outside.path);
    await Link('${data.path}/history.db').create(target.path);
    final entries = await drain(session());
    expect(entries, hasLength(2));
    for (final entry in entries) {
      expect(entry.kind, AppFileKind.link);
      expect(entry.canBrowse, isFalse);
      expect(entry.sizeBytes, isNull);
      expect(entry.modified, isNull);
      expect(entry.owner, isNull);
    }
    await expectLater(session(segments: ['fonts']).nextPage(),
        failure(AppFilesFailure.boundaryChanged));
    expect(await target.length(), 777);
  });

  test('a symbolic-link root is not accepted as an application directory',
      () async {
    final link = '${fixture.path}/linked-root';
    await Link(link).create(outside.path);
    for (final path in [link, '$link/', '$link///']) {
      final linked = AppFileRoot(AppFileArea.data, path);
      expect(linked.path, link);
      await expectLater(session(from: linked).nextPage(),
          failure(AppFilesFailure.unavailable));
    }
  });

  test('ancestor replacement invalidates the next page instead of following it',
      () async {
    final nested = await Directory('${data.path}/folder').create();
    for (var i = 0; i < 4; i++) {
      await File('${nested.path}/owned-$i').writeAsString('synthetic');
    }
    await File('${outside.path}/outside').writeAsString('synthetic');
    final value = session(segments: ['folder'], pageSize: 1);
    final first = await value.nextPage();
    expect(first.entries.single.name, startsWith('owned-'));
    await nested.rename('${data.path}/original');
    await Link(nested.path).create(outside.path);
    await expectLater(
        value.nextPage(), failure(AppFilesFailure.boundaryChanged));
    expect(first.entries.single.name, startsWith('owned-'));
    expect(await File('${outside.path}/outside').readAsString(), 'synthetic');
  });

  test('a trusted alias whose canonical root changes invalidates its session',
      () async {
    final alias = '${fixture.path}/alias';
    await Link(alias).create(data.path);
    await Directory('${data.path}/app').create();
    await Directory('${outside.path}/app').create();
    for (var i = 0; i < 2; i++) {
      await File('${data.path}/app/owned-$i').writeAsBytes([1]);
    }
    await File('${outside.path}/app/outside').writeAsBytes([2]);
    final value =
        session(from: AppFileRoot(AppFileArea.data, '$alias/app'), pageSize: 1);
    expect((await value.nextPage()).entries.single.name, startsWith('owned-'));
    await Link(alias).delete();
    await Link(alias).create(outside.path);
    await expectLater(
        value.nextPage(), failure(AppFilesFailure.boundaryChanged));
  });

  test('restore internals cannot be entered and are not assigned a manager',
      () async {
    for (final name in ['data-restore', 'local-library-pending']) {
      final directory = await Directory('${data.path}/$name').create();
      await File('${directory.path}/synthetic').writeAsString('synthetic');
      expect(() => AppFileLocation(root, segments: [name]),
          throwsA(isA<AppFilesException>()));
    }
    final entries = await drain(session());
    expect(entries, hasLength(2));
    expect(entries.every((entry) => !entry.canBrowse), isTrue);
    expect(entries.every((entry) => entry.owner == null), isTrue);
  });

  test('metadata ownership is namespace-aware and does not expose credentials',
      () async {
    final expected = {
      'history.db-wal': AppFileOwner.history,
      'local_favorite.db.marks': AppFileOwner.favorites,
      'local_library.db': AppFileOwner.localLibrary,
      'page_translation.db': AppFileOwner.translations,
      'chapter_translation.db': AppFileOwner.translationTasks,
      'comment_snapshots.db': AppFileOwner.comments,
      'cache.db': AppFileOwner.cache,
      'settings.bak': AppFileOwner.settings,
      'rule.json': AppFileOwner.network,
      'log.txt.20261208': AppFileOwner.logs,
      'cookies.db': null,
      'unknown.json': null,
    };
    for (final name in expected.keys) {
      await File('${data.path}/$name').writeAsString('synthetic');
    }
    final entries = await drain(session());
    expect({for (final entry in entries) entry.name: entry.owner}, expected);
    for (final area in [AppFileArea.cache, AppFileArea.downloads]) {
      final values = await drain(session(from: AppFileRoot(area, data.path)));
      final owner = area == AppFileArea.cache
          ? AppFileOwner.cache
          : AppFileOwner.downloads;
      expect(values.every((entry) => entry.owner == owner), isTrue);
    }
  });

  test('maintenance directory names remain reserved across case variants',
      () async {
    for (final name in ['DATA-RESTORE', 'Local-Library-Pending']) {
      await Directory('${data.path}/$name').create();
      expect(() => AppFileLocation(root, segments: [name]),
          throwsA(isA<AppFilesException>()));
    }
    final entries = await drain(session());
    expect(entries.every((entry) => !entry.canBrowse), isTrue);
  });

  test('source credential files do not inherit the source-editor owner',
      () async {
    final directory = await Directory('${data.path}/comic_source').create();
    await File('${directory.path}/synthetic.js').writeAsString('synthetic');
    await File('${directory.path}/synthetic.data').writeAsString('synthetic');
    final entries = await drain(session(segments: ['comic_source']));
    expect(entries.singleWhere((entry) => entry.name.endsWith('.js')).owner,
        AppFileOwner.sources);
    expect(entries.singleWhere((entry) => entry.name.endsWith('.data')).owner,
        isNull);
  });

  test('cancel before the first read has no filesystem side effects', () async {
    final missing = '${fixture.path}/never-created';
    final value = session(from: AppFileRoot(AppFileArea.downloads, missing));
    await value.cancel();
    await expectLater(value.nextPage(), throwsA(isA<AppFilesCancelled>()));
    expect(await Directory(missing).exists(), isFalse);
  });

  test('cancel during opening and after paging is idempotent and terminal',
      () async {
    for (var i = 0; i < 8; i++) {
      await File('${data.path}/file-$i').writeAsBytes([1]);
    }
    final opening = session();
    final pending = opening.nextPage();
    final cancelled = expectLater(pending, throwsA(isA<AppFilesCancelled>()));
    await opening.cancel();
    await cancelled;
    await opening.cancel();
    await expectLater(opening.nextPage(), throwsA(isA<AppFilesCancelled>()));

    final reading = session(pageSize: 1);
    final first = await reading.nextPage();
    await reading.cancel();
    await reading.cancel();
    await expectLater(reading.nextPage(), throwsA(isA<AppFilesCancelled>()));
    expect(first.entries, hasLength(1));
  });

  test('overlapping page requests are rejected without aborting the first',
      () async {
    await File('${data.path}/file').writeAsBytes([1]);
    final value = session();
    final first = value.nextPage();
    await expectLater(value.nextPage(), throwsStateError);
    expect((await first).entries.single.name, 'file');
    expect((await value.nextPage()).hasMore, isFalse);
  });

  test(
      'refresh after an unavailable directory creates a separate valid session',
      () async {
    await File('${data.path}/old').writeAsString('synthetic');
    final value = session();
    final snapshot = await value.nextPage();
    await data.rename('${fixture.path}/saved');
    await expectLater(value.nextPage(), failure(AppFilesFailure.unavailable));
    await Directory('${fixture.path}/saved').rename(data.path);
    final refreshed = await drain(session());
    expect(refreshed.single.name, 'old');
    expect(snapshot.entries.single.name, 'old');
    await expectLater(value.nextPage(), failure(AppFilesFailure.unavailable));
  });

  test(
      'browse and search preserve original bytes, timestamps and directory tree',
      () async {
    final file = File('${data.path}/settings');
    await file.writeAsBytes([0, 1, 2, 3, 255]);
    final modified = DateTime.utc(2020, 1, 2);
    await file.setLastModified(modified);
    final before = await file.stat();
    final names = (await data.list(followLinks: false).toList())
        .map((entry) => entry.path)
        .toSet();
    expect((await drain(session(query: 'settings'))).single.sizeBytes, 5);
    expect(await file.readAsBytes(), [0, 1, 2, 3, 255]);
    expect((await file.stat()).modified, before.modified);
    expect(
        (await data.list(followLinks: false).toList())
            .map((entry) => entry.path)
            .toSet(),
        names);
  });

  test('display labels sanitize control characters without changing identity',
      () async {
    await File('${data.path}/name\nwith\tspace').writeAsBytes([1]);
    final entry = (await drain(session())).single;
    expect(entry.name, 'name\nwith\tspace');
    expect(entry.displayName, 'name with space');
    expect(entry.path, '${data.path}/name\nwith\tspace');
  });

  test('budgets and query bytes cannot be increased without bound', () {
    final location = AppFileLocation(root);
    for (final size in [0, 101]) {
      expect(
          () => AppFilesSession(location, pageSize: size), throwsArgumentError);
    }
    for (final size in [0, 4097]) {
      expect(() => AppFilesSession(location, scanLimit: size),
          throwsArgumentError);
    }
    expect(() => AppFilesSession(location, query: '\u6d4b' * 171),
        throwsArgumentError);
  });
}

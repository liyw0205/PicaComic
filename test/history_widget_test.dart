import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/tools/atomic_file.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory suiteRoot;
  late HistoryManager history;
  late HistoryManager? previousHistory;
  late List<ComicSource> previousSources;
  late String previousSync;

  setUpAll(() async {
    suiteRoot = await Directory.systemTemp.createTemp('history-widget-suite-');
    App.dataPath = suiteRoot.path;
  });

  tearDownAll(() async => suiteRoot.delete(recursive: true));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-widget-');
    previousHistory = HistoryManager.cache;
    previousSources = ComicSource.sources;
    ComicSource.sources = [];
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = previousHistory;
    ComicSource.sources = previousSources;
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  History reading(String id, int time,
          {int type = 0, String title = 'Title'}) =>
      History(
          HistoryType(type),
          DateTime.fromMillisecondsSinceEpoch(time),
          title,
          'Subtitle',
          'https://cover.invalid/?token=private',
          3,
          17,
          id,
          {1, 2, 3},
          50);

  HistoryWidgetSnapshot project() =>
      projectReadingHistoryWidget(history, now: DateTime.utc(2026, 12, 5));

  HistoryWidgetSnapshot one(String id) => HistoryWidgetSnapshot(
        updatedAt: DateTime.utc(2026, 12, 5),
        entries: [HistoryWidgetEntry.fromHistory(reading(id, 1))],
      );

  test('projects six newest actual reads without mixing browsing records',
      () async {
    for (var i = 0; i < 10; i++) {
      await history.addHistory(reading('read-$i', i));
    }
    await history.addBrowsingHistory(reading('browse-only', 100));
    final snapshot = project();
    expect(snapshot.entries.map((e) => e.identity.target),
        ['read-9', 'read-8', 'read-7', 'read-6', 'read-5', 'read-4']);
    expect(snapshot.entries.first.episode, 3);
    expect(snapshot.entries.first.page, 17);
    expect(snapshot.entries.first.identity.sourceKey, 'picacg');
    expect(snapshot.updatedAt, DateTime.utc(2026, 12, 5));
  });

  test('projection reflects delete, clear and reopen without changing history',
      () async {
    await history.addHistory(reading('first', 1));
    await history.addHistory(reading('second', 2));
    final before = history.findSync('first')!.toMap();
    project();
    expect(history.findSync('first')!.toMap(), before);
    await history.remove('second');
    expect(project().entries.single.identity.target, 'first');
    await history.clearHistory();
    expect(project().entries, isEmpty);
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
    expect(project().entries, isEmpty);
    expect(history.count(browsing: true), 2);
  });

  test('closed database is a build failure, not a successful empty snapshot',
      () {
    history.close();
    expect(project, throwsStateError);
  });

  test('snapshot owns immutable copies and excludes cover and private metadata',
      () {
    final original = reading('id', 1);
    final entry = HistoryWidgetEntry.fromHistory(original);
    final entries = [entry];
    final snapshot =
        HistoryWidgetSnapshot(updatedAt: DateTime.utc(2026), entries: entries);
    entries.clear();
    original.title = 'Changed';
    original.page = 99;
    expect(snapshot.entries.single.title, 'Title');
    expect(snapshot.entries.single.page, 17);
    expect(() => snapshot.entries.clear(), throwsUnsupportedError);
    final encoded = snapshot.encode();
    expect(encoded, isNot(contains('cover.invalid')));
    expect(encoded, isNot(contains('private')));
    expect(encoded, isNot(contains('Subtitle')));
    expect(encoded, isNot(contains('readEpisode')));
  });

  test('typed identities distinguish source, target and structured delimiters',
      () {
    final pica = HistoryWidgetEntry.fromHistory(reading('same', 1)).identity;
    final nh =
        HistoryWidgetEntry.fromHistory(reading('same', 1, type: 5)).identity;
    expect(pica, isNot(nh));
    expect(pica.key, isNot(nh.key));
    final a = HistoryWidgetIdentity(type: 42, target: 'b:c', sourceKey: 'a');
    final b = HistoryWidgetIdentity(type: 42, target: 'c', sourceKey: 'a:b');
    expect(a.key, isNot(b.key));
    expect(HistoryWidgetIdentity.fromMap(a.toMap()), a);
  });

  test('all builtin types and local library have stable source keys', () {
    final keys = [
      'local-folder',
      'picacg',
      'ehentai',
      'jm',
      'hitomi',
      'htmanga',
      'nhentai'
    ];
    for (var type = -1; type <= 5; type++) {
      final entry =
          HistoryWidgetEntry.fromHistory(reading('id-$type', 1, type: type));
      expect(entry.identity.sourceKey, keys[type + 1]);
    }
  });

  test('video source identities resolve stable and legacy IDs consistently',
      () {
    for (final key in videoSourceKeys) {
      final stable = sourceIdForKey(key);
      final legacy = legacySourceId(key);
      expect(sourceKeyForId(stable), key);
      expect(sourceKeyForId(legacy), key);
      expect(sourceIdMatches(stable, key), isTrue);
      expect(sourceIdMatches(legacy, key), isTrue);
    }
  });

  test('missing custom source stays unknown and cannot impersonate a builtin',
      () {
    final entry =
        HistoryWidgetEntry.fromHistory(reading('custom', 1, type: 12345678));
    expect(entry.identity.type, 12345678);
    expect(entry.identity.sourceKey, isNull);
    expect(entry.sourceName, 'Unknown');
    expect(() => HistoryWidgetIdentity(type: 5, target: 'id', sourceKey: 'jm'),
        throwsFormatException);
  });

  test(
      'custom source captures stable key and name without guessing after removal',
      () {
    final source = ComicSource.named(
        name: 'Custom source', key: 'widget_custom', filePath: '');
    ComicSource.sources = [source];
    final item = reading('id', 1, type: source.intKey);
    final entry = HistoryWidgetEntry.fromHistory(item);
    expect(entry.identity.sourceKey, source.key);
    expect(entry.sourceName, source.name);
    ComicSource.sources = [];
    final removed = HistoryWidgetEntry.fromHistory(item);
    expect(removed.identity.type, source.intKey);
    expect(removed.identity.sourceKey, isNull);
    expect(removed.sourceName, 'Unknown');
    expect(entry.identity, isNot(removed.identity));
  });

  test(
      'ambiguous custom history type is unknown rather than first-source guess',
      () {
    final first = ComicSource.named(
        name: 'First', key: 'duplicate_widget_source', filePath: 'first.js');
    final second = ComicSource.named(
        name: 'Second', key: 'duplicate_widget_source', filePath: 'second.js');
    ComicSource.sources = [first, second];
    final entry =
        HistoryWidgetEntry.fromHistory(reading('same', 1, type: first.intKey));
    expect(entry.identity.sourceKey, isNull);
    expect(entry.sourceName, 'Unknown');
  });

  test('unicode display text is bounded without splitting codepoints', () {
    final entry = HistoryWidgetEntry.fromHistory(
        reading('id', 1, title: List.filled(300, '\u{1F600}').join()));
    expect(entry.title.runes.length, 256);
    expect(entry.title.runes.every((r) => r == 0x1F600), isTrue);
    expect(HistoryWidgetSnapshot.decode(one('id').encode()).encode(),
        one('id').encode());
  });

  test('invalid and oversized identities are rejected, never truncated', () {
    for (final target in ['', List.filled(2049, 'a').join(), 'id\u0000']) {
      expect(
          () => HistoryWidgetIdentity(
              type: 0, target: target, sourceKey: 'picacg'),
          throwsFormatException);
    }
    expect(
        () => HistoryWidgetIdentity(
            type: 7, target: 'id', sourceKey: List.filled(129, 'a').join()),
        throwsFormatException);
  });

  test('decode validates version, types, entry count and image filename', () {
    final map = jsonDecode(one('id').encode()) as Map<String, dynamic>;
    expect(() => HistoryWidgetSnapshot.decode('{}'), throwsFormatException);
    expect(
        () => HistoryWidgetSnapshot.decode(jsonEncode({...map, 'version': 2})),
        throwsFormatException);
    expect(
        () => HistoryWidgetSnapshot.decode(
            jsonEncode({...map, 'entries': List.filled(7, map['entries'][0])})),
        throwsFormatException);
    final entry = Map<String, dynamic>.from(map['entries'][0]);
    for (final invalid in [
      '../outside.png',
      '/private.png',
      'https://x/a.png'
    ]) {
      expect(() => HistoryWidgetEntry.fromMap({...entry, 'thumbnail': invalid}),
          throwsFormatException);
    }
    expect(() => HistoryWidgetEntry.fromMap({...entry, 'page': '17'}),
        throwsFormatException);
    expect(() => HistoryWidgetSnapshot.decode(List.filled(65537, ' ').join()),
        throwsFormatException);
  });

  test('schema version rejects numeric coercion', () {
    final map = jsonDecode(one('id').encode()) as Map<String, dynamic>;
    expect(
        () =>
            HistoryWidgetSnapshot.decode(jsonEncode({...map, 'version': 1.0})),
        throwsFormatException);
  });

  test('timestamps reject numeric coercion and integer overflow', () {
    final map = jsonDecode(one('id').encode()) as Map<String, dynamic>;
    for (final value in [1.0, -9223372036854775808, 8640000000000001]) {
      expect(
          () => HistoryWidgetSnapshot.decode(
              jsonEncode({...map, 'updatedAt': value})),
          throwsFormatException);
    }
  });

  test('empty snapshot and valid thumbnail roundtrip; duplicates are rejected',
      () {
    final empty =
        HistoryWidgetSnapshot(updatedAt: DateTime.utc(2026), entries: []);
    expect(HistoryWidgetSnapshot.decode(empty.encode()).entries, isEmpty);
    final map = one('id').entries.single.toMap();
    final name = '${List.filled(64, 'a').join()}.png';
    expect(HistoryWidgetEntry.fromMap({...map, 'thumbnail': name}).thumbnail,
        name);
    expect(
        () => HistoryWidgetSnapshot(
            updatedAt: DateTime.utc(2026),
            entries: [one('id').entries.single, one('id').entries.single]),
        throwsFormatException);
  });

  test('store atomically persists and reopens the same typed metadata',
      () async {
    final directory = Directory('${root.path}/widget');
    final store = HistoryWidgetStore(directory);
    expect(await store.read(), isNull);
    expect(await store.refresh(() async => one('first')), isTrue);
    final reopened = HistoryWidgetStore(directory);
    expect((await reopened.read())!.encode(), one('first').encode());
    expect(
        (await directory.list().toList()).map((f) => f.uri.pathSegments.last),
        ['snapshot.json']);
    await store.close();
    await reopened.close();
  });

  test('real history to disk reflects progress, clear and restored records',
      () async {
    final store = HistoryWidgetStore(Directory('${root.path}/widget'));
    await history.addHistory(reading('read', 1));
    expect(await store.refresh(() async => project()), isTrue);
    expect((await store.read())!.entries.single.page, 17);
    final progress = history.findSync('read')!..page = 23;
    await history.saveReadHistory(progress);
    await store.refresh(() async => project());
    expect((await store.read())!.entries.single.page, 23);
    await history.clearHistory();
    await store.refresh(() async => project());
    expect((await store.read())!.entries, isEmpty);
    final source = HistoryManager.create();
    await source.init(
        databasePath: '${root.path}/source.db', importLegacy: false);
    try {
      await source.addHistory(reading('restored', 100, type: 5));
      await source.snapshotTo('${root.path}/restore.db');
    } finally {
      source.close();
    }
    await history.mergeFrom('${root.path}/restore.db');
    await store.refresh(() async => project());
    final restored = (await store.read())!.entries.single;
    expect(restored.identity.target, 'restored');
    expect(restored.identity.sourceKey, 'nhentai');
    expect(restored.page, 17);
    await store.close();
  });

  test('late old build and waiting intermediate builds never publish',
      () async {
    final blocker = Completer<HistoryWidgetSnapshot>();
    final started = Completer<void>();
    final store = HistoryWidgetStore(Directory('${root.path}/widget'));
    final old = store.refresh(() {
      started.complete();
      return blocker.future;
    });
    await started.future;
    var intermediateBuilt = false;
    final intermediate = store.refresh(() async {
      intermediateBuilt = true;
      return one('intermediate');
    });
    final latest = store.refresh(() async => one('latest'));
    blocker.complete(one('old'));
    expect(await old, isFalse);
    expect(await intermediate, isFalse);
    expect(intermediateBuilt, isFalse);
    expect(await latest, isTrue);
    expect((await store.read())!.entries.single.identity.target, 'latest');
    await store.close();
  });

  test('superseded waiting refreshes settle while active IO remains blocked',
      () async {
    final started = Completer<void>();
    final release = Completer<HistoryWidgetSnapshot>();
    final store = HistoryWidgetStore(Directory('${root.path}/widget'));
    final active = store.refresh(() {
      started.complete();
      return release.future;
    });
    await started.future;
    var completed = 0, built = 0;
    final waiting = <Future<bool>>[];
    for (var i = 0; i < 1000; i++) {
      waiting.add(store.refresh(() async {
        built++;
        return one('wait-$i');
      }).then((value) {
        if (!value) completed++;
        return value;
      }));
    }
    await Future<void>.delayed(Duration.zero);
    try {
      expect(completed, 999);
      expect(built, 0);
    } finally {
      release.complete(one('old'));
      await active;
      await Future.wait(waiting);
      await store.close();
    }
    expect(built, 1);
    expect((await store.read())!.entries.single.identity.target, 'wait-999');
  });

  test('started writes finish serially and cannot overtake the newest version',
      () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var writes = 0, active = 0, maxActive = 0;
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        writeText: (file, text) async {
      active++;
      if (active > maxActive) maxActive = active;
      if (++writes == 1) {
        started.complete();
        await release.future;
      }
      await writeTextFileAtomically(file, text);
      active--;
    });
    final old = store.refresh(() async => one('old'));
    await started.future;
    final latest = store.refresh(() async => one('latest'));
    release.complete();
    expect(await old, isFalse);
    expect(await latest, isTrue);
    expect(maxActive, 1);
    expect(writes, 2);
    expect((await store.read())!.entries.single.identity.target, 'latest');
    await store.close();
  });

  test('default writer reports real filesystem failure and can recover',
      () async {
    final blocker =
        await File('${root.path}/not-directory').writeAsString('keep');
    final store = HistoryWidgetStore(Directory(blocker.path));
    await expectLater(store.refresh(() async => one('failed')),
        throwsA(isA<FileSystemException>()));
    expect(await blocker.readAsString(), 'keep');
    await blocker.delete();
    expect(await store.refresh(() async => one('recovered')), isTrue);
    expect((await store.read())!.entries.single.identity.target, 'recovered');
    await store.close();
  });

  test('close waits for an already started atomic write without new work',
      () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        writeText: (file, text) async {
      started.complete();
      await release.future;
      await writeTextFileAtomically(file, text);
    });
    final writing = store.refresh(() async => one('started'));
    await started.future;
    var closed = false;
    final closing = store.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    release.complete();
    expect(await writing, isFalse);
    await closing;
    expect((await store.read())!.entries.single.identity.target, 'started');
    await expectLater(store.refresh(() async => one('new')), throwsStateError);
  });

  test('write failure preserves complete previous version and queue recovers',
      () async {
    final directory = Directory('${root.path}/widget');
    final initial = HistoryWidgetStore(directory);
    await initial.refresh(() async => one('previous'));
    await initial.close();
    var writes = 0;
    final store = HistoryWidgetStore(directory, writeText: (file, text) async {
      if (++writes == 1) throw const FileSystemException('Failure');
      await writeTextFileAtomically(file, text);
    });
    await expectLater(store.refresh(() async => one('failed')),
        throwsA(isA<FileSystemException>()));
    expect((await store.read())!.entries.single.identity.target, 'previous');
    await expectLater(
        store.refresh(() => throw StateError('build')), throwsStateError);
    expect((await store.read())!.entries.single.identity.target, 'previous');
    expect(await store.refresh(() async => one('recovered')), isTrue);
    expect((await store.read())!.entries.single.identity.target, 'recovered');
    expect(writes, 2);
    await store.close();
  });

  test('invalidate and close discard unfinished build and reject new work',
      () async {
    final store = HistoryWidgetStore(Directory('${root.path}/widget'));
    final blocker = Completer<HistoryWidgetSnapshot>();
    final started = Completer<void>();
    final active = store.refresh(() {
      started.complete();
      return blocker.future;
    });
    await started.future;
    store.invalidate();
    final closing = store.close();
    blocker.complete(one('late'));
    expect(await active, isFalse);
    await closing;
    expect(await store.read(), isNull);
    await expectLater(store.refresh(() async => one('new')), throwsStateError);
  });

  test('store refuses corrupt, oversized and symlinked snapshot input',
      () async {
    final directory = await Directory('${root.path}/widget').create();
    final file = File('${directory.path}/snapshot.json');
    final store = HistoryWidgetStore(directory);
    await file.writeAsString('not json');
    await expectLater(store.read(), throwsFormatException);
    await file.writeAsString(List.filled(65537, ' ').join());
    await expectLater(store.read(), throwsFormatException);
    await file.delete();
    final outside =
        await File('${root.path}/outside').writeAsString(one('x').encode());
    await Link(file.path).create(outside.path);
    await expectLater(store.read(), throwsFormatException);
    expect(await outside.readAsString(), one('x').encode());
    await store.close();
  });

  test('publication and cleanup finish before the next build starts', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final order = <String>[];
    var callbacks = 0;
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        afterRefresh: (written) async {
      expect(written, isTrue);
      order.add('callback-${++callbacks}');
      if (callbacks == 1) {
        entered.complete();
        await release.future;
      }
      order.add('done-$callbacks');
    });
    final first = store.refresh(() async => one('first'));
    await entered.future;
    final second = store.refresh(() async {
      order.add('build-second');
      return one('second');
    });
    await Future<void>.delayed(Duration.zero);
    expect(order, ['callback-1']);
    release.complete();
    expect(await first, isFalse);
    expect(await second, isTrue);
    expect(order,
        ['callback-1', 'done-1', 'build-second', 'callback-2', 'done-2']);
    await store.close();
  });

  test('failed and superseded active builds still run cleanup', () async {
    final entered = Completer<void>();
    final release = Completer<HistoryWidgetSnapshot>();
    final written = <bool>[];
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        afterRefresh: (value) async => written.add(value));
    final old = store.refresh(() {
      entered.complete();
      return release.future;
    });
    await entered.future;
    final latest = store.refresh(() async => one('latest'));
    release.complete(one('old'));
    expect(await old, isFalse);
    expect(await latest, isTrue);
    await expectLater(
        store.refresh(() => throw StateError('failed')), throwsStateError);
    expect(written, [false, true, false]);
    expect((await store.read())!.entries.single.identity.target, 'latest');
    await store.close();
  });

  test('close waits for cleanup and discards the pending publication',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        afterRefresh: (_) async {
      entered.complete();
      await release.future;
    });
    final first = store.refresh(() async => one('first'));
    await entered.future;
    var built = false, closed = false;
    final second = store.refresh(() async {
      built = true;
      return one('second');
    });
    final closing = store.close().then((_) => closed = true);
    expect(await second, isFalse);
    expect(built, isFalse);
    expect(closed, isFalse);
    release.complete();
    expect(await first, isFalse);
    await closing;
    expect(closed, isTrue);
    expect((await store.read())!.entries.single.identity.target, 'first');
  });

  test('a failed publication retains the written snapshot and queue recovers',
      () async {
    var callbacks = 0;
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        afterRefresh: (_) async {
      if (++callbacks == 1) throw StateError('native unavailable');
    });
    await expectLater(
        store.refresh(() async => one('first')), throwsStateError);
    expect((await store.read())!.entries.single.identity.target, 'first');
    expect(await store.refresh(() async => one('second')), isTrue);
    expect(callbacks, 2);
    await store.close();
  });

  test('cleanup failure does not replace the original build or write failure',
      () async {
    const failure = FileSystemException('write failed');
    var callbacks = 0;
    final store = HistoryWidgetStore(Directory('${root.path}/widget'),
        writeText: (_, __) async => throw failure,
        afterRefresh: (written) async {
          expect(written, isFalse);
          callbacks++;
          throw StateError('cleanup failed');
        });
    await expectLater(
        store.refresh(() async => one('first')), throwsA(same(failure)));
    expect(callbacks, 1);
    expect(await store.read(), isNull);
    await store.close();
  });
}

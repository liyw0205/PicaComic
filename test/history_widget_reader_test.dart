import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/follow_updates/snapshot.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/hitomi_network/hitomi_models.dart';
import 'package:pica_comic/network/nhentai_network/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/history_widget_reader.dart';

const _keys = ['picacg', 'ehentai', 'jm', 'hitomi', 'htmanga', 'nhentai'];
const _customKey = 'widget-custom-source';
FollowUpdateSnapshot _chapters(String key, String id, {bool single = false}) =>
    FollowUpdateSnapshot(
        sourceKey: key,
        comicId: id,
        title: 'Book',
        cover: '',
        chapters: single
            ? null
            : [
                FollowUpdateChapter(
                    id: 'chapter-1', title: 'One', readerEpisode: 1),
                FollowUpdateChapter(
                    id: 'chapter-2', title: 'Two', readerEpisode: 2),
              ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory suiteRoot;
  late HistoryManager history;
  late HistoryManager? previousHistory;
  late SingleInstanceCookieJar? previousCookies;
  late SingleInstanceCookieJar cookies;
  late List<ComicSource> previousSources;
  late String previousSync;
  late LocalLibraryIndex index;
  late LocalLibraryImages images;
  late HistoryWidgetReader reader;
  final sessions = <HistoryWidgetReadSession>[];

  setUpAll(() async {
    suiteRoot = await Directory.systemTemp.createTemp('widget-reader-suite-');
    App.dataPath = App.cachePath = suiteRoot.path;
  });
  tearDownAll(() => suiteRoot.delete(recursive: true));

  setUp(() async {
    root = await suiteRoot.createTemp('case-');
    previousHistory = HistoryManager.cache;
    previousCookies = SingleInstanceCookieJar.instance;
    SingleInstanceCookieJar.instance = null;
    cookies = SingleInstanceCookieJar('${root.path}/cookies');
    previousSources = ComicSource.sources;
    previousSync = appdata.settings[45];
    appdata.settings[45] = '';
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history', importLegacy: false);
    ComicSource.sources = [
      for (final key in [..._keys, _customKey])
        ComicSource.named(
            name: key,
            key: key,
            filePath: '',
            loadComicPages: (_, __) async => const Res(['one', 'two', 'three']))
    ];
    index = LocalLibraryIndex('${root.path}/local');
    images = LocalLibraryImages();
    reader = HistoryWidgetReader(
      loadChapters: (key, id) async => Res(_chapters(key, id)),
      loadEh: (link) async => Res(Gallery('Book', 'Manga', '', '', 0, null, '',
          {}, [], null, false, link, '3', 20, [], 'jpg', 100, null)),
      loadHitomi: (id) async => Res(HitomiComic(
          id,
          'Book',
          [],
          '',
          ['Author'],
          '',
          [],
          [],
          [],
          '',
          [
            for (var i = 0; i < 3; i++)
              HitomiFile('$i.jpg', 'hash-$i', false, false, 10, 10, id)
          ],
          [],
          '')),
      loadNhentai: (id) async => Res(
          NhentaiComic(id, 'Book', '', '', {}, false, [], [], '', pages: 3)),
      localLibrary: LocalLibrary(index, images),
    );
  });
  tearDown(() async {
    for (final session in sessions) {
      session.close();
    }
    sessions.clear();
    await DataMaintenance.waitForIdle();
    expect(StateController.findOrNull<ComicReadingPageLogic>(), isNull);
    images.close();
    index.close();
    history.close();
    HistoryManager.cache = previousHistory;
    cookies.dispose();
    SingleInstanceCookieJar.instance = previousCookies;
    ComicSource.sources = previousSources;
    appdata.settings[45] = previousSync;
    await root.delete(recursive: true);
  });

  Future<HistoryWidgetIdentity> add(int type,
      {String? target, int? ep, int page = 2}) async {
    final key = type >= 0 && type <= 5 ? _keys[type] : _customKey;
    final id =
        target ?? (type == 1 ? 'https://e-hentai.org/g/123/token/' : '123');
    await history.addHistory(History(HistoryType(type), DateTime.now(), 'Book',
        '', '', ep ?? ([1, 3, 5].contains(type) ? 1 : 2), page, id));
    return HistoryWidgetIdentity(type: type, sourceKey: key, target: id);
  }

  Future<Res<HistoryWidgetReadSession>> prepare(HistoryWidgetIdentity identity,
      {HistoryWidgetReader? loader, bool Function()? current}) async {
    final result = await (loader ?? reader)
        .prepare(identity, isCurrent: current ?? () => true);
    if (!result.error) sessions.add(result.data);
    return result;
  }

  for (final type in [0, 1, 2, 3, 4, 5, _customKey.hashCode]) {
    test(
        'type $type prepares original ReadingData without constructing a reader or changing history',
        () async {
      final identity = await add(type);
      final before = history.findSync(identity.target)!.toMap();
      final visits = history.count(browsing: true);
      final result = await prepare(identity);
      expect(result.error, isFalse, reason: result.errorMessage);
      expect(result.data.position(),
          (ep: type == 1 || type == 3 || type == 5 ? 1 : 2, page: 2));
      expect(result.data.data.sourceKey,
          type == 4 ? 'htManga' : identity.sourceKey);
      expect(history.findSync(identity.target)!.toMap(), before);
      expect(history.count(browsing: true), visits);
    });
  }

  test('Hitomi numeric and legacy URL targets normalize only source requests',
      () async {
    final identity =
        await add(3, target: 'https://hitomi.la/manga/title-123.html');
    final result = await prepare(identity);
    expect(result.error, isFalse);
    expect(result.data.identity.target, identity.target);
    expect(result.data.data.id, '123');
    expect(result.data.position(), (ep: 1, page: 2));
    expect(history.findSync('123'), isNull);
  });

  test('JM single albums resume with the existing album ID fallback', () async {
    final identity = await add(2, ep: 1, page: 3);
    final result = await prepare(identity,
        loader: HistoryWidgetReader(
            loadChapters: (key, id) async =>
                Res(_chapters(key, id, single: true))));
    expect(result.error, isFalse, reason: result.errorMessage);
    expect(result.data.data, isA<JmReadingData>());
    expect(result.data.data.eps!.keys, [identity.target]);
    expect(result.data.position(), (ep: 1, page: 3));
    final changed = history.findSync(identity.target)!..ep = 2;
    await history.saveReadHistory(changed, false);
    expect(result.data.position(), isNull);
  });

  test('current progress is reread after an asynchronous detail response',
      () async {
    final identity = await add(0, ep: 1, page: 1);
    final response = Completer<Res<FollowUpdateSnapshot>>();
    final loader =
        HistoryWidgetReader(loadChapters: (_, __) => response.future);
    final pending = prepare(identity, loader: loader);
    await Future<void>.delayed(Duration.zero);
    final changed = history.findSync(identity.target)!
      ..ep = 2
      ..page = 3;
    await history.saveReadHistory(changed, false);
    response.complete(Res(_chapters('picacg', identity.target)));
    final result = await pending;
    expect(result.error, isFalse);
    expect(result.data.position(), (ep: 2, page: 3));
  });

  for (final change in [
    'delete-restore',
    'source',
    'source-replace',
    'account',
    'event'
  ]) {
    test('$change during preparation rejects stale results', () async {
      final identity = await add(0);
      final response = Completer<Res<FollowUpdateSnapshot>>();
      var current = true;
      final pending = prepare(identity,
          current: () => current,
          loader:
              HistoryWidgetReader(loadChapters: (_, __) => response.future));
      await Future<void>.delayed(Duration.zero);
      switch (change) {
        case 'delete-restore':
          final saved = history.findSync(identity.target)!;
          await history.remove(identity.target);
          await history.addHistory(saved);
        case 'source':
          ComicSource.sources = [];
        case 'source-replace':
          ComicSource.sources[0] = ComicSource.named(
              name: 'replacement', key: 'picacg', filePath: '');
        case 'account':
          ComicSource.sources.first.data['token'] = 'new-account';
        case 'event':
          current = false;
      }
      response.complete(Res(_chapters('picacg', identity.target)));
      expect((await pending).error, isTrue);
    });
  }

  for (final type in [1, 5]) {
    test('type $type rejects prepared data after account cookies change',
        () async {
      final identity = await add(type);
      final uri = Uri.https(type == 1 ? 'e-hentai.org' : 'nhentai.net');
      final name = type == 1 ? 'ipb_pass_hash' : 'sessionid';
      cookies.saveFromResponse(uri, [Cookie(name, 'first-session')]);
      final result = await prepare(identity);
      expect(result.error, isFalse);
      expect(result.data.isCurrent, isTrue);
      cookies
          .saveFromResponse(uri, [Cookie('cf_clearance', 'challenge-token')]);
      expect(result.data.isCurrent, isTrue);
      cookies.saveFromResponse(uri, [Cookie(name, 'second-session')]);
      expect(result.data.isCurrent, isFalse);
      expect(result.data.position(), isNull);
      expect(history.findSync(identity.target)!.page, 2);
    });
  }

  test('unknown and out-of-range positions do not default to page one',
      () async {
    final identity = await add(5, ep: 0, page: 0);
    final result = await prepare(identity);
    expect(result.error, isFalse);
    expect(result.data.position(), isNull);
    final changed = history.findSync(identity.target)!
      ..ep = 1
      ..page = 99;
    await history.saveReadHistory(changed, false);
    expect(result.data.position(), isNull);
    expect(history.findSync(identity.target)!.page, 99);
  });

  test(
      'foreign detail identities, incomplete chapters and ambiguous sources are rejected',
      () async {
    final identity = await add(0);
    for (final snapshot in [
      _chapters('jm', '123'),
      _chapters('picacg', 'foreign'),
      _chapters('picacg', '123', single: true)
    ]) {
      final result = await prepare(identity,
          loader: HistoryWidgetReader(
              loadChapters: (_, __) async => Res(snapshot)));
      expect(result.error, isTrue);
    }
    ComicSource.sources
        .add(ComicSource.named(name: 'duplicate', key: 'picacg', filePath: ''));
    expect((await prepare(identity)).error, isTrue);
    expect(history.findSync(identity.target)!.page, 2);
  });

  test(
      'local stable page IDs resume; missing position and rescans never guess progress',
      () async {
    final media = await Directory('${root.path}/Book').create();
    await File('${media.path}/1.png').writeAsBytes([1]);
    await File('${media.path}/2.png').writeAsBytes([2]);
    final location = LocalLibraryLocation.file(media.path, 'Book');
    Future<void> scan() async {
      final scope = await index.beginScan(location, LocalScanMode.book);
      final books = await LocalLibraryScanner(LocalFileDirectoryAccess())
          .scan(location.root, mode: LocalScanMode.book);
      expect(await index.applyScan(scope, books), isTrue);
    }

    await scan();
    final book = index.books(index.roots.single.id).single;
    await history.addHistory(History(HistoryType.localFolder, DateTime.now(),
        'Book', '', '', 1, 2, book.id));
    final identity = HistoryWidgetIdentity(
        type: -1, sourceKey: 'local-folder', target: book.id);
    final result = await prepare(identity);
    expect(result.error, isFalse);
    expect(result.data.position(), isNull);
    await index.savePosition(book, 1, 2);
    expect(result.data.position(), (ep: 1, page: 2));
    await File('${media.path}/3.png').writeAsBytes([3]);
    await scan();
    expect(result.data.position(), isNull);
    expect(history.findSync(book.id)!.page, 2);
    final libraryBackup = LocalLibraryBackup.decode(index.exportLibrary());
    final readingBackup = LocalReadingBackup.decode(index.exportReading());
    await index.clearAll();
    index.mergeBackup(
        library: libraryBackup,
        reading: readingBackup,
        pendingDirectory: '${root.path}/pending');
    expect(index.roots.single.needsReattach, isTrue);
    final detached = await prepare(identity);
    expect(detached.error, isFalse, reason: detached.errorMessage);
    expect(detached.data.position(), isNull);
    expect(history.findSync(book.id)!.page, 2);
  });
}

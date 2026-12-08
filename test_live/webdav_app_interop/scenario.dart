import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/js_engine.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/sync_revision.dart';
import 'package:pica_comic/network/sync_transport.dart';
import 'package:pica_comic/network/webdav.dart';
import 'package:pica_comic/tools/data_backup.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

const _server = String.fromEnvironment('WEBDAV_APP_INTEROP_URL');
const _root = String.fromEnvironment('WEBDAV_APP_INTEROP_ROOT');
const _etagMode =
    String.fromEnvironment('WEBDAV_APP_ETAG', defaultValue: 'required');

Future<void> _signal(Directory run, String name,
    [Map<String, Object?> data = const {}]) async {
  final file = File('${run.path}/$name.json');
  final temporary = File('${file.path}.tmp');
  await temporary.writeAsString(jsonEncode(data), flush: true);
  await temporary.rename(file.path);
}

Future<Map<String, dynamic>> _waitFor(Directory run, String name,
    {bool checkFailures = true}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  final file = File('${run.path}/$name.json');
  while (!await file.exists()) {
    if (checkFailures) {
      for (final role in ['a', 'b']) {
        if (await File('${run.path}/failed-$role.json').exists()) {
          throw StateError('Client $role failed while waiting for $name');
        }
      }
    }
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Timed out waiting for $name; run both client tests '
          'with --concurrency=2');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  return Map<String, dynamic>.from(
      jsonDecode(await file.readAsString()) as Map);
}

// Only scheduling is controlled here. All WebDAV requests, conditional writes,
// backups and restores continue through production implementations.
class _CoordinatedTransport extends WebdavSyncTransport {
  _CoordinatedTransport(super.config, this.run, this.role);

  final Directory run;
  final String role;
  String get peer => role == 'a' ? 'b' : 'a';

  @override
  Future<SyncPointer> pointer() async {
    final result = await super.pointer();
    expect(result.known, isTrue);
    if (_etagMode == 'absent') {
      expect(result.etag, isNull);
    } else {
      expect(result.etag, isNotNull);
      expect(result.etag, isNot('*'));
    }
    await _signal(run, 'pointer-$role', {'etag': result.etag});
    expect((await _waitFor(run, 'pointer-$peer'))['etag'], result.etag);
    return result;
  }

  @override
  Future<void> writeText(String name, String text) async {
    await super.writeText(name, text);
    if (name.startsWith('revision-')) {
      await _signal(run, 'descriptor-$role',
          Map<String, Object?>.from(jsonDecode(text) as Map));
      await _waitFor(run, 'descriptor-$peer');
    }
  }

  @override
  Future<bool> compareAndSetPointer(SyncPointer previous, String text) async {
    final accepted = await super.compareAndSetPointer(previous, text);
    await _signal(run, 'cas-$role', {'accepted': accepted});
    await _waitFor(run, 'cas-$peer');
    return accepted;
  }
}

History _history(String target, int page) => History(
    HistoryType.picacg,
    DateTime.utc(2025),
    target,
    '',
    '',
    page == 0 ? 0 : 1,
    page,
    target,
    page == 0 ? const {} : const {1},
    page == 0 ? null : 20);

Future<void> _favorite(String target) => LocalFavoritesManager().addComic(
    'Interop',
    FavoriteItem(
        target: target,
        name: target,
        author: 'Fixture',
        type: FavoriteType.picacg,
        tags: const [],
        coverPath: ''),
    null,
    false);

Future<void> _accountFixture(String label) async {
  final cookie = Cookie('session', 'fixture-$label')
    ..path = '/session'
    ..expires = DateTime.utc(2040)
    ..secure = true
    ..httpOnly = true;
  SingleInstanceCookieJar.instance!
      .saveFromResponse(Uri.parse('https://fixture.invalid/session'), [cookie]);
  final sources = await Directory('${App.dataPath}/comic_source').create();
  await File('${sources.path}/picacg.data').writeAsString(jsonEncode({
    'account': ['fixture-$label', 'fixture-password'],
    'token': 'fixture-token-$label',
  }));
}

void _expectLocalPaths(String role) {
  expect(appdata.settings[22], '${App.dataPath}/downloads');
  expect(appdata.settings[13], role == 'a' ? '1' : '0');
  expect(appdata.settings[45], startsWith('$_server;;;/pica-app-'));
}

void _expectAccount(String label) {
  final jar = SingleInstanceCookieJar.instance!;
  final cookie =
      jar.loadForRequest(Uri.parse('https://fixture.invalid/session')).single;
  expect(cookie.value, 'fixture-$label');
  expect(cookie.secure && cookie.httpOnly, isTrue);
  expect(cookie.expires?.toUtc(), DateTime.utc(2040));
  expect(
      jar.loadForRequest(Uri.parse('http://fixture.invalid/session')), isEmpty);
  expect(
      jar.loadForRequest(Uri.parse('https://fixture.invalid/other')), isEmpty);
}

Future<void> _expectMerged(String role) async {
  expect(
      LocalFavoritesManager()
          .getAllComics('Interop')
          .map((item) => item.target),
      unorderedEquals(['baseline', 'local-b', 'branch-a', 'branch-b']));
  expect(HistoryManager().getPage().map((item) => item.target),
      unorderedEquals(['baseline', 'read-a', 'read-b']));
  for (final entry in {'baseline': 1, 'read-a': 3, 'read-b': 7}.entries) {
    final history = (await HistoryManager().find(entry.key))!;
    expect(history.page, entry.value);
    expect(history.ep, 1);
    expect(history.readEpisode, {1});
    expect(history.maxPage, 20);
  }
  expect(
      HistoryManager().getPage(browsing: true).map((item) => item.target),
      unorderedEquals(
          ['baseline', 'local-b', 'read-a', 'read-b', 'visit-a', 'visit-b']));
  expect(await HistoryManager().find('local-b'), isNull);
  expect(appdata.settings[9], '3');
  expect(
      appdata.favoriteTags, containsAll(['baseline', 'branch-a', 'branch-b']));
  _expectLocalPaths(role);
  _expectAccount('b');
  final source = jsonDecode(
      await File('${App.dataPath}/comic_source/picacg.data').readAsString());
  expect(source['token'], 'fixture-token-b');
  expect(source['account'], ['fixture-b', 'fixture-password']);
}

Future<void> _reopenAndVerify(String role) async {
  await DataMaintenance.waitForIdle();
  await appdata.waitForSettingsWrites();
  LocalFavoritesManager().close();
  HistoryManager().close();
  SingleInstanceCookieJar.instance!.dispose();
  await LocalFavoritesManager().init(importLegacy: false);
  await HistoryManager().init(importLegacy: false);
  SingleInstanceCookieJar.instance!.init();
  appdata = Appdata();
  await appdata.readData(throwOnError: true);
  await _expectMerged(role);
}

Future<List<SyncRevision>> _revisions(WebdavSyncTransport transport) async {
  final result = <SyncRevision>[];
  for (final name in await transport.list()) {
    final match = RegExp(r'^revision-([a-zA-Z0-9_-]+)\.json$').firstMatch(name);
    if (match == null) continue;
    result.add(SyncRevision.fromJson(
        jsonDecode(await transport.readText(name)), match[1]!));
  }
  return result;
}

Future<int> _verifyArchives(WebdavSyncTransport transport) async {
  final revisions = await _revisions(transport);
  final work = await Directory(App.cachePath).createTemp('interop-verify-');
  try {
    for (final revision in revisions) {
      final file = File('${work.path}/${revision.archiveName}');
      await transport.download(revision.archiveName, file.path);
      expect(await fileDigest(file), revision.sha256);
      final manifest = await extractDataBackup(
          file.path, Directory('${work.path}/${revision.id}'));
      expect(manifest['revision'], revision.metadata);
      expect(
          (manifest['files'] as Map).keys,
          containsAll([
            'appdata',
            'history.db',
            'local_favorite.db',
            'cookies.db',
            'comic_source/picacg.data'
          ]));
    }
    return revisions.length;
  } finally {
    await work.delete(recursive: true);
  }
}

void runWebdavAppClient(String role) {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('independent app $role exports, detects conflicts and restores data',
      () async {
    final uri = Uri.parse(_server);
    if (uri.scheme != 'http' ||
        !['127.0.0.1', '::1'].contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        uri.hasQuery ||
        uri.hasFragment ||
        !['required', 'absent'].contains(_etagMode)) {
      throw ArgumentError('Use an anonymous disposable loopback WebDAV root');
    }
    final root = Directory(_root).absolute;
    if (!RegExp(r'^pica-dav-app-[a-zA-Z0-9_-]+$')
            .hasMatch(root.uri.pathSegments.where((s) => s.isNotEmpty).last) ||
        await FileSystemEntity.type(root.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await root.resolveSymbolicLinks() != root.path) {
      throw ArgumentError('Use a new empty pica-dav-app-* temporary directory');
    }
    final run = Directory('${root.path}/run');
    if (role == 'a') {
      expect(await root.list().toList(), isEmpty);
      await run.create();
      await _signal(run, 'ready', {'name': 'pica-app-${const Uuid().v4()}'});
    }
    final name = (await _waitFor(run, 'ready'))['name'] as String;
    final previousHttpOverrides = HttpOverrides.current;
    // This opt-in suite uses real HTTP, not the widget binding's HTTP 400 stub.
    HttpOverrides.global = null;
    final local = Directory('${run.path}/client-$role');
    final catalog = WebdavSyncTransport([_server, '', '', '/$name/']);
    var ownsCollection = false;
    var favoritesOpened = false;
    var historiesOpened = false;
    var stage = 'initialize';
    Map<String, Object?>? evidence;
    addTearDown(() async {
      try {
        await DataMaintenance.waitForIdle();
        await appdata.waitForSettingsWrites();
        await downloadManager.dispose();
        JsEngine().dispose();
        if (favoritesOpened) LocalFavoritesManager().close();
        if (historiesOpened) HistoryManager().close();
        SingleInstanceCookieJar.instance?.dispose();
        if (await local.exists()) await local.delete(recursive: true);
        if (role == 'b') {
          await _signal(run, 'stopped-b');
        } else {
          try {
            await _waitFor(run, 'stopped-b', checkFailures: false);
          } finally {
            if (ownsCollection) {
              await catalog.client.remove('/$name/');
              expect(
                  (await catalog.client.readDir('/'))
                      .map((entry) => entry.name),
                  isNot(contains(name)));
            }
          }
          await run.delete(recursive: true);
          expect(await root.list().toList(), isEmpty);
        }
      } finally {
        catalog.close();
        HttpOverrides.global = previousHttpOverrides;
      }
      if (evidence != null) {
        stdout.writeln('WEBDAV_APP_INTEROP ${jsonEncode({
              ...evidence,
              'cleanupPassed': true,
            })}');
      }
    });
    try {
      await local.create();
      App.dataPath = (await Directory('${local.path}/data').create()).path;
      App.cachePath = (await Directory('${local.path}/cache').create()).path;
      // Opt-in tests live outside the default test/ discovery root.
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      AppTranslation.translations = const {};
      SecretStoreRegistry.configure(MemorySecretStore());
      appdata.settings[82] = '000000';
      appdata.settings[22] = '${App.dataPath}/downloads';
      appdata.settings[13] = role == 'a' ? '1' : '0';
      await LocalFavoritesManager().init(importLegacy: false);
      favoritesOpened = true;
      await HistoryManager().init(importLegacy: false);
      historiesOpened = true;
      SingleInstanceCookieJar('${App.dataPath}/cookies.db');
      await JsEngine().init(throwOnError: true);
      await downloadManager.init();
      expect(
          await Webdav.saveConfig(
              url: _server,
              username: '',
              password: '',
              path: '/$name/',
              sync: false),
          isTrue);
      await DataMaintenance.run(() async {
        LocalFavoritesManager().createFolder('Interop');
        if (role == 'a') {
          await _favorite('baseline');
          await _favorite('deleted-baseline');
          await HistoryManager().addHistory(_history('baseline', 1));
          appdata.settings[9] = '2';
          appdata.favoriteTags.add('baseline');
          await _accountFixture('baseline');
        } else {
          await _favorite('local-b');
          await HistoryManager().addBrowsingHistory(_history('local-b', 0));
        }
        await appdata.writeData(false);
      }, suppressSync: true);

      stage = 'baseline';
      if (role == 'a') {
        final response =
            await catalog.client.c.req(catalog.client, 'MKCOL', '/$name/');
        expect(response.statusCode, HttpStatus.created);
        ownsCollection = true;
        expect(await Webdav.uploadData(), isTrue);
        expect(Webdav.lastResult.status, SyncStatus.success);
        await _signal(
            run, 'baseline', {'id': Webdav.lastResult.heads.single.id});
        await _waitFor(run, 'baseline-b');
      } else {
        await _waitFor(run, 'baseline');
        expect(await Webdav.downloadData(), isTrue);
        expect(Webdav.lastResult.status, SyncStatus.success);
        expect(
            LocalFavoritesManager()
                .getAllComics('Interop')
                .map((c) => c.target),
            unorderedEquals(['baseline', 'deleted-baseline', 'local-b']));
        expect((await HistoryManager().find('baseline'))!.page, 1);
        expect(HistoryManager().getPage(browsing: true).map((c) => c.target),
            unorderedEquals(['baseline', 'local-b']));
        expect(await HistoryManager().find('local-b'), isNull);
        _expectAccount('baseline');
        _expectLocalPaths(role);
        await _signal(run, 'baseline-b');
      }

      stage = 'concurrent-publication';
      await DataMaintenance.run(() async {
        await _favorite('branch-$role');
        await HistoryManager()
            .addHistory(_history('read-$role', role == 'a' ? 3 : 7));
        await HistoryManager().addBrowsingHistory(_history('visit-$role', 0));
        if (role == 'a') {
          await LocalFavoritesManager().deleteComicWithTarget(
              'Interop', 'deleted-baseline', FavoriteType.picacg);
        }
        appdata.settings[9] = role == 'a' ? '1' : '3';
        appdata.favoriteTags.add('branch-$role');
        await _accountFixture(role);
        await appdata.writeData(false);
      }, suppressSync: true);
      Webdav.transportFactory =
          (config) => _CoordinatedTransport(config, run, role);
      expect(await Webdav.uploadData(), isTrue);
      expect(Webdav.lastResult.status, SyncStatus.conflict);
      expect(Webdav.lastResult.heads, hasLength(2));
      Webdav.transportFactory = WebdavSyncTransport.new;
      await _signal(run, 'published-$role');
      await _waitFor(run, role == 'a' ? 'published-b' : 'published-a');

      stage = 'conflict-no-overwrite';
      final before = jsonEncode(appdata.toJson(includeSensitive: true));
      final favoritesBefore = LocalFavoritesManager()
          .getAllComics('Interop')
          .map((item) => item.target)
          .toList();
      final historyBefore =
          HistoryManager().getPage().map((item) => item.target).toList();
      expect(await Webdav.downloadData(), isFalse);
      expect(Webdav.lastResult.status, SyncStatus.conflict);
      expect(Webdav.lastResult.heads, hasLength(2));
      expect(jsonEncode(appdata.toJson(includeSensitive: true)), before);
      expect(
          LocalFavoritesManager().getAllComics('Interop').map((c) => c.target),
          favoritesBefore);
      expect(HistoryManager().getPage().map((h) => h.target), historyBefore);
      _expectAccount(role);
      await _signal(run, 'conflict-$role');

      stage = 'explicit-merge';
      if (role == 'a') {
        await _waitFor(run, 'conflict-b');
        final branchB = await _waitFor(run, 'descriptor-b');
        expect(
            await Webdav.resolveConflict(
                settingsRevision: branchB['id'] as String),
            isTrue);
        expect(Webdav.lastResult.status, SyncStatus.success);
        final merged = Webdav.lastResult.heads.single;
        expect(
            merged.parents,
            unorderedEquals([
              (await _waitFor(run, 'descriptor-a'))['id'],
              branchB['id'],
            ]));
        await _expectMerged(role);
        expect(await _verifyArchives(catalog), 4);
        await _signal(run, 'merged', {'id': merged.id});
      } else {
        final merged = await _waitFor(run, 'merged');
        expect(await Webdav.downloadData(), isTrue);
        expect(Webdav.lastResult.status, SyncStatus.success);
        expect(Webdav.lastResult.heads.single.id, merged['id']);
        await _expectMerged(role);
      }
      stage = 'durable-reopen';
      await _reopenAndVerify(role);
      expect(await Webdav.downloadData(), isTrue);
      expect(Webdav.lastResult.status, SyncStatus.unchanged);
      expect(await Directory(App.cachePath).list().toList(), isEmpty);
      await _signal(run, 'complete-$role', {'pid': pid});
      final peer =
          await _waitFor(run, role == 'a' ? 'complete-b' : 'complete-a');
      expect(peer['pid'], isNot(pid));
      final cas = [await _waitFor(run, 'cas-a'), await _waitFor(run, 'cas-b')];
      final accepted = cas.where((result) => result['accepted'] == true).length;
      expect(accepted, _etagMode == 'absent' ? 2 : inInclusiveRange(1, 2));
      evidence = {
        'passed': true,
        'client': role,
        'pid': pid,
        'etagMode': _etagMode,
        'concurrentAcceptedWrites': accepted,
        'retainedConflictHeads': 2,
        'mergedHeads': 1,
        'favorites': 4,
        'readingRecords': 3,
        'browsingRecords': 6,
        'durableReopenPassed': true,
        if (role == 'a') 'verifiedArchives': 4,
      };
    } catch (_) {
      await _signal(run, 'failed-$role', {'stage': stage});
      rethrow;
    }
  },
      timeout: const Timeout(Duration(minutes: 4)),
      skip: _server.isEmpty || _root.isEmpty
          ? 'opt-in disposable WebDAV backend and two isolated app directories'
          : false);
}

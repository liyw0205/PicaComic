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
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'webdav_legacy_interop/legacy_client.dart' as legacy;

const _server = String.fromEnvironment('WEBDAV_LEGACY_INTEROP_URL');

Future<void> _legacyDatabases(String root) async {
  final favorites = sqlite3.open('$root/local_favorite.db');
  try {
    favorites.execute('''
      CREATE TABLE folder_order (folder_name TEXT PRIMARY KEY, order_value INT);
      CREATE TABLE folder_sync (folder_name TEXT PRIMARY KEY, time TEXT,
          key TEXT, sync_data TEXT);
      CREATE TABLE Interop (target TEXT, name TEXT, author TEXT, type INT,
          tags TEXT, cover_path TEXT, time TEXT, display_order INT,
          PRIMARY KEY (target, type));
      INSERT INTO folder_order VALUES ('Interop', 0);
    ''');
    favorites.execute('INSERT INTO Interop VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        ['legacy', 'Legacy', 'Fixture', 0, '', '', '2025-01-01 00:00:00', 0]);
  } finally {
    favorites.dispose();
  }
  final history = sqlite3.open('$root/history.db');
  try {
    history.execute('''
      CREATE TABLE history (target TEXT PRIMARY KEY, title TEXT, subtitle TEXT,
          cover TEXT, time INT, type INT, ep INT, page INT,
          readEpisode TEXT, max_page INT);
    ''');
    history.execute('INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        ['legacy', 'Legacy', '', '', 1735689600000, 0, 1, 5, '1', 20]);
  } finally {
    history.dispose();
  }
  final jar = CookieJarSql('$root/cookies.db');
  try {
    jar.saveFromResponse(Uri.parse('https://fixture.invalid/'),
        [Cookie('session', 'fixture-legacy')..secure = true]);
  } finally {
    jar.dispose();
  }
  await Directory('$root/comic_source').create();
  await File('$root/comic_source/picacg.data')
      .writeAsString('{"token":"fixture-legacy"}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'legacy retention and v2 ancestry have an explicit compatibility boundary',
      () async {
    final uri = Uri.parse(_server);
    if (uri.scheme != 'http' ||
        !['127.0.0.1', '::1'].contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError('Use an anonymous disposable loopback WebDAV root');
    }
    final previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final root = await Directory.systemTemp.createTemp('pica-dav-legacy-');
    final name = 'pica-legacy-${const Uuid().v4()}';
    final directory = '/$name/';
    final transport = WebdavSyncTransport([_server, '', '', directory]);
    var ownsCollection = false;
    var favoritesOpened = false;
    var historiesOpened = false;
    Map<String, Object?>? evidence;
    addTearDown(() async {
      try {
        await DataMaintenance.waitForIdle();
        await appdata.waitForSettingsWrites();
        await Future.wait(legacy.appdata.writes);
        await downloadManager.dispose();
        JsEngine().dispose();
        if (favoritesOpened) LocalFavoritesManager().close();
        if (historiesOpened) HistoryManager().close();
        SingleInstanceCookieJar.instance?.dispose();
        if (ownsCollection) {
          await transport.client.remove(directory);
          expect((await transport.client.readDir('/')).map((e) => e.name),
              isNot(contains(name)));
        }
        await root.delete(recursive: true);
      } finally {
        transport.close();
        HttpOverrides.global = previousHttpOverrides;
      }
      if (evidence != null) {
        stdout.writeln('WEBDAV_LEGACY_INTEROP ${jsonEncode({
              ...evidence,
              'cleanupPassed': true,
            })}');
      }
    });
    App.dataPath = (await Directory('${root.path}/current-data').create()).path;
    App.cachePath =
        (await Directory('${root.path}/current-cache').create()).path;
    legacy.App.dataPath =
        (await Directory('${root.path}/old-data').create()).path;
    legacy.App.cachePath =
        (await Directory('${root.path}/old-cache').create()).path;
    // Opt-in tests live outside the default test/ discovery root.
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    AppTranslation.translations = const {};
    SecretStoreRegistry.configure(MemorySecretStore());
    appdata.settings[82] = '000000';
    appdata.settings[22] = '${App.dataPath}/downloads';
    await LocalFavoritesManager().init(importLegacy: false);
    favoritesOpened = true;
    await HistoryManager().init(importLegacy: false);
    historiesOpened = true;
    SingleInstanceCookieJar('${App.dataPath}/cookies.db');
    await JsEngine().init(throwOnError: true);
    await downloadManager.init();
    await _legacyDatabases(legacy.App.dataPath);
    legacy.appdata.settings = List.of(appdata.settings.take(92));
    legacy.appdata.settings[45] = '$_server;;;$directory';
    legacy.appdata.settings[9] = '2';
    final created =
        await transport.client.c.req(transport.client, 'MKCOL', directory);
    expect(created.statusCode, HttpStatus.created);
    ownsCollection = true;
    expect(
        await Webdav.saveConfig(
            url: _server,
            username: '',
            password: '',
            path: directory,
            sync: false),
        isTrue);

    // First publish: no synthetic numeric archive or modern writer involved.
    expect(await legacy.Webdav.uploadData(), isTrue);
    final version = legacy.appdata.settings[46];
    expect(await transport.list(), ['$version.picadata']);
    final oldArchive = File('${legacy.App.cachePath}/userdata.picadata');
    final initialDigest = await fileDigest(oldArchive);
    final ancestor = await oldArchive.copy('${root.path}/ancestor.picadata');
    final extracted = Directory('${root.path}/old-extracted');
    expect(await extractDataBackup(oldArchive.path, extracted), isEmpty);
    expect(await Webdav.downloadData(), isTrue);
    expect(Webdav.lastResult.status, SyncStatus.success);
    expect(Webdav.lastResult.heads.single.id, 'legacy-$version');
    expect(LocalFavoritesManager().getAllComics('Interop').single.target,
        'legacy');
    final restored = (await HistoryManager().find('legacy'))!;
    expect(restored.page, 5);
    expect(restored.readEpisode, {1});
    expect(appdata.settings[9], '2');
    expect(appdata.settings[22], '${App.dataPath}/downloads');
    expect(
        SingleInstanceCookieJar.instance!
            .loadForRequest(Uri.parse('https://fixture.invalid/'))
            .single
            .value,
        'fixture-legacy');
    await DataMaintenance.run(() async {
      await LocalFavoritesManager().addComic(
          'Interop',
          FavoriteItem(
              target: 'v2',
              name: 'V2',
              author: 'Fixture',
              type: FavoriteType.picacg,
              tags: const [],
              coverPath: ''),
          null,
          false);
      await appdata.updateSettings(false);
    }, suppressSync: true);
    expect(await Webdav.uploadData(), isTrue);
    expect(Webdav.lastResult.status, SyncStatus.success);
    final revision = Webdav.lastResult.heads.single;
    expect(revision.parents, ['legacy-$version']);
    final currentArchive = File('${root.path}/v2.picadata');
    await transport.download(revision.archiveName, currentArchive.path);
    expect(await fileDigest(currentArchive), revision.sha256);

    // Force the actual old selection code. The adapter only observes bytes;
    // it does not claim that the complete old application's restore ran.
    expect(
        await legacy.Webdav.downloadData(legacy.appdata.settings[45]), isTrue);
    expect(legacy.deliveredArchive, await oldArchive.readAsBytes());

    // A new timestamp is required to exercise deletion of a different name.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (
        (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString() == version) {
      expect(DateTime.now().isBefore(deadline), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await legacy.Webdav.uploadData(), isTrue);
    final nextVersion = legacy.appdata.settings[46];
    expect(nextVersion, isNot(version));
    expect(int.parse(nextVersion) ~/ 86400, int.parse(version) ~/ 86400,
        reason: 'Run away from UTC midnight for the old same-day policy');
    final deletionDeadline = DateTime.now().add(const Duration(seconds: 5));
    var names = await transport.list();
    while (names.contains('$version.picadata')) {
      expect(DateTime.now().isBefore(deletionDeadline), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      names = await transport.list();
    }
    expect(
        names,
        containsAll([
          revision.archiveName,
          revision.descriptorName,
          '$nextVersion.picadata'
        ]));
    final beforeSettings = jsonEncode(appdata.toJson(includeSensitive: true));
    expect(await Webdav.downloadData(), isFalse);
    expect(Webdav.lastResult.status, SyncStatus.failed);
    expect(jsonEncode(appdata.toJson(includeSensitive: true)), beforeSettings);
    expect(LocalFavoritesManager().getAllComics('Interop').map((c) => c.target),
        unorderedEquals(['legacy', 'v2']));
    expect((await HistoryManager().find('legacy'))!.page, 5);

    // Restore only the exact original ancestor, then verify conflict discovery
    // and explicit recovery instead of weakening missing-parent validation.
    expect(await fileDigest(oldArchive), isNot(initialDigest));
    expect(await fileDigest(ancestor), initialDigest);
    await transport.upload(ancestor.path, '$version.picadata');
    expect(await Webdav.downloadData(), isFalse);
    expect(Webdav.lastResult.status, SyncStatus.conflict);
    expect(Webdav.lastResult.heads.map((head) => head.id),
        unorderedEquals([revision.id, 'legacy-$nextVersion']));
    expect(await Webdav.resolveConflict(settingsRevision: revision.id), isTrue);
    expect(Webdav.lastResult.status, SyncStatus.success);
    expect(Webdav.lastResult.heads.single.parents,
        unorderedEquals([revision.id, 'legacy-$nextVersion']));
    expect(LocalFavoritesManager().getAllComics('Interop').map((c) => c.target),
        unorderedEquals(['legacy', 'v2']));
    await transport.download(revision.archiveName, currentArchive.path);
    expect(await fileDigest(currentArchive), revision.sha256);
    expect(await Webdav.downloadData(), isTrue);
    expect(Webdav.lastResult.status, SyncStatus.unchanged);
    evidence = {
      'passed': true,
      'legacySource': '631954f0846a1ce2beea114cb6449099680dd6a4',
      'legacyArchiveImported': true,
      'legacyReaderSelectedV2': false,
      'legacyPrunedAncestor': true,
      'missingAncestorRejected': true,
      'currentDataPreserved': true,
      'v2ArchivePreserved': true,
      'exactAncestorRecoveryPassed': true,
      'fullLegacyAppRestoreTested': false,
    };
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: _server.isEmpty
          ? 'opt-in disposable legacy WebDAV protocol replay'
          : false);
}

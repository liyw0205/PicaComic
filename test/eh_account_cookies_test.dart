import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/account_cookies.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory root;
  late CookieJarSql jar;
  late Database observer;
  late EhAccountCookies manager;
  late Uri site;
  late bool current;
  late List<EhCookieSnapshot> committed;
  bool disposed = false;

  List<Map<String, Object?>> rows() => observer
      .select('SELECT * FROM cookies ORDER BY domain, path, name')
      .map((row) => Map<String, Object?>.from(row))
      .toList();

  setUp(() async {
    await DataMaintenance.waitForIdle();
    root = await Directory.systemTemp.createTemp('eh-cookie-store-');
    jar = CookieJarSql('${root.path}/cookies.sqlite');
    disposed = false;
    observer = sqlite3.open(jar.path);
    site = Uri.https('e-hentai.org');
    current = true;
    committed = [];
    manager = EhAccountCookies(
      cookieJar: jar,
      site: () => site,
      isCurrent: () => current,
      onCommitted: committed.add,
    );
    for (final host in ['e-hentai.org', 'exhentai.org']) {
      jar.saveFromResponse(Uri.https(host), [
        Cookie('ipb_member_id', '12345'),
        Cookie('ipb_pass_hash', 'fixture-hash'),
        Cookie('igneous', 'old-igneous'),
        Cookie('nw', '1'),
      ]);
    }
  });

  tearDown(() async {
    await DataMaintenance.waitForIdle();
    observer.dispose();
    if (!disposed) jar.dispose();
    await root.delete(recursive: true);
  });

  test('reads the selected site from SQLite, not network account fields', () {
    jar.saveFromResponse(Uri.https('exhentai.org'), [
      Cookie('igneous', 'ex-igneous'),
    ]);
    expect(manager.read().values['igneous'], 'old-igneous');
    site = Uri.https('exhentai.org');
    final snapshot = manager.read();
    expect(snapshot.site.host, 'exhentai.org');
    expect(snapshot.values['igneous'], 'ex-igneous');
    expect(snapshot.header, contains('nw=1'));
    expect(committed, isEmpty);
  });

  test('updates both sites while retaining all other records and attributes',
      () async {
    jar.saveCookies([
      Cookie('igneous', 'dot-igneous')
        ..domain = '.exhentai.org'
        ..path = '/'
        ..expires = DateTime.utc(2040)
        ..secure = true
        ..httpOnly = true,
      Cookie('igneous', 'subpath-igneous')
        ..domain = '.exhentai.org'
        ..path = '/g',
      Cookie('igneous', 'foreign-igneous')
        ..domain = 'other.example'
        ..path = '/',
      Cookie('igneous', 'subdomain-igneous')
        ..domain = 'images.exhentai.org'
        ..path = '/',
    ]);
    final before = rows();
    final snapshot =
        await manager.saveIgneous(manager.read(), ' next-igneous ');
    final expected = before.map((row) {
      if (EhAccountCookies.domains.contains(row['domain']) &&
          row['name'] == 'igneous' &&
          row['path'] == '/') {
        return {...row, 'value': 'next-igneous'};
      }
      return row;
    }).toList();
    expect(rows(), expected);
    expect(snapshot.values['igneous'], 'next-igneous');
    expect(committed, [snapshot]);
    expect(manager.isCurrent(snapshot), isTrue);
  });

  test('a real second-site write failure rolls back the whole transaction',
      () async {
    observer.execute('''
      CREATE TRIGGER reject_igneous BEFORE INSERT ON cookies
      WHEN NEW.name = 'igneous' AND NEW.value = 'next-igneous'
        AND NEW.domain IN ('exhentai.org', '.exhentai.org')
      BEGIN SELECT RAISE(ABORT, 'injected write failure'); END;
    ''');
    final before = rows();
    final snapshot = manager.read();
    await expectLater(manager.saveIgneous(snapshot, 'next-igneous'),
        throwsA(isA<SqliteException>()));
    expect(rows(), before);
    expect(manager.read().header, snapshot.header);
    expect(manager.isCurrent(snapshot), isTrue);
    expect(committed, isEmpty);
  });

  test('an empty value removes only managed root igneous records', () async {
    jar.saveCookies([
      Cookie('igneous', 'subpath-igneous')
        ..domain = '.exhentai.org'
        ..path = '/g',
    ]);
    final before = rows();
    final saved = await manager.saveIgneous(manager.read(), '');
    expect(
        rows(),
        before
            .where((row) =>
                !(EhAccountCookies.domains.contains(row['domain']) &&
                    row['name'] == 'igneous' &&
                    row['path'] == '/'))
            .toList());
    expect(saved.values['igneous'], isEmpty);
    expect(saved.hasIdentity, isTrue);
  });

  test('missing root values are added safely to both sites', () async {
    await manager.saveIgneous(manager.read(), '');
    await manager.saveIgneous(manager.read(), 'next-igneous');
    final added = rows().where((row) => row['name'] == 'igneous').toList();
    expect(added.map((row) => row['domain']).toSet(),
        {'.e-hentai.org', '.exhentai.org'});
    expect(added.every((row) => row['secure'] == 1 && row['httpOnly'] == 1),
        isTrue);
  });

  test('expired root values on the other site cannot suppress a new value',
      () async {
    jar.saveFromResponse(Uri.https('exhentai.org'), [
      Cookie('igneous', 'expired-igneous')..expires = DateTime.utc(2000),
    ]);
    await manager.saveIgneous(manager.read(), 'next-igneous');
    expect(
        jar
            .loadForRequest(Uri.https('exhentai.org'))
            .where((cookie) => cookie.name == 'igneous')
            .map((cookie) => cookie.value),
        ['next-igneous']);
  });

  test('invalid values never alter records or publish memory', () async {
    final before = rows();
    for (final value in [
      'bad value',
      'bad;value',
      'bad,value',
      'bad"value',
      r'bad\value',
      'bad\u007fvalue',
      'bad\u0000value',
      'bad\u4e2dvalue',
      'a' * 4097,
    ]) {
      expect(EhAccountCookies.isValidIgneous(value), isFalse);
      await expectLater(manager.saveIgneous(manager.read(), value),
          throwsA(isA<FormatException>()));
      expect(rows(), before);
    }
    expect(EhAccountCookies.isValidIgneous(' a=b+/._- '), isTrue);
    expect(EhAccountCookies.isValidIgneous(''), isTrue);
    expect(committed, isEmpty);
  });

  test('old snapshots and a snapshot owned by another manager are rejected',
      () async {
    final old = manager.read();
    jar.saveFromResponse(site, [Cookie('igneous', 'external-igneous')]);
    await expectLater(manager.saveIgneous(old, 'next-igneous'),
        throwsA(isA<EhCookieSessionChanged>()));
    final other = EhAccountCookies(cookieJar: jar, site: () => site);
    await expectLater(manager.saveIgneous(other.read(), 'next-igneous'),
        throwsA(isA<EhCookieSessionChanged>()));
    expect(manager.read().values['igneous'], 'external-igneous');
    expect(committed, isEmpty);
  });

  test('restoring identical values still invalidates the old session snapshot',
      () async {
    final old = manager.read();
    jar.replaceCookiesForDomains(EhAccountCookies.domains,
        jar.loadCookiesForDomains(EhAccountCookies.domains));
    expect(manager.isCurrent(old), isFalse);
    await expectLater(manager.saveIgneous(old, 'next-igneous'),
        throwsA(isA<EhCookieSessionChanged>()));
    expect(manager.isCurrent(manager.read()), isTrue);
  });

  test('site changes and missing account identity reject edits', () async {
    final old = manager.read();
    site = Uri.https('exhentai.org');
    await expectLater(manager.saveIgneous(old, 'next-igneous'),
        throwsA(isA<EhCookieSessionChanged>()));
    jar.deleteUri(Uri.https('exhentai.org'));
    final empty = manager.read();
    expect(empty.hasIdentity, isFalse);
    await expectLater(manager.saveIgneous(empty, 'next-igneous'),
        throwsA(isA<EhCookieSessionChanged>()));
    expect(committed, isEmpty);
  });

  for (final invalidate in ['session', 'page', 'restore']) {
    test('$invalidate changes while queued prevent any write', () async {
      final entered = Completer<void>();
      final gate = Completer<void>();
      final before = rows();
      final old = manager.read();
      final maintenance = DataMaintenance.run(() async {
        entered.complete();
        await gate.future;
      });
      await entered.future;
      var pageCurrent = true;
      final result = expectLater(
          manager.saveIgneous(old, 'next-igneous',
              canCommit: () => pageCurrent),
          throwsA(isA<EhCookieSessionChanged>()));
      if (invalidate == 'session') current = false;
      if (invalidate == 'page') pageCurrent = false;
      if (invalidate == 'restore') {
        jar.replaceCookiesForDomains(EhAccountCookies.domains,
            jar.loadCookiesForDomains(EhAccountCookies.domains));
      }
      gate.complete();
      await maintenance;
      await result;
      expect(rows(), before);
      expect(committed, isEmpty);
    });
  }

  test('a closed database fails without changing persisted records', () async {
    final before = rows();
    final old = manager.read();
    jar.dispose();
    disposed = true;
    await expectLater(
        manager.saveIgneous(old, 'next-igneous'), throwsA(anything));
    expect(rows(), before);
    expect(committed, isEmpty);
  });
}

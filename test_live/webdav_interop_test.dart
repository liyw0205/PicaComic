import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/sync_revision.dart';
import 'package:pica_comic/network/sync_transport.dart';
import 'package:uuid/uuid.dart';

const _server = String.fromEnvironment('WEBDAV_INTEROP_URL');

void main() {
  test('independent WebDAV backend preserves competing client revisions',
      () async {
    final uri = Uri.parse(_server);
    if (uri.scheme != 'http' ||
        !['127.0.0.1', '::1'].contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError('Use an anonymous, disposable loopback WebDAV root');
    }
    final name = 'pica-interop-${const Uuid().v4()}';
    final directory = '/$name/';
    final local = await Directory.systemTemp.createTemp('pica-dav-interop-');
    final a = WebdavSyncTransport([_server, '', '', directory]);
    final b = WebdavSyncTransport([_server, '', '', directory]);
    var created = false;
    Map<String, Object>? evidence;
    addTearDown(() async {
      try {
        if (created) {
          await a.client.remove(directory);
          expect((await a.client.readDir('/')).map((entry) => entry.name),
              isNot(contains(name)));
        }
      } finally {
        a.close();
        b.close();
        await local.delete(recursive: true);
      }
      if (evidence != null) {
        stdout.writeln('WEBDAV_INTEROP ${jsonEncode(evidence)}');
      }
    });
    // MKCOL must create this run's directory, not reuse an existing collection.
    final response = await a.client.c.req(a.client, 'MKCOL', directory);
    expect(response.statusCode, HttpStatus.created);
    created = true;
    expect(await b.list(), isEmpty);

    Future<SyncRevision> publish(
        WebdavSyncTransport client, String id, List<String> parents) async {
      final seed = utf8.encode(id);
      final bytes = List<int>.generate(
          65537, (i) => (i * 37 + seed[i % seed.length]) % 256);
      final source = File('${local.path}/$id.picadata');
      await source.writeAsBytes(bytes);
      final revision = SyncRevision(
          id: id,
          device: 'device-$id',
          parents: parents,
          sha256: sha256.convert(bytes).toString());
      await client.upload(source.path, revision.archiveName);
      final copy = File('${local.path}/$id.copy');
      await client.download(revision.archiveName, copy.path);
      expect(await copy.readAsBytes(), bytes);
      expect(
          sha256.convert(await copy.readAsBytes()).toString(), revision.sha256);
      await client.writeText(
          revision.descriptorName, encodeSyncRevision(revision));
      final saved = SyncRevision.fromJson(
          jsonDecode(await client.readText(revision.descriptorName)), id);
      expect(saved.toJson(), revision.toJson());
      return revision;
    }

    String pointerFor(String id) => jsonEncode({
          'protocol': 2,
          'heads': [id]
        });

    final missing = await Future.wait([a.pointer(), b.pointer()]);
    expect(missing.every((pointer) => pointer.known && pointer.etag == '*'),
        isTrue);
    final baseline = await publish(a, 'baseline', []);
    expect(await a.compareAndSetPointer(missing[0], pointerFor(baseline.id)),
        isTrue);
    expect(await b.compareAndSetPointer(missing[1], pointerFor('stale-create')),
        isFalse);
    expect(
        jsonDecode(await b.readText('sync-head.json'))['heads'], ['baseline']);

    final current = await a.pointer();
    expect(current.known && current.etag != null, isTrue);
    final updated = jsonEncode({
      'protocol': 2,
      'heads': [baseline.id],
      'probe': 'changed-length',
    });
    expect(await a.compareAndSetPointer(current, updated), isTrue);
    expect((await b.pointer()).etag, isNot(current.etag));
    expect(await b.compareAndSetPointer(current, pointerFor('stale-update')),
        isFalse);
    expect(await b.readText('sync-head.json'), updated);
    expect(
        await a.compareAndSetPointer(
            await a.pointer(), pointerFor(baseline.id)),
        isTrue);

    final previous = await Future.wait([a.pointer(), b.pointer()]);
    expect(previous.every((pointer) => pointer.known && pointer.etag != null),
        isTrue);
    expect(previous[0].etag, previous[1].etag);
    final branches = await Future.wait([
      publish(a, 'client-a', [baseline.id]),
      publish(b, 'client-b', [baseline.id]),
    ]);
    final cas = await Future.wait([
      a.compareAndSetPointer(previous[0], pointerFor(branches[0].id)),
      b.compareAndSetPointer(previous[1], pointerFor(branches[1].id)),
    ]);
    // Conditional checks are not necessarily atomic on a real backend.
    // The immutable graph must retain both branches regardless of CAS success.
    expect(cas.where((accepted) => accepted).length, inInclusiveRange(1, 2));
    final heads =
        jsonDecode(await b.readText('sync-head.json'))['heads'] as List;
    expect(heads, hasLength(1));
    expect([
      for (var i = 0; i < cas.length; i++)
        if (cas[i]) branches[i].id,
    ], contains(heads.single));

    final names = await a.list();
    expect(
        names,
        containsAll([
          'sync-head.json',
          for (final revision in [baseline, ...branches]) ...[
            revision.archiveName,
            revision.descriptorName,
          ],
        ]));
    final revisions = <SyncRevision>[];
    for (final revision in [baseline, ...branches]) {
      revisions.add(SyncRevision.fromJson(
          jsonDecode(await b.readText(revision.descriptorName)), revision.id));
    }
    expect(revisionHeads(revisions).map((revision) => revision.id),
        ['client-a', 'client-b']);
    evidence = {
      'passed': true,
      'binaryBytesPerRevision': 65537,
      'verifiedRevisions': revisions.length,
      'concurrentAcceptedWrites': cas.where((accepted) => accepted).length,
      'retainedBranches': revisionHeads(revisions).length,
      'cleanupPassed': true,
    };
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: _server.isEmpty ? 'opt-in disposable WebDAV backend' : false);
}

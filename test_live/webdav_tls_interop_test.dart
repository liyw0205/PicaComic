import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/sync_revision.dart';
import 'package:pica_comic/network/sync_transport.dart';
import 'package:uuid/uuid.dart';
import 'package:webdav_client/webdav_client.dart' show AuthType;

const _root = String.fromEnvironment('WEBDAV_TLS_INTEROP_ROOT');

void main() {
  test('strict TLS and authenticated WebDAV preserve data on rejected requests',
      () async {
    final root = Directory(_root);
    if (!root.isAbsolute ||
        !root.uri.pathSegments
            .where((part) => part.isNotEmpty)
            .last
            .startsWith('pica-dav-tls-') ||
        await root.resolveSymbolicLinks() != root.path) {
      throw ArgumentError('Use this run\'s disposable TLS backend directory');
    }
    final fixtureFile = File('${root.path}/fixture.json');
    if (await fixtureFile.resolveSymbolicLinks() != fixtureFile.path) {
      throw ArgumentError('The fixture must not be a symlink');
    }
    final fixture =
        jsonDecode(await fixtureFile.readAsString()) as Map<String, dynamic>;
    final server = fixture['url'] as String;
    final uri = Uri.parse(server);
    final caFile = fixture['caFile'] as String;
    final user = fixture['user'] as String;
    final password = fixture['password'] as String;
    final mode = fixture['authMode'] as String;
    if (fixture['protocol'] != 'pica-webdav-tls-fixture-v1' ||
        uri.scheme != 'https' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        uri.hasQuery ||
        uri.hasFragment ||
        !RegExp(r'^certs-[a-zA-Z0-9_-]+/ca\.pem$').hasMatch(caFile) ||
        !['basic', 'digest'].contains(mode) ||
        user != 'pica-fixture' ||
        !RegExp(r'^[a-f0-9]{48}$').hasMatch(password)) {
      throw ArgumentError('Invalid disposable TLS backend fixture');
    }
    final certificate = File('${root.path}/$caFile');
    if (await certificate.resolveSymbolicLinks() != certificate.path) {
      throw ArgumentError('The fixture CA must not be a symlink');
    }
    final context = SecurityContext(withTrustedRoots: true)
      ..setTrustedCertificatesBytes(await certificate.readAsBytes());
    final name = 'pica-tls-${const Uuid().v4()}';
    final directory = '/$name/';
    final local = await Directory.systemTemp.createTemp('pica-dav-tls-client-');
    final clients = <WebdavSyncTransport>[];
    WebdavSyncTransport client(String endpoint, String username, String secret,
        {bool trustFixture = true}) {
      final transport =
          WebdavSyncTransport([endpoint, username, secret, directory]);
      clients.add(transport);
      if (trustFixture) {
        transport.client.c.httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () => HttpClient(context: context));
      }
      return transport;
    }

    final a = client(server, user, password);
    final b = client(server, user, password);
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
        for (final transport in clients) {
          transport.close();
        }
        await local.delete(recursive: true);
      }
      if (evidence != null) {
        stdout.writeln('WEBDAV_TLS_INTEROP ${jsonEncode({
              ...evidence,
              'cleanupPassed': true,
            })}');
      }
    });
    final made = await a.client.c.req(a.client, 'MKCOL', directory);
    expect(made.statusCode, HttpStatus.created);
    created = true;
    expect(await b.list(), isEmpty);
    final authType = mode == 'basic' ? AuthType.BasicAuth : AuthType.DigestAuth;
    expect(a.client.auth.type, authType);
    expect(b.client.auth.type, authType);

    final source = File('${local.path}/source.picadata');
    final bytes = List<int>.generate(65537, (i) => (i * 37 + 19) % 256);
    await source.writeAsBytes(bytes);
    final revision = SyncRevision(
        id: const Uuid().v4(),
        device: 'tls-fixture',
        parents: const [],
        sha256: sha256.convert(bytes).toString());
    await a.upload(source.path, revision.archiveName);
    final copy = File('${local.path}/copy.picadata');
    await b.download(revision.archiveName, copy.path);
    expect(await copy.readAsBytes(), bytes);
    expect(
        sha256.convert(await copy.readAsBytes()).toString(), revision.sha256);
    await a.writeText(revision.descriptorName, encodeSyncRevision(revision));
    expect(
        SyncRevision.fromJson(
                jsonDecode(await b.readText(revision.descriptorName)),
                revision.id)
            .toJson(),
        revision.toJson());
    final absent = await b.pointer();
    expect(absent.known, isTrue);
    expect(absent.etag, '*');
    final pointerText = jsonEncode({
      'protocol': 2,
      'heads': [revision.id]
    });
    expect(await a.compareAndSetPointer(absent, pointerText), isTrue);
    expect(await b.compareAndSetPointer(absent, '{"stale":true}'), isFalse);
    final before = await b.pointer();
    expect(before.known, isTrue);
    expect(before.etag, isNotNull);
    final updated = jsonEncode({
      'protocol': 2,
      'heads': [revision.id],
      'probe': 'different-length',
    });
    expect(await a.compareAndSetPointer(before, updated), isTrue);
    expect((await b.pointer()).etag, isNot(before.etag));
    expect(await b.compareAndSetPointer(before, pointerText), isFalse);
    expect(await b.readText('sync-head.json'), updated);

    Future<void> rejectsUnknownPointer(WebdavSyncTransport transport) async {
      var requests = 0;
      transport.client.c.interceptors
          .add(InterceptorsWrapper(onRequest: (options, handler) {
        requests++;
        handler.next(options);
      }));
      final unknown = await transport.pointer();
      expect(unknown.known, isFalse);
      expect(unknown.etag, isNull);
      final dispatched = requests;
      expect(dispatched, greaterThan(0));
      await expectLater(transport.compareAndSetPointer(unknown, '{}'),
          throwsA(isA<StateError>()));
      expect(requests, dispatched, reason: 'Unknown pointer must not send PUT');
    }

    final unauthorized = isA<DioException>().having(
        (error) => error.response?.statusCode,
        'HTTP status',
        HttpStatus.unauthorized);
    for (final credentials in [
      [user, 'incorrect-fixture-password'],
      ['', ''],
    ]) {
      final denied = client(server, credentials[0], credentials[1]);
      await expectLater(denied.list(), throwsA(unauthorized));
      await expectLater(
          denied.readText('sync-head.json'), throwsA(unauthorized));
      final destination = File('${local.path}/denied.picadata');
      await expectLater(denied.download(revision.archiveName, destination.path),
          throwsA(unauthorized));
      expect(await destination.exists(), isFalse);
      await expectLater(
          denied.writeText('sync-head.json', '{}'), throwsA(unauthorized));
      await expectLater(
          denied.upload(source.path, 'denied.picadata'), throwsA(unauthorized));
      await rejectsUnknownPointer(denied);
      expect(await b.readText('sync-head.json'), updated);
      expect(await b.list(), isNot(contains('denied.picadata')));
    }

    final handshakeError = isA<DioException>()
        .having((error) => error.response, 'HTTP response', isNull)
        .having(
            (error) => error.error, 'TLS failure', isA<HandshakeException>());
    // Only the successful test clients trust the temporary CA. These cases
    // still use strict chain and hostname checks, never a permissive callback.
    final untrusted = client(server, user, password, trustFixture: false);
    final mismatch =
        client(uri.replace(host: 'localhost').toString(), user, password);
    for (final rejected in [untrusted, mismatch]) {
      await expectLater(rejected.list(), throwsA(handshakeError));
      final destination = File('${local.path}/tls-rejected.picadata');
      await expectLater(
          rejected.download(revision.archiveName, destination.path),
          throwsA(handshakeError));
      expect(await destination.exists(), isFalse);
      await expectLater(
          rejected.writeText('sync-head.json', '{}'), throwsA(handshakeError));
      await rejectsUnknownPointer(rejected);
      expect(await b.readText('sync-head.json'), updated);
    }
    await b.download(revision.archiveName, copy.path);
    expect(
        sha256.convert(await copy.readAsBytes()).toString(), revision.sha256);
    expect(
        await b.list(),
        unorderedEquals([
          revision.archiveName,
          revision.descriptorName,
          'sync-head.json',
        ]));
    evidence = {
      'passed': true,
      'authMode': mode,
      'verifiedBinaryBytes': bytes.length,
      'conditionalWritesChecked': true,
      'wrongPasswordRejected': true,
      'anonymousRejected': true,
      'untrustedCaRejected': true,
      'hostnameMismatchRejected': true,
      'unknownPointerDispatchedWrites': 0,
      'rejectedDownloadsCreatedFiles': false,
      'remoteDataPreserved': true,
      'fullAppRestoreTested': false,
    };
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: _root.isEmpty
          ? 'opt-in disposable authenticated TLS WebDAV backend'
          : false);
}

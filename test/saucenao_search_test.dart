import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/saucenao_search.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/saucenao.dart';

import 'fixtures/saucenao_fixture.dart';

class _Store extends MemorySecretStore {
  bool failRead = false, failWrite = false, partialWrite = false;
  Completer<void>? gate;
  var writes = 0;

  @override
  Future<String?> read(String key) async {
    if (failRead) throw StateError('private-key in backend error');
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    if (gate != null) await gate!.future;
    if (failWrite) {
      if (partialWrite) {
        failWrite = false;
        await super.write(key, value);
      }
      throw StateError('private-key in backend error');
    }
    await super.write(key, value);
  }
}

class _Client extends SauceNaoClient {
  _Client() : super(dio: Dio());
  final requests = <({
    SauceNaoInput input,
    SauceNaoConfig config,
    CancelToken token,
    Completer<List<SauceNaoResult>> reply
  })>[];
  final thumbnails =
      <({Uri uri, CancelToken token, Completer<Uint8List> reply})>[];

  @override
  Future<Uint8List> thumbnail(Uri uri, CancelToken token) {
    final reply = Completer<Uint8List>();
    thumbnails.add((uri: uri, token: token, reply: reply));
    return reply.future;
  }

  @override
  Future<List<SauceNaoResult>> search(
      SauceNaoInput input, SauceNaoConfig config, CancelToken cancelToken,
      {ProgressCallback? onSendProgress}) {
    final reply = Completer<List<SauceNaoResult>>();
    requests
        .add((input: input, config: config, token: cancelToken, reply: reply));
    return reply.future;
  }
}

void main() {
  late _Store store;
  late _Client client;
  late SauceNaoSearchController controller;
  final results = parseSauceNaoHtml(sauceNaoResultsHtml);

  setUp(() {
    store = _Store();
    client = _Client();
    controller = SauceNaoSearchController(
        client: client, settings: SauceNaoSettingsStore(store));
  });
  tearDown(() {
    controller.dispose();
    client.close();
  });

  test('default configuration is optional and database IDs round trip',
      () async {
    await controller.loadSettings();
    expect(controller.settingsReady, isTrue);
    expect(controller.config.apiKey, isEmpty);
    expect(controller.config.databases, isEmpty);
    expect(
        await controller.saveConfig(
            SauceNaoConfig(apiKey: 'test-key', databases: {38, 18})),
        isTrue);
    final encoded = (await store.read(SauceNaoConfig.storageKey))!;
    expect((jsonDecode(encoded) as Map)['databases'], [18, 38]);
    final loaded = await SauceNaoSettingsStore(store).load();
    expect(loaded.config.apiKey, 'test-key');
    expect(loaded.config.databases, {18, 38});
  });

  test('invalid configuration is rejected before writing', () async {
    await controller.loadSettings();
    for (final config in [
      SauceNaoConfig(apiKey: 'has space'),
      SauceNaoConfig(apiKey: 'x' * 257),
      SauceNaoConfig(databases: {999}),
      SauceNaoConfig(databases: {-1})
    ]) {
      expect(await controller.saveConfig(config), isFalse);
    }
    expect(store.writes, 0);
    expect(controller.config.apiKey, isEmpty);
  });

  test('failed save keeps both effective and persisted configuration',
      () async {
    await controller.loadSettings();
    await controller
        .saveConfig(SauceNaoConfig(apiKey: 'old-key', databases: {18}));
    store.failWrite = true;
    expect(
        await controller
            .saveConfig(SauceNaoConfig(apiKey: 'new-key', databases: {38})),
        isFalse);
    expect(controller.config.apiKey, 'old-key');
    expect(controller.config.databases, {18});
    expect(
        SauceNaoConfig.decode((await store.read(SauceNaoConfig.storageKey))!)
            .apiKey,
        'old-key');
    expect(controller.settingsError?.failure, SauceNaoFailure.settings);
  });

  test('backend write-then-error restores the previous secure value', () async {
    await controller.loadSettings();
    await controller.saveConfig(SauceNaoConfig(apiKey: 'old-key'));
    store.failWrite = store.partialWrite = true;
    expect(await controller.saveConfig(SauceNaoConfig(apiKey: 'new-key')),
        isFalse);
    expect(controller.config.apiKey, 'old-key');
    expect(
        SauceNaoConfig.decode((await store.read(SauceNaoConfig.storageKey))!)
            .apiKey,
        'old-key');
  });

  test('backend write-then-error with no previous value removes our write',
      () async {
    await controller.loadSettings();
    store.failWrite = store.partialWrite = true;
    expect(await controller.saveConfig(SauceNaoConfig(apiKey: 'new-key')),
        isFalse);
    expect(await store.read(SauceNaoConfig.storageKey), isNull);
    expect(controller.config.apiKey, isEmpty);
  });

  test('corrupt configuration is repairable only by explicit save', () async {
    await store.write(SauceNaoConfig.storageKey, '{broken');
    await controller.loadSettings();
    expect(controller.settingsReady, isFalse);
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    await controller.search();
    expect(client.requests, isEmpty);
    expect(
        await controller.saveConfig(SauceNaoConfig(databases: {38})), isTrue);
    expect(controller.settingsReady, isTrue);
    expect(controller.config.databases, {38});
  });

  test('unreadable secure backend stays unavailable and can be retried',
      () async {
    store.failRead = true;
    await controller.loadSettings();
    expect(controller.settingsError?.failure, SauceNaoFailure.settings);
    expect(controller.settingsReady, isFalse);
    expect(await controller.saveConfig(SauceNaoConfig(apiKey: 'test-key')),
        isFalse);
    expect(store.writes, 0);
    store.failRead = false;
    await controller.loadSettings();
    expect(controller.settingsReady, isTrue);
    expect(controller.settingsError, isNull);
  });

  test('concurrent editors reject stale snapshots without losing new values',
      () async {
    final service = SauceNaoSettingsStore(store);
    final first = await service.load(), second = await service.load();
    await service.save(first, SauceNaoConfig(apiKey: 'first-key'),
        isCurrent: () => true);
    await expectLater(
        service.save(second, SauceNaoConfig(apiKey: 'second-key'),
            isCurrent: () => true),
        throwsA(isA<SauceNaoError>()
            .having((e) => e.failure, 'failure', SauceNaoFailure.settings)));
    expect((await service.load()).config.apiKey, 'first-key');
  });

  test('an invalidated queued save does not write', () async {
    final service = SauceNaoSettingsStore(store);
    final snapshot = await service.load();
    store.gate = Completer<void>();
    final first = service.save(snapshot, SauceNaoConfig(apiKey: 'first-key'),
        isCurrent: () => true);
    var current = true;
    final second = service.save(snapshot, SauceNaoConfig(apiKey: 'second-key'),
        isCurrent: () => current);
    final cancelled = expectLater(
        second,
        throwsA(isA<SauceNaoError>()
            .having((e) => e.failure, 'failure', SauceNaoFailure.cancelled)));
    current = false;
    store.gate!.complete();
    await first;
    await cancelled;
    expect(store.writes, 1);
    expect((await service.load()).config.apiKey, 'first-key');
  });

  test('repeated search does not launch duplicate in-flight requests',
      () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final first = controller.search();
    await controller.search();
    expect(client.requests, hasLength(1));
    client.requests.single.reply.complete(results);
    await first;
    expect(controller.phase, SauceNaoSearchPhase.results);
    expect(controller.results, hasLength(3));
  });

  test('input replacement and stop discard late responses', () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final first = controller.search();
    controller.setInput(SauceNaoUrl.parse('https://example.com/b'));
    final second = controller.search();
    expect(client.requests.first.token.isCancelled, isTrue);
    client.requests.last.reply.complete([]);
    await second;
    client.requests.first.reply.complete(results);
    await first;
    expect(controller.phase, SauceNaoSearchPhase.results);
    expect(controller.results, isEmpty);
    final third = controller.search();
    controller.cancel(stopped: true);
    client.requests.last.reply.complete(results);
    await third;
    expect(controller.phase, SauceNaoSearchPhase.stopped);
    expect(controller.results, isEmpty);
  });

  test('configuration is snapshotted and successful edit invalidates old query',
      () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final first = controller.search();
    await controller
        .saveConfig(SauceNaoConfig(apiKey: 'new-key', databases: {38}));
    expect(client.requests.single.config.apiKey, isEmpty);
    expect(client.requests.single.token.isCancelled, isTrue);
    client.requests.single.reply.complete(results);
    await first;
    expect(controller.phase, SauceNaoSearchPhase.idle);
    expect(controller.config.apiKey, 'new-key');
  });

  test('errors are typed and explicitly retryable without credential logging',
      () async {
    LogManager.clear();
    await controller.loadSettings();
    await controller.saveConfig(SauceNaoConfig(apiKey: 'private-key'));
    controller.setInput(SauceNaoUrl.parse('https://example.com/private-image'));
    final first = controller.search();
    client.requests.single.reply
        .completeError(StateError('private-key private-image'));
    await first;
    expect(controller.error?.failure, SauceNaoFailure.network);
    expect(LogManager.logs.map((e) => e.content).join(),
        isNot(contains('private-key')));
    expect(LogManager.logs.map((e) => e.content).join(),
        isNot(contains('private-image')));
    final second = controller.search();
    client.requests.last.reply.complete(results);
    await second;
    expect(client.requests, hasLength(2));
    expect(controller.results, hasLength(3));
  });

  test('dispose cancels the query and never emits a late notification',
      () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final query = controller.search();
    var notifications = 0;
    controller.addListener(() => notifications++);
    controller.dispose();
    final count = notifications;
    client.requests.single.reply.complete(results);
    await query;
    expect(client.requests.single.token.isCancelled, isTrue);
    expect(notifications, count);
    controller = SauceNaoSearchController(
        client: client, settings: SauceNaoSettingsStore(store));
  });

  test('thumbnail cache shares work and a failed image can be retried',
      () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final query = controller.search();
    client.requests.single.reply.complete(results);
    await query;
    final uri = results.first.thumbnail!;
    final first = controller.thumbnail(uri);
    expect(identical(controller.thumbnail(uri), first), isTrue);
    await Future<void>.delayed(Duration.zero);
    client.thumbnails.single.reply.completeError(StateError('private image'));
    expect(await first, isNull);
    expect(controller.results, hasLength(3));
    final second = controller.thumbnail(uri, retry: true);
    await Future<void>.delayed(Duration.zero);
    client.thumbnails.last.reply.complete(Uint8List.fromList([1, 2]));
    expect(await second, [1, 2]);
    expect(client.thumbnails, hasLength(2));
  });

  test('thumbnail lanes are bounded and cancellation skips queued work',
      () async {
    final items = List.generate(
        5,
        (i) => SauceNaoResult(
            title: '$i',
            details: '',
            thumbnail: Uri.parse('https://example.com/$i'),
            links: []));
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final query = controller.search();
    client.requests.single.reply.complete(items);
    await query;
    final pending = [
      for (final item in items) controller.thumbnail(item.thumbnail!)
    ];
    await Future<void>.delayed(Duration.zero);
    expect(client.thumbnails, hasLength(2));
    controller.cancel(stopped: true);
    for (final request in client.thumbnails) {
      expect(request.token.isCancelled, isTrue);
      request.reply.complete(Uint8List(1));
    }
    expect(await Future.wait(pending), everyElement(isNull));
    expect(client.thumbnails, hasLength(2));
    expect(controller.results, isEmpty);
  });

  test('thumbnails are only fetched for the current result set', () async {
    expect(
        await controller.thumbnail(Uri.parse('https://example.com/a')), isNull);
    expect(client.thumbnails, isEmpty);
  });

  test('reload of changed secure settings cancels the old query', () async {
    await controller.loadSettings();
    controller.setInput(SauceNaoUrl.parse('https://example.com/a'));
    final query = controller.search();
    await store.write(
        SauceNaoConfig.storageKey, SauceNaoConfig(databases: {5}).encode());
    await controller.loadSettings();
    expect(client.requests.single.token.isCancelled, isTrue);
    client.requests.single.reply.complete(results);
    await query;
    expect(controller.phase, SauceNaoSearchPhase.idle);
    expect(controller.results, isEmpty);
    expect(controller.config.databases, {5});
  });
}

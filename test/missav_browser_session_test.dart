import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';

void main() {
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late ComicSource source;
  late MissAvBrowserSessions sessions;
  late MissAvNetwork network;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
    sessions = MissAvBrowserSessions();
    network = MissAvNetwork.forTesting(
        source: source,
        browserSessions: sessions,
        dioFactory: (_) => throw StateError('HTTP fallback must not run'));
  });

  tearDown(() {
    appdata = previousData;
    ComicSource.sources = previousSources;
  });

  void attach(
      Future<MissAvBrowserResponse> Function(MissAvBrowserRequest) fetch,
      {Object? owner,
      bool Function()? current}) {
    sessions.attach(MissAvBrowserConnection(
        owner: owner ?? Object(),
        source: source,
        isCurrent: current ?? () => true,
        fetch: fetch));
  }

  test('detail and category reuse the verified browser on their first request',
      () async {
    final paths = <String>[];
    attach((request) async {
      paths.add(Uri.parse(request.url).path);
      return MissAvBrowserResponse(url: request.url, status: 200, body: '''
        <meta property="og:title" content="Fixture detail">
        <div x-data="{ url: '/api/items/item-123/view' }"></div>''');
    });
    final detail = await network.getDetail('ssis-001');
    final category = await network.getDocument('/cn/genres/VR');
    expect(detail.error, isFalse);
    expect(detail.data.brief.title, 'Fixture detail');
    expect(category.error, isFalse);
    expect(paths, ['/cn/ssis-001', '/cn/genres/VR']);
  });

  test('explicit add sends one POST with no detail or state queries', () async {
    final requests = <MissAvBrowserRequest>[];
    attach((request) async {
      requests.add(request);
      return MissAvBrowserResponse(url: request.url, status: 201, body: '');
    });
    final result = await network.addFavoriteFromDetail(
        itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
    expect(result.error, isFalse);
    expect(requests, hasLength(1));
    expect(requests.single.method, 'POST');
    expect(requests.single.url, 'https://missav.ai/api/items/item-123/save');
    expect(requests.single.headers['Referer'], 'https://missav.ai/cn/ssis-001');
  });

  for (final status in [401, 419, 502]) {
    test('HTTP $status does not produce a verification prompt or replay',
        () async {
      var requests = 0;
      attach((request) async {
        requests++;
        return MissAvBrowserResponse(
            url: request.url,
            status: status,
            body: '<title>missav.ai | 502: Bad gateway</title>');
      });
      final result = await network.addFavoriteFromDetail(
          itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
      expect(result.errorMessage, status == 502 ? 'HTTP 502' : 'Login expired');
      expect(requests, 1);
    });
  }

  test('genuine browser challenges are preserved without retrying writes',
      () async {
    var requests = 0;
    attach((request) async {
      requests++;
      return MissAvBrowserResponse(
          url: request.url,
          status: 403,
          body: '<title>Just a moment...</title>',
          challenge: true);
    });
    final result = await network.addFavoriteFromDetail(
        itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
    expect(result.errorMessage, startsWith('CloudflareException:'));
    expect(requests, 1);
  });

  test('a failed browser write is never sent through a second transport',
      () async {
    var requests = 0;
    attach((request) async {
      requests++;
      throw TimeoutException('Response was lost');
    });
    final result = await network.addFavoriteFromDetail(
        itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
    expect(result.error, isTrue);
    expect(requests, 1);
  });

  test('cancellation and source changes discard pending browser results',
      () async {
    final response = Completer<MissAvBrowserResponse>();
    final started = Completer<void>();
    late CancelToken cancellation;
    attach((request) {
      cancellation = request.cancelToken;
      started.complete();
      return response.future;
    });
    final pending = network.getDocument('/cn/genres/VR');
    await started.future;
    source.invalidateRequests();
    expect(cancellation.isCancelled, isTrue);
    response.complete(const MissAvBrowserResponse(
        url: 'https://missav.ai/cn/genres/VR', status: 200, body: 'stale'));
    expect((await pending).error, isTrue);
  });

  test('registry prunes destroyed browsers and detach preserves other owners',
      () {
    final owner = Object();
    var current = true;
    attach((_) => throw StateError('not requested'),
        owner: owner, current: () => current);
    final first = sessions.forSource(source);
    attach((_) => throw StateError('not requested'));
    final latest = sessions.forSource(source);
    expect(latest, isNot(same(first)));
    sessions.detach(latest!.owner);
    expect(sessions.forSource(source), same(first));
    current = false;
    expect(sessions.forSource(source), isNull);
  });

  test('favorite reads merge, and cancelling one reader preserves the other',
      () async {
    final response = Completer<MissAvBrowserResponse>();
    var requests = 0;
    late CancelToken upstream;
    attach((request) {
      requests++;
      upstream = request.cancelToken;
      return response.future;
    });
    final firstToken = CancelToken(), secondToken = CancelToken();
    final first = network.getList('/cn/saved', 1, cancelToken: firstToken);
    final second = network.getList('/cn/saved', 1, cancelToken: secondToken);
    expect(requests, 1);
    firstToken.cancel();
    expect((await first).error, isTrue);
    expect(upstream.isCancelled, isFalse);
    response.complete(const MissAvBrowserResponse(
        url: 'https://missav.ai/cn/saved?page=1',
        status: 200,
        body:
            '<main><a href="/cn/ssis-001"><img src="https://cdn.test/cover.jpg"><h2>Saved item</h2></a></main>'));
    expect((await second).data.single.id, 'ssis-001');
  });

  test('cancelling the final favorite reader cancels its shared upstream',
      () async {
    final response = Completer<MissAvBrowserResponse>();
    late CancelToken upstream;
    attach((request) {
      upstream = request.cancelToken;
      return response.future;
    });
    final token = CancelToken();
    final result = network.getList('/cn/saved', 1, cancelToken: token);
    token.cancel();
    expect((await result).error, isTrue);
    expect(upstream.isCancelled, isTrue);
    response.complete(const MissAvBrowserResponse(
        url: 'https://missav.ai/cn/saved?page=1', status: 200, body: ''));
  });
}

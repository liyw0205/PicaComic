import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/browser_session.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/source_network_policy.dart';

void main() {
  late Appdata previousData;
  late List<ComicSource> previousSources;
  late ComicSource source;
  late MissAvBrowserSessions sessions;
  late MissAvNetwork network;
  late DateTime now;
  late int verificationRevision;

  setUp(() {
    previousData = appdata;
    previousSources = ComicSource.sources;
    appdata = Appdata();
    appdata.appSettings.setComicSourceEnabled(missavKey, true);
    source =
        ComicSource.named(name: 'MissAV', key: missavKey, filePath: 'built-in');
    ComicSource.sources = [source];
    now = DateTime(2026, 12, 12);
    verificationRevision = 0;
    sessions = MissAvBrowserSessions(
        policy: SourceNetworkPolicy(now: () => now),
        now: () => now,
        verificationRevision: (_) => verificationRevision);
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

  test('repeated add treats an already-saved conflict as success', () async {
    attach((request) async => MissAvBrowserResponse(
        url: request.url, status: 409, body: ''));
    final result = await network.addFavoriteFromDetail(
        itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
    expect(result.error, isFalse);
    expect(result.data, isTrue);
  });

  test('repeated remove treats an already-gone response as success', () async {
    attach((request) async => MissAvBrowserResponse(
        url: request.url, status: 404, body: ''));
    final result = await network.removeFavoriteFromDetail(
        itemId: 'item-123', referer: 'https://missav.ai/cn/ssis-001');
    expect(result.error, isFalse);
  });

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

  test('forDetailVideo ignores list connections and other video detail pages',
      () {
    final detailConn = MissAvBrowserConnection(
        owner: Object(),
        source: source,
        isCurrent: () => true,
        detailVideoId: 'ssis-002',
        fetch: (_) async =>
            const MissAvBrowserResponse(url: '', status: 200, body: ''),
        readRecommendations: (id, more) async => null);
    sessions.attach(MissAvBrowserConnection(
        owner: Object(),
        source: source,
        isCurrent: () => true,
        fetch: (_) async => const MissAvBrowserResponse(
            url: 'https://missav.ai/cn/saved', status: 200, body: '')));
    sessions.attach(detailConn);
    expect(sessions.forDetailVideo(source, 'ssis-002'), same(detailConn));
    expect(sessions.forDetailVideo(source, 'ssis-001'), isNull);
    // Even after a list browser attaches later, detail lookup stays on detail.
    sessions.attach(MissAvBrowserConnection(
        owner: Object(),
        source: source,
        isCurrent: () => true,
        fetch: (_) async => const MissAvBrowserResponse(
            url: 'https://missav.ai/cn', status: 200, body: '')));
    expect(sessions.forDetailVideo(source, 'ssis-002'), same(detailConn));
  });

  test('favorite reads merge, and cancelling one reader preserves the other',
      () async {
    final response = Completer<MissAvBrowserResponse>();
    final started = Completer<void>();
    var requests = 0;
    late CancelToken upstream;
    attach((request) {
      requests++;
      upstream = request.cancelToken;
      started.complete();
      return response.future;
    });
    final firstToken = CancelToken(), secondToken = CancelToken();
    final first = network.getList('/cn/saved', 1, cancelToken: firstToken);
    final second = network.getList('/cn/saved', 1, cancelToken: secondToken);
    await started.future;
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
    final started = Completer<void>();
    late CancelToken upstream;
    attach((request) {
      upstream = request.cancelToken;
      started.complete();
      return response.future;
    });
    final token = CancelToken();
    final result = network.getList('/cn/saved', 1, cancelToken: token);
    await started.future;
    token.cancel();
    expect((await result).error, isTrue);
    expect(upstream.isCancelled, isTrue);
    response.complete(const MissAvBrowserResponse(
        url: 'https://missav.ai/cn/saved?page=1', status: 200, body: ''));
  });

  test('429 cooldown survives browser replacement and honors Retry-After',
      () async {
    var requests = 0;
    final owner = Object();
    attach((request) async {
      requests++;
      return MissAvBrowserResponse(
          url: request.url, status: 429, body: '', retryAfter: '120');
    }, owner: owner);
    expect((await network.getDocument('/cn/new')).errorMessage,
        startsWith('HTTP 429'));
    sessions.detach(owner);
    // No browser is mounted: cooldown must still prevent an HTTP fallback.
    expect((await network.renewedSession().getDocument('/cn/genres')).error,
        isTrue);
    attach((request) async {
      requests++;
      return MissAvBrowserResponse(
          url: request.url, status: 200, body: 'ready');
    });
    now = now.add(const Duration(seconds: 119));
    expect((await network.getDocument('/cn/actresses')).error, isTrue);
    expect(requests, 1);
    now = now.add(const Duration(seconds: 2));
    expect((await network.getDocument('/cn/actresses')).data.data, 'ready');
    expect(requests, 2);
  });

  test('HTTP date cooldown is isolated by account epoch and source', () async {
    attach((request) async => MissAvBrowserResponse(
        url: request.url,
        status: 429,
        body: '',
        retryAfter: 'Sat, 12 Dec 2026 00:02:00 GMT'));
    await network.getDocument('/cn/new');
    expect(sessions.blockedResponse(source, 'https://missav.ai/cn/saved'),
        isNotNull);
    final other =
        ComicSource.named(name: 'Other', key: missavKey, filePath: 'other');
    expect(
        sessions.blockedResponse(other, 'https://missav.ai/cn/saved'), isNull);
    source.invalidateRequests();
    expect(
        sessions.blockedResponse(source, 'https://missav.ai/cn/saved'), isNull);
  });

  test('challenge pauses subsequent reads until verification, not rate limits',
      () async {
    var requests = 0;
    attach((request) async {
      requests++;
      return MissAvBrowserResponse(
          url: request.url, status: 403, body: '', challenge: true);
    });
    await network.getDocument('/cn/new');
    expect((await network.getDocument('/cn/saved')).error, isTrue);
    expect(requests, 1);
    verificationRevision++;
    expect(
        sessions.blockedResponse(source, 'https://missav.ai/cn/saved'), isNull);
    attach((request) async => MissAvBrowserResponse(
        url: request.url, status: 429, body: '', retryAfter: '60'));
    await network.getDocument('/cn/new');
    sessions.clearChallenge(source);
    expect(
        sessions.blockedResponse(source, 'https://missav.ai/cn/saved')!.status,
        429);
  });
}

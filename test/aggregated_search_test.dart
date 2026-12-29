import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/built_in/ehentai.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/aggregated_search.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/eh_main_network.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/res.dart';

BaseComic comic(String id) => CustomComic(id, '', '', id, [], '', 'fixture');

AggregatedSearchQuery query(String key, SearchFunction loader,
        {String keyword = 'test'}) =>
    AggregatedSearchQuery(
        sourceKey: key, sourceName: key, keyword: keyword, loadPage: loader);

List<BaseComic> flatComics(AggregatedSearchController c) =>
    [for (final s in c.sources) ...s.comics];

Future<void> tick() => Future<void>.delayed(Duration.zero);

Future<void> settle(AggregatedSearchController controller) async {
  for (var i = 0; i < 100 && controller.busy; i++) {
    await tick();
  }
  expect(controller.busy, isFalse);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('verification retries only the current challenged source once',
      () async {
    final center = CloudflareChallengeCenter.instance;
    const challenge = CloudflareException('https://fixture.test/search');
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    var calls = 0;
    var healthy = 0;
    controller.search([
      query('blocked', (_, page, __) async {
        if (++calls == 1) {
          center.enqueue(challenge);
          return Res.error(challenge.toString());
        }
        return Res([comic('page-$page')]);
      }),
      query('healthy', (_, __, ___) async => Res([comic('${++healthy}')])),
    ]);
    await settle(controller);
    expect(controller.sources.first.error, isNotNull);
    center.complete(challenge.urlOrigin);
    await settle(controller);
    center.complete(challenge.urlOrigin);
    expect(calls, 2);
    expect(healthy, 1);
    expect(controller.sources.first.error, isNull);
    expect(controller.sources.first.comics.single.id, 'page-1');
  });

  test(
      'fast results arrive independently of slower sources with per-source identity',
      () async {
    final slow = Completer<Res<List<BaseComic>>>();
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query('slow', (_, __, ___) => slow.future),
      query('fast',
          (_, __, ___) async => Res([comic('same'), comic('b')], subData: 1)),
    ]);
    await tick();
    expect(controller.sources[0].comics, isEmpty);
    expect(controller.sources[1].comics.map((c) => c.id), ['same', 'b']);
    slow.complete(Res([comic('same'), comic('same'), comic('a')], subData: 1));
    await settle(controller);
    expect(controller.sources[0].comics.map((c) => c.id), ['same', 'a']);
    expect(controller.sources[1].comics.map((c) => c.id), ['same', 'b']);
    expect(
        () => controller.sources.first.comics.clear(), throwsUnsupportedError);
  });

  test(
      'stop retains active results and resume starts only queued work within the limit',
      () async {
    final gates = List.generate(5, (_) => Completer<Res<List<BaseComic>>>());
    var active = 0;
    var peak = 0;
    final calls = <int>[];
    final controller = AggregatedSearchController(maxConcurrentRequests: 2);
    addTearDown(controller.dispose);
    controller.search([
      for (var i = 0; i < gates.length; i++)
        query('$i', (_, __, ___) {
          calls.add(i);
          active++;
          if (active > peak) peak = active;
          return gates[i].future.whenComplete(() => active--);
        }),
    ]);
    expect(calls, [0, 1]);
    controller.stop();
    gates[0].complete(Res([comic('0')], subData: 1));
    gates[1].complete(Res([comic('1')], subData: 1));
    await tick();
    expect(calls, [0, 1]);
    expect(flatComics(controller).length, 2);
    await controller.loadMore('2');
    expect(calls, [0, 1]);
    controller.resume();
    expect(calls, [0, 1, 2, 3]);
    gates[2].complete(Res([comic('2')], subData: 1));
    await tick();
    expect(calls, [0, 1, 2, 3, 4]);
    gates[3].complete(Res([comic('3')], subData: 1));
    gates[4].complete(Res([comic('4')], subData: 1));
    await settle(controller);
    expect(peak, 2);
    expect(flatComics(controller).length, 5);
  });

  test(
      'changing queries ignores late data and retains the physical request limit',
      () async {
    final old = Completer<Res<List<BaseComic>>>();
    final calls = <String>[];
    final controller = AggregatedSearchController(maxConcurrentRequests: 1);
    addTearDown(controller.dispose);
    controller.search([
      query('a', (word, _, __) {
        calls.add(word);
        return old.future;
      }, keyword: 'old'),
      query('discarded', (_, __, ___) async {
        fail('Old queue must be cancelled');
      }),
    ]);
    controller.search([
      query('a', (word, _, __) async {
        calls.add(word);
        return Res([comic(word)], subData: 1);
      }, keyword: 'new'),
    ]);
    expect(calls, ['old']);
    expect(controller.sources.single.queued, isTrue);
    old.complete(Res([comic('stale')], subData: 9));
    await settle(controller);
    expect(calls, ['old', 'new']);
    expect(flatComics(controller).single.id, 'new');
  });

  test(
      'each source paginates independently and retry repeats only its failed page',
      () async {
    final calls = <int>[];
    var failed = false;
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query('a', (_, page, __) async {
        calls.add(page);
        if (page == 2 && !failed) {
          failed = true;
          return const Res.error('fixture failure');
        }
        return Res([comic('$page'), if (page > 1) comic('1')], subData: 3);
      }),
      query('b', (_, page, __) async => Res([comic('b')], subData: 1)),
    ]);
    await settle(controller);
    final a = controller.sources.first;
    await controller.loadMore('a');
    expect(a.page, 1);
    expect(a.error, 'fixture failure');
    expect(flatComics(controller).length, 2);
    await controller.loadMore('a');
    await controller.loadMore('b');
    expect(calls, [1, 2]);
    await controller.retry('a');
    await controller.loadMore('a');
    await controller.loadMore('a');
    expect(calls, [1, 2, 2, 3]);
    expect(a.comics.map((item) => item.id), ['1', '2', '3']);
    expect(a.error, isNull);
    expect(a.hasMore, isFalse);
  });

  test('synchronous throws and timeouts are isolated and explicitly retryable',
      () async {
    var first = true;
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query('timeout', (_, __, ___) => throw TimeoutException('fixture')),
      query('throw', (_, __, ___) {
        if (first) {
          first = false;
          throw StateError('fixture');
        }
        return Future.value(Res([comic('recovered')], subData: 1));
      }),
      query('ok', (_, __, ___) async => Res([comic('ok')], subData: 1)),
    ]);
    await settle(controller);
    expect(controller.sources.first.error, '请求超时');
    expect(flatComics(controller).single.id, 'ok');
    await controller.retry('throw');
    expect(flatComics(controller).map((item) => item.id), ['recovered', 'ok']);
  });

  test('empty known pages preserve the source pagination contract', () async {
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query(
          'a',
          (_, page, __) async =>
              Res(page < 3 ? [] : [comic('third')], subData: 3)),
    ]);
    await settle(controller);
    expect(controller.sources.single.canAutoLoad, isTrue);
    await controller.loadMore('a');
    await controller.loadMore('a');
    expect(controller.sources.single.page, 3);
    expect(controller.sources.single.hasMore, isFalse);
    expect(flatComics(controller).single.id, 'third');
  });

  test(
      'repeated unknown empty pages pause automatic scans without disabling manual paging',
      () async {
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query('a', (_, page, __) async => Res(page <= 4 ? [] : [comic('fifth')])),
    ]);
    await settle(controller);
    for (var i = 0; i < 3; i++) {
      await controller.loadMore('a');
    }
    expect(controller.sources.single.canAutoLoad, isFalse);
    expect(controller.sources.single.hasMore, isTrue);
    await controller.loadMore('a');
    expect(flatComics(controller).single.id, 'fifth');
    expect(controller.sources.single.canAutoLoad, isTrue);
  });

  test(
      'duplicate page requests coalesce and disposal drains only pending handles',
      () async {
    final gate = Completer<Res<List<BaseComic>>>();
    var calls = 0;
    final controller = AggregatedSearchController(maxConcurrentRequests: 1);
    controller.search([
      query('a', (_, __, ___) {
        calls++;
        return gate.future;
      }),
      query('b', (_, __, ___) async {
        fail('Disposed queue must not run');
      }),
    ]);
    final a = controller.loadMore('a');
    expect(identical(a, controller.loadMore('a')), isTrue);
    final b = controller.loadMore('b');
    var notifications = 0;
    controller.addListener(() => notifications++);
    controller.dispose();
    await b;
    gate.complete(Res([comic('late')]));
    await a;
    expect(calls, 1);
    expect(notifications, 0);
  });

  test('invalid duplicate-source replacement leaves the current search intact',
      () async {
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    final q =
        query('a', (_, __, ___) async => Res([comic('kept')], subData: 1));
    controller.search([q]);
    await settle(controller);
    expect(() => controller.search([q, q]), throwsArgumentError);
    expect(flatComics(controller).single.id, 'kept');
  });

  test(
      'source query snapshots preserve defaults, explicit language and private loader state',
      () async {
    final options = ['popular'];
    final calls = <(String, int, List<String>)>[];
    var sessions = 0;
    ComicSource source(String key, bool language) => ComicSource.named(
          key: key,
          name: key,
          filePath: 'fixture',
          searchPageData: SearchPageData.named(
            loadPage: (_, __, ___) async {
              fail('Session factory must be used');
            },
            createSession: (index) {
              sessions++;
              return (word, page, values) async {
                calls.add((word, index, List.of(values)));
                values.clear();
                return const Res([], subData: 1);
              };
            },
            enableLanguageFilter: language,
            searchOptions: [
              SearchOptions(
                  LinkedHashMap.of({'recent': 'Recent', 'popular': 'Popular'}),
                  'Sort')
            ],
          ),
        );
    final request = AggregatedSearchQuery.forSource(source('ehentai', true),
        keyword: 'artist:test', languageIndex: 2, options: options);
    options[0] = 'recent';
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      request,
      AggregatedSearchQuery.forSource(source('plain', false),
          keyword: 'test', languageIndex: 2),
      AggregatedSearchQuery.forSource(source('nhentai', true),
          keyword: '123', languageIndex: 2),
    ]);
    await settle(controller);
    expect(sessions, 3);
    expect(calls.map((call) => [call.$1, call.$2, call.$3]), [
      [
        'artist:test language:english',
        2,
        ['popular']
      ],
      [
        'test',
        2,
        ['recent']
      ],
      [
        '123',
        2,
        ['recent']
      ],
    ]);
    expect(request.options, ['popular']);
    expect(
        AggregatedSearchQuery.forSource(source('explicit', true),
                keyword: 'test language:japanese', languageIndex: 1)
            .keyword,
        'test language:japanese');
    expect(
        () => AggregatedSearchQuery.forSource(
            ComicSource.named(
                key: 'custom',
                name: 'custom',
                filePath: 'fixture',
                searchPageData: SearchPageData.named(
                    customResultsBuilder: (_, __, ___) =>
                        throw UnimplementedError())),
            keyword: 'test'),
        throwsArgumentError);
  });

  test(
      'CF complete retries failed source even after stop() and with www origin',
      () async {
    final center = CloudflareChallengeCenter.instance;
    const challenge = CloudflareException('https://hanime1.me/search?query=a');
    center.complete(challenge.urlOrigin);
    final controller = AggregatedSearchController(challengeCenter: center);
    addTearDown(() {
      center.complete('https://hanime1.me');
      controller.dispose();
    });
    var calls = 0;
    var otherCalls = 0;
    controller.search([
      query('hanime', (_, __, ___) async {
        calls++;
        if (calls == 1) return Res.error(challenge.toString());
        return Res([comic('ok')], subData: 1);
      }),
      query('other', (_, __, ___) async {
        otherCalls++;
        return Res([comic('other')], subData: 1);
      }),
    ]);
    await settle(controller);
    expect(calls, 1);
    controller.stop();
    // Simulate verification callback reporting www host instead of bare host.
    center.complete('https://www.hanime1.me/');
    await settle(controller);
    expect(calls, 2);
    expect(otherCalls, 1);
    expect(controller.sources.first.error, isNull);
    expect(controller.sources.first.comics.single.id, 'ok');
  });

  test('non-CF error summaries are preserved instead of generic text',
      () async {
    final controller = AggregatedSearchController();
    addTearDown(controller.dispose);
    controller.search([
      query('login',
          (_, __, ___) => throw StateError('Login expired: bad cookie')),
      query('api', (_, __, ___) async => const Res.error('请先登录后再搜索')),
    ]);
    await settle(controller);
    expect(controller.sources[0].error, contains('Login expired: bad cookie'));
    expect(controller.sources[1].error, '请先登录后再搜索');
  });

  group('built-in EH pagination sessions', () {
    late Directory directory;
    late SingleInstanceCookieJar? oldJar;
    late EhNetwork? oldNetwork;
    late Object? oldAccount;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('aggregated-eh-');
      oldJar = SingleInstanceCookieJar.instance;
      oldNetwork = EhNetwork.cache;
      oldAccount = ehentai.data['account'];
      ehentai.data['account'] = null;
      SingleInstanceCookieJar.instance = null;
      SingleInstanceCookieJar('${directory.path}/cookies.db');
    });
    tearDown(() async {
      EhNetwork.cache = oldNetwork;
      ehentai.data['account'] = oldAccount;
      SingleInstanceCookieJar.instance?.dispose();
      SingleInstanceCookieJar.instance = oldJar;
      await directory.delete(recursive: true);
    });

    test(
        'same keyword with different filters survives another search and retains the language snapshot',
        () async {
      final network = _FixtureEhNetwork();
      EhNetwork.cache = network;
      final a = AggregatedSearchController();
      final b = AggregatedSearchController();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      a.search([
        AggregatedSearchQuery.forSource(ehentai,
            keyword: 'same', options: ['1'], languageIndex: 0)
      ]);
      b.search([
        AggregatedSearchQuery.forSource(ehentai,
            keyword: 'same', options: ['2'], languageIndex: 2)
      ]);
      await settle(a);
      await settle(b);
      await ehentai.searchPageData!.loadPage!('same', 1, ['9']);
      await a.loadMore('ehentai');
      await b.loadMore('ehentai');
      expect(a.sources.single.comics.map((item) => item.title), ['1-1', '1-2']);
      expect(b.sources.single.comics.map((item) => item.title), ['2-1', '2-2']);
      expect(network.firstPages, [(1, 0), (2, 2), (9, null)]);
      expect(network.nextPages, ['fixture/1', 'fixture/2']);
      expect(a.sources.single.hasMore, isFalse);
      expect(b.sources.single.hasMore, isFalse);
    });
  });
}

class _FixtureEhNetwork extends EhNetwork {
  _FixtureEhNetwork() : super.create();
  final firstPages = <(int?, int?)>[];
  final nextPages = <String>[];

  Galleries page(String title, {String? next}) => Galleries()
    ..galleries = [EhGalleryBrief(title, '', '', '', '', 0, title, [])]
    ..next = next;

  @override
  Future<Res<Galleries>> search(String keyword,
      {int? fCats,
      int? startPages,
      int? endPages,
      int? minStars,
      int? expunged,
      int? languageIndex}) async {
    firstPages.add((fCats, languageIndex));
    return Res(page('$fCats-1', next: 'fixture/$fCats'));
  }

  @override
  Future<Res<Galleries>> getGalleries(String url,
      {bool leaderboard = false, bool favoritePage = false}) async {
    nextPages.add(url);
    return Res(page('${url.split('/').last}-2'));
  }
}

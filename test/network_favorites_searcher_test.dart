import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/network_favorites_searcher.dart';

CustomComic _comic(
  String id,
  String title, {
  String subTitle = '',
  List<String> tags = const [],
  String description = '',
  String sourceKey = 'fake_source',
}) =>
    CustomComic(
      title,
      subTitle,
      'https://example.com/$id.png',
      id,
      tags,
      description,
      sourceKey,
    );

void main() {
  group('NetworkFavoritesSearcher matching', () {
    test('matches across title, subTitle, tags, and description', () {
      final comic = _comic(
        '1',
        'Starlight Odyssey',
        subTitle: 'Author Alice',
        tags: const ['Fantasy', 'Adventure'],
        description: 'A journey through ancient ruins',
      );

      expect(NetworkFavoritesSearcher.matches(comic, 'starlight'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'alice'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'fantasy'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'ancient'), isTrue);

      // Multiple words spanning different fields must all match.
      expect(
        NetworkFavoritesSearcher.matches(
            comic, '  odyssey   ALICE  adventure  ruins '),
        isTrue,
      );
      expect(
        NetworkFavoritesSearcher.matches(comic, 'odyssey missing'),
        isFalse,
      );

      // A single word must match inside one tag, not across separate tags.
      expect(
        NetworkFavoritesSearcher.matches(comic, 'fantasy,adventure'),
        isFalse,
      );
    });

    test('is case-insensitive including non-ASCII characters', () {
      final comic = _comic(
        '2',
        'ÉCOLE de Magie',
        subTitle: 'Ωmega Studio',
        tags: const ['Über'],
        description: 'Café stories',
      );

      expect(NetworkFavoritesSearcher.matches(comic, 'école'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'ωMEGA'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'über'), isTrue);
      expect(NetworkFavoritesSearcher.matches(comic, 'CAFÉ'), isTrue);
    });

    test('empty or whitespace-only keyword matches nothing', () async {
      final searcher = NetworkFavoritesSearcher(
        loadPage: (_) async => Res([_comic('1', 'Anything')], subData: 1),
        pageDelay: Duration.zero,
      );
      searcher.start();
      await searcher.waitForIdle();

      expect(NetworkFavoritesSearcher.matches(_comic('1', 'Anything'), ''),
          isFalse);
      expect(
          NetworkFavoritesSearcher.matches(_comic('1', 'Anything'), ' \t\n '),
          isFalse);
      expect(searcher.filter(''), isEmpty);
      expect(searcher.filter('   \t\n '), isEmpty);
    });
  });

  group('NetworkFavoritesSearcher loading', () {
    test('stops at subData total page count', () async {
      final requested = <int>[];
      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          return Res([_comic('p$page', 'Comic $page')], subData: 3);
        },
      );

      searcher.start();
      await searcher.waitForIdle();

      expect(requested, [1, 2, 3]);
      expect(searcher.isDone, isTrue);
      expect(searcher.reachedPageLimit, isFalse);
      expect(searcher.loadedPages, 3);
      expect(searcher.totalPages, 3);
      expect(searcher.comics.map((c) => c.id), ['p1', 'p2', 'p3']);
    });

    test('stops on an empty page', () async {
      final requested = <int>[];
      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          if (page == 1) return Res([_comic('a', 'A')]);
          if (page == 2) return Res([_comic('b', 'B')]);
          return const Res([]);
        },
      );

      searcher.start();
      await searcher.waitForIdle();

      expect(requested, [1, 2, 3]);
      expect(searcher.isDone, isTrue);
      expect(searcher.reachedPageLimit, isFalse);
      expect(searcher.comics.map((c) => c.id), ['a', 'b']);
    });

    test('stops when a page repeats previous ids and drops duplicates',
        () async {
      final requested = <int>[];
      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          if (page == 1) {
            return Res([
              _comic('1', 'One'),
              _comic('1', 'One dup'),
              _comic('2', 'Two'),
            ]);
          }
          if (page == 2) {
            // Overlap with page 1 plus one new comic.
            return Res([_comic('2', 'Two'), _comic('3', 'Three')]);
          }
          // Repeats only existing ids: should stop here.
          return Res([_comic('2', 'Two'), _comic('3', 'Three')]);
        },
      );

      searcher.start();
      await searcher.waitForIdle();

      expect(requested, [1, 2, 3]);
      expect(searcher.isDone, isTrue);
      expect(searcher.comics.map((c) => c.id), ['1', '2', '3']);
      expect(searcher.comics.first.title, 'One');
    });

    test('requests pages strictly one at a time in order with no overlap',
        () async {
      var inFlight = 0;
      var maxInFlight = 0;
      final requested = <int>[];
      final completers = <int, Completer<Res<List<BaseComic>>>>{
        1: Completer(),
        2: Completer(),
        3: Completer(),
      };

      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          requested.add(page);
          final res = await completers[page]!.future;
          inFlight--;
          return res;
        },
      );

      searcher.start();
      // Calling start/resume again while page 1 is in-flight must not overlap.
      searcher.start();
      searcher.resume();
      expect(requested, [1]);
      expect(inFlight, 1);

      completers[1]!.complete(Res([_comic('1', 'One')], subData: 3));
      await Future<void>.delayed(Duration.zero);
      expect(requested, [1, 2]);
      expect(inFlight, 1);

      completers[2]!.complete(Res([_comic('2', 'Two')], subData: 3));
      await Future<void>.delayed(Duration.zero);
      expect(requested, [1, 2, 3]);
      expect(inFlight, 1);

      completers[3]!.complete(Res([_comic('3', 'Three')], subData: 3));
      await searcher.waitForIdle();

      expect(maxInFlight, 1);
      expect(requested, [1, 2, 3]);
      expect(searcher.isDone, isTrue);
    });

    test('stops at the 300-page safety cap', () async {
      final requested = <int>[];
      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          return Res([_comic('c$page', 'Comic $page')]);
        },
      );

      searcher.start();
      await searcher.waitForIdle();

      expect(requested.length, 300);
      expect(requested.first, 1);
      expect(requested.last, 300);
      expect(searcher.loadedPages, 300);
      expect(searcher.isDone, isTrue);
      expect(searcher.reachedPageLimit, isTrue);
      expect(searcher.comics.length, 300);
    });

    test('error stops without auto-retry, and retry resumes from failed page',
        () async {
      final requested = <int>[];
      var failPage2Once = true;

      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          if (page == 2 && failPage2Once) {
            failPage2Once = false;
            return const Res.error('Network timeout');
          }
          return Res([_comic('c$page', 'Comic $page')], subData: 3);
        },
      );

      searcher.start();
      await searcher.waitForIdle();

      expect(requested, [1, 2]);
      expect(searcher.hasError, isTrue);
      expect(searcher.errorMessage, 'Network timeout');
      expect(searcher.isLoading, isFalse);
      expect(searcher.isDone, isFalse);
      expect(searcher.loadedPages, 1);
      expect(searcher.comics.map((c) => c.id), ['c1']);

      // Retry continues from page 2 and keeps page 1 comics.
      searcher.retry();
      await searcher.waitForIdle();

      expect(requested, [1, 2, 2, 3]);
      expect(searcher.hasError, isFalse);
      expect(searcher.isDone, isTrue);
      expect(searcher.loadedPages, 3);
      expect(searcher.comics.map((c) => c.id), ['c1', 'c2', 'c3']);
    });

    test('stop pauses after current page and resume continues from next page',
        () async {
      final requested = <int>[];
      final page1Completer = Completer<Res<List<BaseComic>>>();

      final searcher = NetworkFavoritesSearcher(
        pageDelay: Duration.zero,
        loadPage: (page) async {
          requested.add(page);
          if (page == 1) return page1Completer.future;
          return Res([_comic('c$page', 'Comic $page')], subData: 3);
        },
      );

      searcher.start();
      expect(requested, [1]);
      expect(searcher.isLoading, isTrue);

      searcher.stop();
      expect(searcher.isStopped, isTrue);
      expect(searcher.isLoading, isFalse);

      page1Completer.complete(Res([_comic('c1', 'Comic 1')], subData: 3));
      await searcher.waitForIdle();

      // Page 2 must not be requested while stopped.
      expect(requested, [1]);
      expect(searcher.loadedPages, 1);
      expect(searcher.isStopped, isTrue);
      expect(searcher.comics.map((c) => c.id), ['c1']);

      searcher.resume();
      await searcher.waitForIdle();

      expect(requested, [1, 2, 3]);
      expect(searcher.isDone, isTrue);
      expect(searcher.comics.map((c) => c.id), ['c1', 'c2', 'c3']);
    });

    test('dispose stops further requests and callbacks', () async {
      final requested = <int>[];
      final page1Completer = Completer<Res<List<BaseComic>>>();
      var notifications = 0;

      final searcher = NetworkFavoritesSearcher(
        pageDelay: const Duration(milliseconds: 50),
        onChange: () => notifications++,
        loadPage: (page) async {
          requested.add(page);
          if (page == 1) return page1Completer.future;
          return Res([_comic('c$page', 'Comic $page')], subData: 3);
        },
      );

      searcher.start();
      final countBeforeDispose = notifications;

      searcher.dispose();
      page1Completer.complete(Res([_comic('c1', 'Comic 1')], subData: 3));
      await searcher.waitForIdle();

      expect(requested, [1]);
      expect(notifications, countBeforeDispose);
      expect(searcher.isDisposed, isTrue);

      // Calling resume/retry after dispose does nothing.
      searcher.resume();
      searcher.retry();
      await searcher.waitForIdle();
      expect(requested, [1]);
    });
  });
}

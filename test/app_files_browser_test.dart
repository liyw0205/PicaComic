import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app_files.dart';
import 'package:pica_comic/foundation/app_files_browser.dart';

class DelayedSession extends AppFilesSession {
  DelayedSession(super.location, this.result);
  final Future<AppFilesPage> result;
  bool stopped = false;
  @override
  Future<AppFilesPage> nextPage() => result;
  @override
  Future<void> cancel() async => stopped = true;
}

class SequenceSession extends DelayedSession {
  SequenceSession(AppFileLocation location, this.pages)
      : super(location, pages.first);
  final List<Future<AppFilesPage>> pages;
  int calls = 0;
  @override
  Future<AppFilesPage> nextPage() => pages[calls++];
}

void main() {
  late Directory fixture;
  late AppFileLocation location;
  setUp(() async {
    fixture = await Directory.systemTemp.createTemp('pica-browser-');
    location = AppFileLocation(AppFileRoot(AppFileArea.data, fixture.path));
  });
  tearDown(() => fixture.delete(recursive: true));

  AppFilesBrowser create({AppFilesSessionFactory? factory}) {
    final browser = AppFilesBrowser(sessionFactory: factory);
    addTearDown(browser.dispose);
    return browser;
  }

  test('bounded history supports back/forward and first page refresh',
      () async {
    for (var i = 0; i < 12; i++) {
      await File('${fixture.path}/$i').writeAsBytes([1]);
    }
    final browser = create(
        factory: (location, query) =>
            AppFilesSession(location, query: query, pageSize: 1));
    await browser.open(location);
    for (var i = 0; i < 9; i++) {
      await browser.next();
    }
    expect(browser.pageNumber, 10);
    expect(browser.cachedPages, 8);
    final current = browser.page;
    browser.previous();
    expect(browser.pageNumber, 9);
    await browser.next();
    expect(browser.page, same(current));
    for (var i = 0; i < 7; i++) {
      browser.previous();
    }
    expect(browser.pageNumber, 3);
    expect(browser.canPrevious, isFalse);
    await browser.refresh();
    expect(browser.pageNumber, 1);
    expect(browser.cachedPages, 1);
  });

  test('switch cancels old requests and ignores late successful pages',
      () async {
    final first = Completer<AppFilesPage>();
    final second = Completer<AppFilesPage>();
    final sessions = <DelayedSession>[];
    final browser = create(factory: (target, query) {
      final session = DelayedSession(
          target, sessions.isEmpty ? first.future : second.future);
      sessions.add(session);
      return session;
    });
    final pending = browser.open(location, query: 'old');
    final fresh = browser.open(location, query: 'new');
    expect(sessions.first.stopped, isTrue);
    final empty = AppFilesPage(
        entries: [], scannedEntries: 0, totalScannedEntries: 0, hasMore: false);
    second.complete(empty);
    await fresh;
    first.complete(AppFilesPage(
        entries: [], scannedEntries: 4, totalScannedEntries: 4, hasMore: true));
    await pending;
    expect(browser.query, 'new');
    expect(browser.page, same(empty));
    expect(browser.loading, isFalse);
  });

  test('failure keeps last valid location and page, refresh retries selection',
      () async {
    await File('${fixture.path}/file').writeAsBytes([1]);
    final browser = create();
    await browser.open(location);
    final previous = browser.page;
    final missing = location.child('missing');
    await browser.open(missing);
    expect(browser.location, same(location));
    expect(browser.page, same(previous));
    expect(browser.failure, AppFilesFailure.boundaryChanged);
    expect(browser.canNext, isFalse);
    await Directory(missing.path).create();
    await browser.refresh();
    expect(browser.location, same(missing));
    expect(browser.failure, isNull);
  });

  test('pause cancels initial read without surfacing cancellation as failure',
      () async {
    final pending = Completer<AppFilesPage>();
    final browser =
        create(factory: (target, _) => DelayedSession(target, pending.future));
    final loading = browser.open(location);
    browser.pause();
    pending.completeError(const AppFilesCancelled());
    await loading;
    expect(browser.loading, isFalse);
    expect(browser.paused, isTrue);
    expect(browser.failure, isNull);
  });

  test('empty search batches can continue without accumulating all entries',
      () async {
    for (var i = 0; i < 7; i++) {
      await File('${fixture.path}/$i').writeAsBytes([1]);
    }
    final browser = create(
        factory: (target, query) =>
            AppFilesSession(target, query: query, scanLimit: 2));
    await browser.open(location, query: 'absent');
    expect(browser.page!.entries, isEmpty);
    expect(browser.canNext, isTrue);
    while (browser.canNext) {
      await browser.next();
    }
    expect(browser.page!.totalScannedEntries, 7);
    expect(browser.cachedPages, 4);
  });

  test('pause during next page preserves the last completed page', () async {
    final first = AppFilesPage(
        entries: [], scannedEntries: 1, totalScannedEntries: 1, hasMore: true);
    final pending = Completer<AppFilesPage>();
    late SequenceSession session;
    final browser = create(
        factory: (target, _) => session =
            SequenceSession(target, [Future.value(first), pending.future]));
    await browser.open(location);
    final next = browser.next();
    browser.pause();
    pending.complete(AppFilesPage(
        entries: [], scannedEntries: 2, totalScannedEntries: 3, hasMore: true));
    await next;
    expect(session.stopped, isTrue);
    expect(browser.page, same(first));
    expect(browser.pageNumber, 1);
    expect(browser.loading, isFalse);
  });

  test('switching while usage is in flight cancels and discards its result',
      () async {
    for (var i = 0; i < 70; i++) {
      await File('${fixture.path}/$i').writeAsBytes([1]);
    }
    final browser = create();
    await browser.open(location);
    final pending = browser.measure();
    await browser.open(location, query: 'not-found');
    await pending;
    expect(browser.query, 'not-found');
    expect(browser.usage, isNull);
    expect(browser.measuring, isFalse);
    expect(browser.usageFailed, isFalse);
  });

  test('usage only runs on demand and clears on switching location', () async {
    await File('${fixture.path}/file').writeAsBytes([1, 2]);
    final browser = create();
    await browser.open(location);
    expect(browser.usage, isNull);
    await browser.measure();
    expect(browser.usage!.bytes, 2);
    expect(browser.usage!.stop, AppFileUsageStop.complete);
    await browser.open(location, query: 'file');
    expect(browser.usage, isNull);
    expect(browser.measuring, isFalse);
  });

  test('disposed browser cancels pending tasks and ignores late failures',
      () async {
    final pending = Completer<AppFilesPage>();
    late DelayedSession session;
    final browser = AppFilesBrowser(
        sessionFactory: (target, _) =>
            session = DelayedSession(target, pending.future));
    var changes = 0;
    browser.addListener(() => changes++);
    final loading = browser.open(location);
    browser.dispose();
    final before = changes;
    pending.completeError(const AppFilesException(AppFilesFailure.unavailable));
    await loading;
    expect(session.stopped, isTrue);
    expect(changes, before);
  });
}

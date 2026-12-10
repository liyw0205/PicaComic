import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/chapter_read_editor.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  int saves = 0;
  Completer<void>? saving;
  @override
  Future<void> saveData() async {
    saves++;
    await saving?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  late Directory root, temp;
  late String database;
  late _Store store;
  late ChapterReadScope scope;
  var current = true;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('chapter-editor-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    database = '${temp.path}/favorites';
    appdata = Appdata();
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(databasePath: database, importLegacy: false);
    scope = ChapterReadScope.stable(
        (source: 'jm', id: 'book'), ['one', 'two', 'three']);
    current = true;
  });
  tearDown(() async {
    if (store.saving != null && !store.saving!.isCompleted) {
      store.saving!.complete();
    }
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    await temp.delete(recursive: true);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() => tester.tap(finder));
    await flush(tester);
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
          body: Builder(
              builder: (context) => IconButton(
                    tooltip: 'Edit',
                    icon: const Icon(Icons.edit),
                    onPressed: () => showChapterReadEditor(
                        context, scope, ['One', 'Two', 'Three'],
                        isCurrent: () => current),
                  ))),
    ));
    await tap(tester, find.byTooltip('Edit'));
  }

  void sql(String statement) {
    final db = sqlite3.open('$database.marks');
    try {
      db.execute(statement);
    } finally {
      db.dispose();
    }
  }

  for (final read in [true, false]) {
    testWidgets(
        'batch editor saves selected $read states and reopens persistently',
        (tester) async {
      await open(tester);
      if (!read) await tap(tester, find.text('未读'));
      await tap(tester, find.text('Three'));
      await tap(tester, find.text('One'));
      expect(store.chapterReadOverrides(scope), isEmpty);
      await tap(tester, find.text(read ? '标记已读' : '标记未读'));
      expect(find.byType(ChapterReadEditor), findsNothing);
      expect(store.chapterReadOverrides(scope), {0: read, 2: read});
      expect(store.saves, 1);
      await tester.runAsync(
          () => store.init(databasePath: database, importLegacy: false));
      expect(store.chapterReadOverrides(scope), {0: read, 2: read});
      expect(store.readingMark(scope.work).isEmpty, isTrue);
      expect(store.folderNames, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('select clear invert and cancel never persist drafts',
      (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('全选'));
    expect(find.byIcon(Icons.done), findsNWidgets(3));
    await tap(tester, find.byTooltip('清空选择'));
    expect(find.byIcon(Icons.done), findsNothing);
    await tap(tester, find.text('One'));
    await tap(tester, find.byTooltip('反选'));
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    await tap(tester, find.text('未读'));
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    await tap(tester, find.byTooltip('关闭'));
    expect(find.byType(ChapterReadEditor), findsNothing);
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(store.saves, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('all unread includes already read chapters', (tester) async {
    await tester
        .runAsync(() => store.setChapterReadStates(scope, [1], read: true));
    await open(tester);
    await tap(tester, find.text('未读'));
    await tap(tester, find.text('全部未读'));
    expect(store.chapterReadOverrides(scope), {0: false, 1: false, 2: false});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed batch rolls back and preserves selection for retry',
      (tester) async {
    sql("CREATE TRIGGER fail_second BEFORE INSERT ON chapter_read_states "
        "WHEN NEW.chapter = 's:two' BEGIN SELECT RAISE(FAIL, 'fixture'); END");
    await open(tester);
    await tap(tester, find.byTooltip('全选'));
    await tap(tester, find.text('标记已读'));
    expect(find.byType(ChapterReadEditor), findsOneWidget);
    expect(find.byIcon(Icons.done), findsNWidgets(3));
    expect(store.chapterReadOverrides(scope), isEmpty);
    expect(store.saves, 0);
    sql('DROP TRIGGER fail_second');
    await tap(tester, find.text('标记已读'));
    expect(store.chapterReadOverrides(scope), {0: true, 1: true, 2: true});
    expect(store.saves, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'busy editor rejects duplicate submission and closes only its own route',
      (tester) async {
    await open(tester);
    store.saving = Completer<void>();
    await tap(tester, find.text('全部已读'));
    expect(store.saves, 1);
    final all = find.ancestor(
        of: find.text('全部已读'), matching: find.byType(FilledButton));
    tester.widget<FilledButton>(all).onPressed!();
    await flush(tester);
    expect(store.saves, 1);
    final context = tester.element(find.byType(ChapterReadEditor));
    unawaited(showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('New route'))));
    await flush(tester);
    store.saving!.complete();
    await flush(tester);
    expect(find.text('New route'), findsOneWidget);
    expect(find.byType(ChapterReadEditor), findsNothing);
    expect(store.saves, 1);
    await tester.pumpWidget(const SizedBox());
  });

  for (final changed in ['directory', 'owner', 'closed']) {
    testWidgets('queued $changed changes reject stale writes', (tester) async {
      await open(tester);
      late Completer<void> release;
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await tester.runAsync(() async {
        release = Completer<void>();
        final ready = Completer<void>();
        unawaited(DataMaintenance.run(() async {
          ready.complete();
          await release.future;
        }));
        await ready.future;
      });
      await tap(tester, find.text('全部已读'));
      if (changed == 'directory') current = false;
      if (changed == 'owner') {
        store.close();
        await tester.runAsync(
            () => store.init(databasePath: database, importLegacy: false));
      }
      if (changed == 'closed') await tester.pumpWidget(const SizedBox());
      release.complete();
      await flush(tester);
      expect(store.chapterReadOverrides(scope), isEmpty);
      expect(store.saves, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/chapter_download_panel.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/custom_download_model.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/jm_network/jm_download.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/network/picacg_network/models.dart';
import 'package:pica_comic/network/picacg_network/picacg_download_model.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/pages/jm/jm_comic_page.dart';
import 'package:pica_comic/pages/picacg/comic_page.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:sqlite3/sqlite3.dart';

const _source = 'chapter-download-entry';
const _picaId = 'abcdef1234567890abcdef12';
const _names = ['One', 'Two', 'Three'];

class _Store extends LocalFavoritesManager {
  _Store() : super.create();
  @override
  Future<void> saveData() async {}
}

ComicInfoData _custom() => ComicInfoData(
    'Book',
    '',
    '',
    '',
    {},
    Map<String, String>.of({'one': 'One', 'two': 'Two', 'three': 'Three'}),
    null,
    null,
    1,
    null,
    _source,
    'book');

JmComicInfo _jm() => JmComicInfo(
    'Book',
    '12345',
    [],
    '',
    0,
    0,
    {1: '111', 2: '222', 3: '333'},
    [],
    [],
    [],
    [],
    false,
    false,
    0,
    List.of(_names));

ComicItem _pica({bool stable = true}) => ComicItem(
    Profile('creator', '', '', 0, 0, '', '', false, null, null),
    'Book',
    '',
    '',
    '',
    '',
    [],
    [],
    0,
    0,
    false,
    false,
    3,
    _picaId,
    3,
    '',
    List.of(_names),
    [],
    chapterIds: stable ? ['one', 'two', 'three'] : null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = {};
  test('custom fixture returns independent mutable models', () {
    final first = _custom();
    final second = _custom();
    expect(identical(first, second), isFalse);
    expect(identical(first.chapters, second.chapters), isFalse);
    first.chapters!['two'] = 'Changed';
    expect(first.chapters!['two'], 'Changed');
    expect(second.chapters!['two'], 'Two');
  });
  late Directory root, temp;
  late DownloadManager manager;
  late _Store store;
  late List<ComicSource> oldSources;
  late BaseComicPage page;
  late Object model;
  late void Function(Object) replace;
  VoidCallback? releaseLogic;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('download-entry-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    temp = await root.createTemp('case-');
    appdata = Appdata();
    appdata.settings[22] = '${temp.path}/download';
    manager = DownloadManager();
    await manager.dispose();
    manager.path = null;
    await manager.init();
    // Exercise real enqueue/persistence without starting a network worker.
    manager.isDownloading = true;
    store = _Store();
    LocalFavoritesManager.cache = store;
    await store.init(
        databasePath: '${temp.path}/favorites', importLegacy: false);
    oldSources = ComicSource.sources;
    ComicSource.sources = [
      ComicSource.named(
          name: 'Download entry', key: _source, filePath: 'fixture.js')
    ];
    releaseLogic = null;
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    store.close();
    LocalFavoritesManager.cache = null;
    ComicSource.sources = oldSources;
    releaseLogic?.call();
    await manager.dispose();
    manager.path = null;
    await temp.delete(recursive: true);
  });

  void register<T extends Object>(BaseComicPage<T> value, T data) {
    page = value;
    model = data;
    final logic = StateController.put(
        ComicPageLogic<T>()
          ..data = data
          ..loading = false,
        tag: value.tag);
    replace = (next) => logic.data = next as T;
    releaseLogic = () {
      logic.controller.dispose();
      StateController.remove<ComicPageLogic<T>>(value.tag);
    };
  }

  Future<void> mount(WidgetTester tester, String source,
      {bool stable = true}) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(body: Builder(builder: (context) {
        switch (source) {
          case 'custom':
            register(
                const ComicPage(sourceKey: _source, id: 'book').build(context)
                    as BaseComicPage<ComicInfoData>,
                _custom());
          case 'jm':
            register(const JmComicPage('12345'), _jm());
          case 'picacg':
            register(
                const PicacgComicPage(_picaId, null), _pica(stable: stable));
        }
        return IconButton(
            tooltip: 'Download',
            icon: const Icon(Icons.download),
            onPressed: page.download);
      })),
    ));
  }

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 6; i++) {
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

  DownloadedItem stored(String source, {bool mismatched = false}) =>
      switch (source) {
        'custom' => CustomDownloadedItem(
            1,
            [1],
            {
              'one': 'One',
              mismatched ? 'replacement' : 'two': 'Two',
              'three': 'Three'
            },
            page.downloadedId,
            'Book',
            '',
            [],
            _source,
            'Download entry',
            '',
            'book'),
        'jm' => DownloadedJmComic(
            _jm()..series[2] = mismatched ? 'replacement' : '222', 1, [1]),
        _ => DownloadedComic(
            _pica()..chapterIds![1] = mismatched ? 'replacement' : 'two',
            List.of(_names),
            1,
            [1]),
      };

  void install(DownloadedItem item) {
    final db = sqlite3.open('${manager.path}/download.db');
    try {
      db.execute('insert into download values (?, ?, ?, ?, ?, ?, ?)', [
        page.downloadedId,
        item.name,
        item.subTitle,
        1,
        'book',
        1,
        jsonEncode(item.toJson())
      ]);
    } finally {
      db.dispose();
    }
  }

  Future<void> expectQueue(WidgetTester tester, List<int> indexes) async {
    expect(manager.downloading, hasLength(1));
    final task = manager.downloading.single;
    expect(task.id, page.downloadedId);
    expect(task.toMap()['_downloadEps'], indexes);
    await tester.runAsync(() => manager.persistQueueForTesting());
    final persisted = await tester.runAsync(() async => jsonDecode(
        await File('${manager.path}/newDownload.json').readAsString()) as Map);
    final tasks = persisted!['downloading'] as List;
    expect(tasks, hasLength(1));
    expect(tasks.single['id'], page.downloadedId);
    expect(tasks.single['_downloadEps'], indexes);
    expect(find.byType(ChapterDownloadPanel), findsNothing);
    expect(tester.takeException(), isNull);
  }

  for (final source in ['custom', 'jm', 'picacg']) {
    testWidgets('$source actual unread entry persists only remaining chapters',
        (tester) async {
      await mount(tester, source);
      install(stored(source));
      final scope = page.translationBook!.chapterReadScope!;
      await tester
          .runAsync(() => store.setChapterReadStates(scope, [0], read: true));
      await tap(tester, find.byTooltip('Download'));
      expect(find.byIcon(Icons.download_done), findsOneWidget);
      await tap(tester, find.byTooltip('选择未读'));
      expect(manager.downloading, isEmpty);
      await tap(tester, find.text('下载选择'));
      await expectQueue(tester, [2]);
      expect(store.chapterReadOverrides(scope), {0: true});
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$source manual entry preserves deliberate read selection',
        (tester) async {
      await mount(tester, source);
      await tester.runAsync(() => store.setChapterReadStates(
          page.translationBook!.chapterReadScope!, [0],
          read: true));
      await tap(tester, find.byTooltip('Download'));
      await tap(tester, find.byTooltip('选择未读'));
      await tap(tester, find.text(source == 'jm' ? '第 1 章' : 'One'));
      await tap(tester, find.text('下载选择'));
      await expectQueue(tester, [0, 1, 2]);
      await tester.pumpWidget(const SizedBox());
    });

    for (final changed in ['model', 'directory']) {
      testWidgets('$source $changed change rejects stale actual entry',
          (tester) async {
        await mount(tester, source);
        await tap(tester, find.byTooltip('Download'));
        await tap(tester, find.byTooltip('全选'));
        if (changed == 'model') {
          replace(switch (source) {
            'custom' => _custom(),
            'jm' => _jm(),
            _ => _pica()
          });
        } else {
          switch (model) {
            case ComicInfoData comic:
              comic.chapters!['two'] = 'Changed';
            case JmComicInfo comic:
              comic.series[2] = 'replacement';
            case ComicItem comic:
              comic.chapterIds![1] = 'replacement';
          }
        }
        await tap(tester, find.text('下载选择'));
        expect(manager.downloading, isEmpty);
        expect(find.byType(ChapterDownloadPanel), findsOneWidget);
        expect(find.text('章节或存储状态已变化，请重新打开'), findsOneWidget);
        expect(find.byIcon(Icons.done), findsNWidgets(3));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('custom source replacement invalidates the actual entry',
      (tester) async {
    await mount(tester, 'custom');
    await tap(tester, find.byTooltip('Download'));
    ComicSource.sources = [
      ComicSource.named(
          name: 'New source', key: _source, filePath: 'replacement.js')
    ];
    await tap(tester, find.text('下载全部'));
    expect(manager.downloading, isEmpty);
    expect(find.text('章节或存储状态已变化，请重新打开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final source in ['custom', 'jm', 'picacg']) {
    testWidgets('$source mismatched stored IDs reject actual download',
        (tester) async {
      await mount(tester, source);
      install(stored(source, mismatched: true));
      await tap(tester, find.byTooltip('Download'));
      expect(find.text('无法读取下载状态，请重试'), findsOneWidget);
      expect(manager.downloading, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('JM durable task ID prevents reopening an already queued comic',
      (tester) async {
    await mount(tester, 'jm');
    await tester.runAsync(() async {
      expect(manager.addJmDownload(model as JmComicInfo, [1]), isTrue);
    });
    await tap(tester, find.byTooltip('Download'));
    expect(manager.downloading.single.id, 'jm12345');
    expect(find.byType(ChapterDownloadPanel), findsNothing);
    await expectQueue(tester, [1]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('picacg unknown legacy history is included conservatively',
      (tester) async {
    await mount(tester, 'picacg', stable: false);
    await tap(tester, find.byTooltip('Download'));
    await tap(tester, find.byTooltip('选择未读'));
    await tap(tester, find.text('下载选择'));
    await expectQueue(tester, [0, 1, 2]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('comic detail app bar exposes a download icon', (tester) async {
    register(const JmComicPage('12345'), _jm());
    final logic =
        StateController.find<ComicPageLogic<JmComicInfo>>(tag: page.tag);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: Builder(
            builder: (context) => CustomScrollView(slivers: [
                  (page as BaseComicPage<JmComicInfo>)
                      .buildTitle(logic, context),
                ])),
      ),
    ));
    expect(find.byKey(const Key('detail-appbar-download')), findsOneWidget);
    await tester.tap(find.byKey(const Key('detail-appbar-download')));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadingPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

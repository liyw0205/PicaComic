import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/read_progress_filter.dart';
import 'package:pica_comic/foundation/reader_settings_data.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/favorites/network_favorite_page.dart';
import 'package:pica_comic/pages/settings/read_progress_filter_setting.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _Page extends ComicsPage<BaseComic> {
  const _Page(this.load);
  final Future<Res<List<BaseComic>>> Function(int) load;
  @override
  String get sourceKey => 'nhentai';
  @override
  String? get title => null;
  @override
  String get tag => 'progress-filter-test';
  @override
  Future<Res<List<BaseComic>>> getComics(int page) => load(page);
  @override
  Widget buildItem(BuildContext context, BaseComic item) => Text(item.title);
}

BaseComic _comic(String id) => CustomComic(id, '', '', id, [], '', 'nhentai');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final filter = ReadProgressFilter.instance;
  late Directory root;
  late HistoryManager history;
  late List<ComicSource> previousSources;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('read-progress-filter-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    for (final entry in root.listSync()) {
      await entry.delete(recursive: true);
    }
    SharedPreferences.setMockInitialValues({});
    appdata = Appdata();
    previousSources = ComicSource.sources;
    ComicSource.sources = [
      ComicSource.named(
          name: 'nhentai',
          key: 'nhentai',
          filePath: '',
          comicTileBuilderOverride: (context, comic, menu) =>
              Text(comic.title)),
    ];
    history = HistoryManager.create();
    HistoryManager.cache = history;
    appdata.history = history;
    await history.init(
        databasePath: '${root.path}/history.db', importLegacy: false);
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    history.close();
    HistoryManager.cache = null;
    ComicSource.sources = previousSources;
  });

  Future<void> record(String id,
          {int page = 100,
          int? total = 100,
          int ep = 1,
          HistoryType type = const HistoryType(5)}) =>
      history.addHistory(
          History(type, DateTime(2026), id, '', '', ep, page, id, {}, total));

  List<String> visible(List<String> ids, [String source = 'nhentai']) =>
      filter.filter(ids.map(_comic).toList(), source).map((c) => c.id).toList();

  Future<void> enable([int threshold = 100]) => filter
      .save(ReadProgressFilterSettings(enabled: true, threshold: threshold));

  Future<void> settleIo(
      WidgetTester tester, Future<void> Function() action) async {
    await tester.runAsync(action);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, Widget child,
      {double fontScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(fontScale)),
            child: child!),
        home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  test('defaults, strict validation, persistence and older settings', () async {
    final defaults = Appdata().settings;
    const index = ReadProgressFilterSettings.index;
    expect(filter.settings.enabled, isFalse);
    expect(filter.settings.threshold, 100);
    expect(
        SettingsSchema.decode(defaults.sublist(0, index), defaults)[index], '');
    expect(ReaderSettingsData.indices.contains(index), isFalse);
    for (final raw in [
      '{',
      '{"version":2,"enabled":true,"threshold":100}',
      '{"version":1,"enabled":1,"threshold":100}',
      '{"version":1,"enabled":true,"threshold":0}',
      '{"version":1,"enabled":true,"threshold":101}',
      '{"version":1,"enabled":true,"threshold":50.5}',
    ]) {
      final invalid = List<String>.from(defaults)..[index] = raw;
      expect(SettingsSchema.decode(invalid, defaults)[index], '');
      expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
          throwsFormatException);
    }
    await enable(75);
    final exported = appdata.toJson();
    appdata = Appdata();
    await appdata.readSettings(await SharedPreferences.getInstance());
    expect(filter.settings.threshold, 75);
    expect(filter.settings.enabled, isTrue);
    await filter.save(const ReadProgressFilterSettings());
    await appdata.readDataFromJson(exported, importHistory: false);
    expect(filter.settings.threshold, 75);
    expect(filter.settings.enabled, isTrue);
  });

  test('fractional boundaries never round up, including very large totals',
      () async {
    await record('below', page: 149, total: 200);
    await record('at', page: 150, total: 200);
    await record('almost', page: 199, total: 200);
    await record('finished');
    await record('large',
        page: 9000000000000000000, total: 9000000000000000001);
    final before = history.getAll().map((h) => h.toMap()).toList();
    expect(visible(['finished']), ['finished']);
    await enable(75);
    expect(visible(['below', 'at', 'almost', 'finished']), ['below']);
    await enable();
    expect(visible(['below', 'at', 'almost', 'finished', 'large']),
        ['below', 'at', 'almost', 'large']);
    expect(history.getAll().map((h) => h.toMap()).toList(), before);
  });

  test('unknown, damaged, browsing and foreign-source records stay visible',
      () async {
    await enable(1);
    await record('unknown', total: null);
    await record('zero', page: 0);
    await record('overflow', page: 101);
    await record('negative', page: -1);
    await record('chapter-two', ep: 2);
    await record('foreign', type: HistoryType.picacg);
    await record('fractional');
    await record('bad-total');
    await history.addBrowsingHistory(History(HistoryType.nhentai,
        DateTime(2026), 'browse', '', '', 0, 0, 'browse', {}, 100));
    final db = sqlite3.open('${root.path}/history.db');
    db.execute(
        'update history set page = 1.5 where target = ?', ['fractional']);
    db.execute('update history set max_page = ? where target = ?',
        ['damaged', 'bad-total']);
    db.dispose();
    final ids = [
      'unknown',
      'zero',
      'overflow',
      'negative',
      'chapter-two',
      'foreign',
      'fractional',
      'bad-total',
      'browse',
      'absent'
    ];
    expect(visible(ids), ids);
  });

  test(
      'single-chapter sources match their own IDs, multi-chapter stays visible',
      () async {
    await enable();
    await record('eh', type: HistoryType.ehentai);
    await record('123', type: HistoryType.hitomi);
    await record('pica', type: HistoryType.picacg);
    await record('jm', type: HistoryType.jmComic);
    await record('ht', type: HistoryType.htmanga);
    expect(visible(['eh'], 'ehentai'), isEmpty);
    expect(visible(['https://hitomi.la/galleries/123.html?x=1'], 'hitomi'),
        isEmpty);
    expect(visible(['pica'], 'picacg'), ['pica']);
    expect(visible(['jm'], 'jm'), ['jm']);
    expect(visible(['ht'], 'htmanga'), ['ht']);
    expect(visible(['123'], 'custom'), ['123']);
    history.close();
    expect(visible(['eh'], 'ehentai'), ['eh']);
  });

  test('batched queries preserve ordering and duplicate identities', () async {
    await enable();
    final ids = List.generate(300, (index) => 'id-$index');
    for (var i = 0; i < ids.length; i += 2) {
      await record(ids[i]);
    }
    final input = [...ids, ids[0], ids[1]];
    expect(visible(input),
        [...ids.indexed.where((e) => e.$1.isOdd).map((e) => e.$2), ids[1]]);
  });

  test('failed writes and invalid settings publish no successful change',
      () async {
    final observed = <bool>[];
    void changed() => observed.add(filter.settings.enabled);
    filter.changes.addListener(changed);
    addTearDown(() => filter.changes.removeListener(changed));
    await Directory('${root.path}/settings').create();
    await expectLater(enable(), throwsA(isA<FileSystemException>()));
    await expectLater(
        filter.save(const ReadProgressFilterSettings(threshold: 0)),
        throwsFormatException);
    expect(filter.settings.enabled, isFalse);
    expect(observed, isEmpty);
  });

  test('saved reading positions refresh filters, browsing never marks as read',
      () async {
    await record('reader', page: 20);
    await enable(75);
    final observed = <List<String>>[];
    void changed() => observed.add(visible(['reader']));
    filter.changes.addListener(changed);
    addTearDown(() => filter.changes.removeListener(changed));
    final position = history.getAll().single;
    position.page = 75;
    await history.saveReadHistory(position, false);
    expect(observed, [<String>[]]);
    position.page = 74;
    await history.saveReadHistory(position, false);
    expect(observed.last, ['reader']);
    await history.clearHistory();
    expect(observed.last, ['reader']);
    final notifications = observed.length;
    await history.addBrowsingHistory(position);
    expect(observed, hasLength(notifications));
    expect(visible(['reader']), ['reader']);
  });

  test('deferred history changes reveal only settled restore and rollback',
      () async {
    await record('read');
    await enable();
    final saved = history.getAll().single.toMap();
    final observed = <List<String>>[];
    void changed() => observed.add(visible(['read']));
    filter.changes.addListener(changed);
    addTearDown(() => filter.changes.removeListener(changed));
    final resume = HistoryManager.deferReadingNotifications();
    await history.clearHistory();
    await history.readDataFromJson([saved]);
    expect(observed, isEmpty);
    resume();
    resume();
    expect(observed, [<String>[]]);
    await history.remove('read');
    expect(observed.last, ['read']);
  });

  testWidgets(
      'continuous view passes over four hidden pages and restores raw data',
      (tester) async {
    await settleIo(tester, () async {
      await enable();
      await record('read');
    });
    final requests = <int>[];
    await open(tester, _Page((page) async {
      requests.add(page);
      return Res([_comic(page < 6 ? 'read' : 'new')],
          subData: page == 6 ? 6 : null);
    }));
    expect(requests, [1, 2, 3, 4, 5, 6]);
    expect(find.text('new'), findsOneWidget);
    expect(find.text('read'), findsNothing);
    await settleIo(tester, () => history.remove('read'));
    expect(find.text('read'), findsWidgets);
    expect(requests, [1, 2, 3, 4, 5, 6]);
    await settleIo(tester, () => record('read'));
    expect(find.text('read'), findsNothing);
    await settleIo(tester,
        () => filter.save(const ReadProgressFilterSettings(enabled: false)));
    expect(find.text('read'), findsWidgets);
    expect(requests, [1, 2, 3, 4, 5, 6]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('paged empty results retain next and previous source pages',
      (tester) async {
    appdata.settings[25] = '1';
    await settleIo(tester, () async {
      await enable();
      await record('read');
    });
    final requests = <int>[];
    await open(tester, _Page((page) async {
      requests.add(page);
      return Res([_comic(page == 1 ? 'read' : 'new')], subData: 2);
    }));
    expect(find.text('无匹配结果'), findsOneWidget);
    expect(requests, [1]);
    await tester.tap(find.text('下一页').first);
    await tester.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
    await tester.tap(find.text('上一页').first);
    await tester.pumpAndSettle();
    expect(find.text('无匹配结果'), findsOneWidget);
    expect(requests, [1, 2]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'filter changes do not restart in-flight loading or accept stale results',
      (tester) async {
    final pending = Completer<Res<List<BaseComic>>>();
    var requests = 0;
    await tester.pumpWidget(MaterialApp(home: _Page((_) {
      requests++;
      return pending.future;
    })));
    await tester.pump();
    await tester.runAsync(() async {
      await enable();
      await record('read');
    });
    await tester.pump();
    expect(requests, 1);
    await tester.pumpWidget(const SizedBox());
    pending.complete(Res([_comic('read')], subData: 1));
    await tester.pumpAndSettle();
    expect(find.text('read'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'empty sliver advances discovery while network favorites remain visible',
      (tester) async {
    await settleIo(tester, () async {
      await enable();
      await record('read');
    });
    var next = 0;
    await open(
        tester,
        CustomScrollView(slivers: [
          SliverGridComics(
              comics: [_comic('read')],
              sourceKey: 'nhentai',
              onLastItemBuild: () => next++),
        ]));
    expect(next, 1);
    expect(find.text('read'), findsNothing);
    final data = FavoriteData(
        key: 'nhentai',
        title: 'favorites',
        multiFolder: false,
        loadComic: (_, [folder]) async => Res([_comic('read')], subData: 1));
    await open(tester, NetworkFavoritePage(data));
    expect(find.text('read'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'narrow large-text controls save thresholds and roll back failures',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await open(
        tester, const SingleChildScrollView(child: ReadProgressFilterSetting()),
        fontScale: 1.6);
    await settleIo(tester, () async {
      tester
          .widget<SwitchListTile>(find.byType(SwitchListTile))
          .onChanged!(true);
      await DataMaintenance.waitForIdle();
    });
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(75);
    await tester.pump();
    await settleIo(tester, () async {
      tester.widget<Slider>(find.byType(Slider)).onChangeEnd!(75);
      await DataMaintenance.waitForIdle();
    });
    expect(filter.settings.threshold, 75);
    expect(find.text('75%'), findsOneWidget);
    await settleIo(tester, () async {
      await File('${root.path}/settings').delete();
      await Directory('${root.path}/settings').create();
      tester
          .widget<SwitchListTile>(find.byType(SwitchListTile))
          .onChanged!(false);
      await DataMaintenance.waitForIdle();
    });
    expect(find.text('无法保存进度筛选'), findsOneWidget);
    expect(filter.settings.enabled, isTrue);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);
    tester.view.physicalSize = const Size(640, 320);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

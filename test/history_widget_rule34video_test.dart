import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/reader/history_widget_reader.dart';

import 'rule34video_network_test.dart' show videoFixture;
import 'support/rule34video_player_fakes.dart' show fixtureVideo, waitFor;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HistoryManager history;
  late HistoryManager? oldHistory;
  late List<ComicSource> oldSources;
  late List<String> oldSettings;
  late ComicSource source;
  late HistoryWidgetIdentity identity;
  final sessions = <HistoryWidgetReadSession>[];

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('r34-widget-');
    App.dataPath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    oldHistory = HistoryManager.cache;
    oldSources = ComicSource.sources;
    oldSettings = List.of(appdata.settings);
    appdata.settings[45] = '';
    appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
    source = ComicSource.named(
        name: 'Rule34Video', key: rule34videoKey, filePath: 'built-in');
    ComicSource.sources = [source];
    history = HistoryManager.create();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history', importLegacy: false);
    await history.clearHistory();
    await history
        .addHistory(History.fromModel(model: fixtureVideo(), ep: 0, page: 0));
    identity =
        HistoryWidgetEntry.fromHistory(history.findSync(fixtureVideo().target)!)
            .identity;
  });
  tearDown(() {
    for (final session in sessions) {
      session.close();
    }
    sessions.clear();
    history.close();
    HistoryManager.cache = oldHistory;
    ComicSource.sources = oldSources;
    appdata.settings = oldSettings;
  });

  HistoryWidgetReader reader({
    Future<R34DownloadedVideo?> Function(String)? local,
    R34PageLoader? online,
  }) =>
      HistoryWidgetReader(
          loadChapters: (_, __) =>
              throw StateError('Video entered comic loader'),
          loadDownloadedVideo: local ?? (_) async => null,
          videoNetwork: (source) => Rule34VideoNetwork.forSource(source,
              pageLoader: online ?? (_, __) async => const Res(videoFixture)));

  Future<Res<HistoryWidgetReadSession>> prepare(HistoryWidgetReader reader,
      {bool Function()? current}) async {
    final result =
        await reader.prepare(identity, isCurrent: current ?? () => true);
    if (!result.error) sessions.add(result.data);
    return result;
  }

  test(
      'closed source keeps a bounded typed video snapshot with zero comic pages',
      () {
    ComicSource.sources = [];
    final snapshot = projectReadingHistoryWidget(history);
    final entry = snapshot.entries.single;
    expect(entry.identity.sourceKey, rule34videoKey);
    expect(entry.identity.videoId, '42/fixture');
    expect(entry.sourceName, 'Rule34Video');
    expect((entry.episode, entry.page), (0, 0));
    expect(
        HistoryWidgetSnapshot.decode(snapshot.encode()).entries.single.identity,
        entry.identity);
  });

  test('video identity rejects mismatched type, raw ID, URL and control data',
      () {
    for (final target in [
      '42/fixture',
      'https://rule34video.com/video/42/fixture/',
      'rule34video:42/',
      'rule34video:42/fixture\n'
    ]) {
      expect(
          () => HistoryWidgetIdentity(
              type: rule34videoKey.hashCode,
              target: target,
              sourceKey: rule34videoKey),
          throwsFormatException);
    }
    expect(
        () => HistoryWidgetIdentity(
            type: 123,
            target: 'rule34video:42/fixture',
            sourceKey: rule34videoKey),
        throwsFormatException);
    expect(
        () => HistoryWidgetIdentity(
            type: rule34videoKey.hashCode,
            target: 'rule34video:42/fixture',
            sourceKey: null),
        throwsFormatException);
  });

  test(
      'online video uses full decoded ID, not comic chapters or snapshot pages',
      () async {
    final urls = <String>[];
    final result = await prepare(reader(online: (url, _) async {
      urls.add(url);
      return const Res(videoFixture);
    }));
    expect(result.error, isFalse);
    expect(urls, ['https://rule34video.com/video/42/fixture/']);
    expect(result.data.video!.id, '42/fixture');
    expect(result.data.position(), isNull);
    expect(result.data.videoNetwork!.isAvailable, isTrue);
  });

  test('disabled source resumes downloaded metadata without a network loader',
      () async {
    ComicSource.sources = [];
    var id = '';
    final local = R34DownloadedVideo(fixtureVideo(), '720p', 123);
    final result = await prepare(reader(
        local: (value) async {
          id = value;
          return local;
        },
        online: (_, __) => throw StateError('Unexpected network')));
    expect(result.error, isFalse);
    expect(id, '42/fixture');
    expect(result.data.videoNetwork, isNull);
    expect(result.data.downloadedVideo, same(local));
    expect(result.data.isCurrent, isTrue);
    ComicSource.sources = [source];
    expect(result.data.isCurrent, isFalse);
  });

  test('missing disabled download and wrong numeric identity fail closed',
      () async {
    ComicSource.sources = [];
    expect((await prepare(reader())).error, isTrue);
    final other =
        R34Video(id: '43/other', title: 'Other', poster: '', sources: []);
    expect(
        (await prepare(reader(
                local: (_) async => R34DownloadedVideo(other, '720p', 1))))
            .error,
        isTrue);
  });

  test(
      'online failure may fall back to existing download, never to comic pages',
      () async {
    final local = R34DownloadedVideo(fixtureVideo(), '720p', 123);
    final result = await prepare(reader(
        local: (_) async => local,
        online: (_, __) async => const Res.error('Offline')));
    expect(result.error, isFalse);
    expect(result.data.video, same(local.video));
    source.invalidateRequests();
    expect(result.data.isCurrent, isFalse);
  });

  for (final change in ['replace', 'epoch', 'delete', 'click']) {
    test('pending video rejects a late response after $change', () async {
      final pending = Completer<Res<String>>();
      var started = false, current = true;
      final loading = prepare(reader(online: (_, __) {
        started = true;
        return pending.future;
      }), current: () => current);
      await waitFor(() => started);
      switch (change) {
        case 'replace':
          ComicSource.sources = [
            ComicSource.named(
                name: 'Replacement', key: rule34videoKey, filePath: '')
          ];
        case 'epoch':
          source.invalidateRequests();
        case 'delete':
          await history.clearHistory();
          await history.addHistory(
              History.fromModel(model: fixtureVideo(), ep: 0, page: 0));
        case 'click':
          current = false;
      }
      pending.complete(const Res(videoFixture));
      expect((await loading).error, isTrue);
    });
  }
}

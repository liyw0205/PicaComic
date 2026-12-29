import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/pages/video_detail_shell.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/jable/models.dart';

class _Related {
  const _Related(this.name);
  final String name;
}

class _Video with HistoryMixin {
  _Video({required this.id, this.title = 'Fixture', this.tags = const []});

  @override
  final String id;
  final String title;
  final List<String> tags;
  @override
  String get target => 'jable:$id';
  @override
  HistoryType get historyType => const HistoryType(104);
  @override
  Map<String, String> get imageHeaders => const {};
  @override
  String get publicUrl => 'https://fixture.test/$id';
  @override
  String get sourceKey => 'jable';
  @override
  VideoTimeline? get timeline => null;
  @override
  List<VideoStream> get sources => const [
        VideoStream('1080p', 'https://fixture.test/a.m3u8')
      ];
  @override
  String get cover => '';
  @override
  String? get subTitle => null;
}

class _Adapter extends VideoDetailAdapter<_Video, _Related> {
  _Adapter({required this.results, this.onLoad});

  final List<Res<_Video>> results;
  final void Function(String)? onLoad;
  int calls = 0;
  int favoriteCalls = 0;
  int playerCalls = 0;
  int tagCalls = 0;
  bool lastFavorite = false;

  @override
  String get sourceName => 'Fixture';
  @override
  String get sourceKey => 'jable';
  @override
  String get downloadIdPrefix => 'jable';
  @override
  String get appBarTitle => 'Fixture';
  @override
  String get logName => 'Fixture';
  @override
  Map<String, String> get imageHeaders => const {};

  @override
  Future<Res<_Video>> load(String id, CancelToken token) async {
    onLoad?.call(id);
    final result = results[calls.clamp(0, results.length - 1)];
    calls++;
    return result;
  }

  @override
  String idOf(_Video data) => data.id;
  @override
  String titleOf(_Video data) => data.title;
  @override
  String? coverOf(_Video data, String? fallbackCover) => null;
  @override
  String? subTitleOf(_Video data) => null;
  @override
  String urlOf(_Video data) => data.publicUrl;
  @override
  Map<String, List<String>>? tagsOf(_Video data) =>
      data.tags.isEmpty ? null : {'标签': data.tags};
  @override
  List<_Related> relatedOf(_Video data) =>
      const [_Related('a'), _Related('b')];
  @override
  bool hasPlayableSources(_Video data) => data.sources.isNotEmpty;
  @override
  String relatedSectionTitle() => '相关推荐';
  @override
  Widget buildRelatedTile(_Related item) => Text('related-${item.name}');
  @override
  Widget? recommendationBuilder(_Video data, BuildContext context) =>
      SliverToBoxAdapter(child: Text('related-${relatedOf(data).first.name}'));

  @override
  void onTagTap(_Video data, String value, String key) => tagCalls++;
  @override
  void openFavoritePanel(
      BuildContext context, _Video data, void Function(bool) updateFavorite) {
    favoriteCalls++;
    lastFavorite = !lastFavorite;
    updateFavorite(lastFavorite);
  }

  @override
  bool isDownloaded(String downloadId) => false;
  @override
  bool isDownloading(String downloadId) => false;
  @override
  bool enqueueDownload(_Video data) {
    return true;
  }

  @override
  FavoriteItem toFavoriteItem(_Video data) =>
      FavoriteItem.fromBaseComic(JableVideoBrief(
          title: data.title, cover: '', id: data.id));
  @override
  Future<void> openPlayer(BuildContext context, _Video data) async {
    playerCalls++;
  }
}

Widget _wrap(Widget child) => MaterialApp(
    navigatorKey: App.mainNavigatorKey, home: child);

void main() {
  late GlobalKey<NavigatorState>? previousNavigator;
  setUp(() {
    try {
      AppTranslation.translations = const {};
    } on Error {
      // Translations initialized by another test in the same isolate.
    }
    previousNavigator = App.mainNavigatorKey;
    App.mainNavigatorKey = App.navigatorKey;
  });
  tearDown(() => App.mainNavigatorKey = previousNavigator);

  testWidgets('shell shows error and retry then success', (tester) async {
    final gate = Completer<void>();
    final adapter = _Adapter(results: [
      const Res.error('源暂不可用，请重试'),
      Res(_Video(id: 'v1', tags: const ['tag1'])),
    ], onLoad: (_) => gate.future);
    await tester.pumpWidget(_wrap(VideoDetailShellPage<_Video, _Related>(
        id: 'v1', adapter: adapter)));
    await tester.pump();
    expect(find.text('Fixture'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(NetworkError), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(adapter.calls, 2);
    expect(find.text('Fixture'), findsWidgets);
  });

  testWidgets('shell delegates favorite, tag, play and download callbacks',
      (tester) async {
    final adapter = _Adapter(results: [Res(_Video(id: 'v2', tags: const ['t']))]);
    await tester.pumpWidget(_wrap(VideoDetailShellPage<_Video, _Related>(
        id: 'v2', adapter: adapter)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('jable-detail-play')));
    await tester.pumpAndSettle();
    expect(adapter.playerCalls, 1);
    await tester.tap(find.byKey(const Key('jable-detail-favorite')));
    await tester.pumpAndSettle();
    expect(adapter.favoriteCalls, 1);
    expect(adapter.lastFavorite, isTrue);
    adapter.onTagTap(_Video(id: 'v2'), 't', '标签');
    expect(adapter.tagCalls, 1);
  });

  testWidgets('shell shows actionable wait message for rate-limited failures',
      (tester) async {
    final adapter = _Adapter(results: [
      Res.error('请求过于频繁，请 5 秒后重试',
          errorCause: SourceNetworkException(
              kind: SourceNetworkErrorKind.rateLimited,
              sourceKey: 'jable',
              statusCode: 429,
              retryAfter: const Duration(seconds: 5),
              message: 'fixture')),
      Res(_Video(id: 'v3', tags: const ['tag1'])),
    ]);
    await tester.pumpWidget(_wrap(VideoDetailShellPage<_Video, _Related>(
        id: 'v3', adapter: adapter)));
    await tester.pumpAndSettle();
    expect(find.textContaining('请求过于频繁，请 5 秒后重试'), findsWidgets);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(adapter.calls, 2);
  });


}

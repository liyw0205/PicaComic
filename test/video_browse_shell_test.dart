import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/video_browse_shell.dart';
import 'package:pica_comic/tools/translations.dart';

class _Adapter extends VideoBrowseAdapter<JableVideoBrief> {
  _Adapter(
      {this.available = true,
      this.items = const [],
      this.fail = false,
      this.failure,
      this.onLoad});

  bool available;
  List<JableVideoBrief> items;
  bool fail;
  Res<List<JableVideoBrief>>? failure;
  void Function(int page, CancelToken token)? onLoad;
  int calls = 0;
  int refreshHooks = 0;
  int? lastPage;

  @override
  void onRefresh() => refreshHooks++;

  @override
  String get sourceLabel => 'Jable';
  @override
  String get refreshTag => 'Jable';
  @override
  bool isAvailable() => available;
  @override
  Listenable? get availabilityChanges => null;
  @override
  String unavailableMessage() => '漫画源已关闭或已变更';
  @override
  Map<String, String> get imageHeaders => const {};
  @override
  Widget? sectionBar(void Function() setState) => null;
  @override
  Future<Res<List<JableVideoBrief>>> load(int page, CancelToken token) async {
    calls++;
    lastPage = page;
    onLoad?.call(page, token);
    if (fail) return failure ?? const Res.error('加载失败');
    return Res(items);
  }
  @override
  bool visible(JableVideoBrief item) => visibleVideoTile(item);
  @override
  String identity(JableVideoBrief item) => item.id;
  @override
  String? durationLabel(JableVideoBrief item) => item.duration;
  @override
  String subtitle(JableVideoBrief item) =>
      videoTileMeta(item.duration, item.info);
  @override
  Widget buildTile(JableVideoBrief item, BuildContext context,
          void Function()? onOpen,
          List<ComicTileMenuOption>? addonMenuOptions) =>
      VideoLandscapeTile<JableVideoBrief>(
        video: item,
        headers: imageHeaders,
        durationLabel: durationLabel(item),
        subtitle: subtitle(item),
        sourceLabel: sourceLabel,
        isAvailable: isAvailable(),
        onOpen: onOpen,
        onDefaultOpen: () {},
        addonMenuOptions: addonMenuOptions,
      );
}

Widget _wrap(Widget child) => MaterialApp(home: child);

void main() {
  setUp(() {
    try {
      AppTranslation.translations = const {};
    } on Error {
      // Already initialized in this isolate.
    }
  });

  testWidgets('browse shell shows unavailable state when source disabled',
      (tester) async {
    final adapter = _Adapter(available: false);
    await tester.pumpWidget(_wrap(VideoBrowseShell<JableVideoBrief>(
        adapter: adapter, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(find.text('漫画源已关闭或已变更'), findsOneWidget);
    expect(adapter.calls, 0);
  });

  testWidgets('browse shell loads, shows error retry and dispatches tap',
      (tester) async {
    final adapter = _Adapter(
      fail: true,
      items: [
        const JableVideoBrief(
            title: 'Fixture Video',
            cover: '',
            id: 'v1',
            duration: '10:00')
      ],
    );
    await tester.pumpWidget(_wrap(VideoBrowseShell<JableVideoBrief>(
        adapter: adapter, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    adapter.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(adapter.calls, 2);
    expect(adapter.lastPage, 1);
    expect(find.text('Fixture Video'), findsOneWidget);
    expect(find.text('10:00'), findsWidgets);
  });

  testWidgets('browse shell refreshes grid and preserves state on challenge',
      (tester) async {
    final tokens = <CancelToken>[];
    final adapter = _Adapter(items: [
      const JableVideoBrief(
          title: 'Fixture Video', cover: '', id: 'v1', duration: '10:00')
    ], onLoad: (_, token) {
      tokens.add(token);
    });
    await tester.pumpWidget(_wrap(VideoBrowseShell<JableVideoBrief>(
        adapter: adapter, onOpenVideo: (_, __) {})));
    await tester.pumpAndSettle();
    expect(adapter.calls, 1);
    expect(find.text('Fixture Video'), findsOneWidget);

    // Refresh after a favorite change restarts the grid from page 1.
    StateController.find<SimpleController>(tag: adapter.refreshTag).refresh();
    await tester.pumpAndSettle();
    expect(adapter.calls, 2);
    expect(adapter.refreshHooks, 1);
    expect(adapter.lastPage, 1);
    expect(find.text('Fixture Video'), findsOneWidget);

    // Challenge/login-expired failure keeps the existing grid and shows a
    // retryable inline error without clearing loaded items.
    adapter.fail = true;
    adapter.failure = const Res.error('Login expired');
    StateController.find<SimpleController>(tag: adapter.refreshTag).refresh();
    await tester.pumpAndSettle();
    expect(adapter.calls, 3);
    expect(adapter.refreshHooks, 2);
    expect(find.text('Fixture Video'), findsOneWidget);
    expect(find.byType(InlineError), findsOneWidget);
    expect(find.byKey(const Key('r34-retry')), findsOneWidget);
    adapter.fail = false;
    await tester.tap(find.byKey(const Key('r34-retry')));
    await tester.pumpAndSettle();
    expect(adapter.calls, 4);
    expect(find.byType(InlineError), findsNothing);
  });
}

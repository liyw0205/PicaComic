import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

class _RecordingAppdata extends Appdata {
  int saves = 0;

  @override
  Future<void> updateSettings([bool syncData = true]) async {
    saves++;
  }
}

void main() {
  late Appdata previousAppdata;
  late List<String> oldSettings;
  late _RecordingAppdata data;

  setUp(() {
    previousAppdata = appdata;
    data = _RecordingAppdata();
    appdata = data;
    oldSettings = List.of(appdata.settings);
  });

  tearDown(() {
    appdata = previousAppdata;
    previousAppdata.settings = oldSettings;
  });

  SliverConstraints constraints(double width) => SliverConstraints(
        axisDirection: AxisDirection.down,
        growthDirection: GrowthDirection.forward,
        userScrollDirection: ScrollDirection.idle,
        scrollOffset: 0,
        precedingScrollExtent: 0,
        overlap: 0,
        remainingPaintExtent: 600,
        crossAxisExtent: width,
        crossAxisDirection: AxisDirection.right,
        viewportMainAxisExtent: 600,
        remainingCacheExtent: 600,
        cacheOrigin: 0,
      );

  Widget sliderUnderTest({double textScale = 1}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: SliderSettingWithAppdata(
              title: "视频列表每行数量",
              settingsIndex: videoListColumnsSettingIndex,
              min: 1,
              max: 3,
              defaultValue: 2,
              valueMapper: parseVideoListColumns,
              settingEncoder: (value) => (value - 1).toString(),
              labelBuilder: (value) => "$value 列",
              icon: const Icon(Icons.video_library_outlined),
            ),
          ),
        ),
      );

  test('default video list setting shows two columns', () {
    expect(appdata.settings[videoListColumnsSettingIndex], '1');
    expect(videoListColumns(), 2);
    final layout = SliverGridDelegateWithComics.forSource('hanime')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(layout.crossAxisCount, 2);
  });

  test('video list setting encodes one two and three columns', () {
    for (final entry in {'0': 1, '1': 2, '2': 3}.entries) {
      appdata.settings[videoListColumnsSettingIndex] = entry.key;
      expect(videoListColumns(), entry.value,
          reason: 'setting ${entry.key}');
    }
  });

  test('video list setting falls back to two columns for invalid values', () {
    for (final raw in ['', '3', '-1', 'abc', '1.5', ' 1']) {
      appdata.settings[videoListColumnsSettingIndex] = raw;
      expect(videoListColumns(), 2, reason: 'setting "$raw"');
    }
    expect(parseVideoListColumns(null), 2);
  });

  test('missing video list setting falls back to two columns', () {
    appdata.settings.removeRange(
        videoListColumnsSettingIndex, appdata.settings.length);
    expect(videoListColumns(), 2);
  });

  test('switching to one and three per row changes video source grids', () {
    appdata.settings[videoListColumnsSettingIndex] = '0';
    expect(videoListColumns(), 1);
    var layout = SliverGridDelegateWithComics.forSource('hanime')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(layout.crossAxisCount, 1);
    expect(layout.childCrossAxisExtent, 360);

    appdata.settings[videoListColumnsSettingIndex] = '2';
    expect(videoListColumns(), 3);
    layout = SliverGridDelegateWithComics.forSource('hanime')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(layout.crossAxisCount, 3);
    expect(layout.childCrossAxisExtent, closeTo((360 - 32) / 3, 0.001));
  });

  test('comic grids are unaffected by video list setting', () {
    appdata.settings[44] = '0,1.0';
    final before = SliverGridDelegateWithComics.forSource('ehentai')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    appdata.settings[videoListColumnsSettingIndex] = '0';
    var after = SliverGridDelegateWithComics.forSource('ehentai')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(after.crossAxisCount, before.crossAxisCount);
    expect(after.childCrossAxisExtent, before.childCrossAxisExtent);
    appdata.settings[videoListColumnsSettingIndex] = '2';
    after = SliverGridDelegateWithComics.forSource('ehentai')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(after.crossAxisCount, before.crossAxisCount);
    expect(after.childCrossAxisExtent, before.childCrossAxisExtent);
  });

  test('schema accepts zero one and two and rejects other values', () {
    final defaults = Appdata().settings;
    expect(defaults[videoListColumnsSettingIndex], '1');
    for (final value in ['0', '1', '2']) {
      final candidate = List<String>.from(defaults);
      candidate[videoListColumnsSettingIndex] = value;
      expect(
          SettingsSchema.decode(candidate, defaults)[
              videoListColumnsSettingIndex],
          value);
    }
    for (final value in ['3', '-1', '', 'abc']) {
      final invalid = List<String>.from(defaults);
      invalid[videoListColumnsSettingIndex] = value;
      expect(
          SettingsSchema.decode(
              invalid, defaults)[videoListColumnsSettingIndex],
          '1',
          reason: 'schema value "$value"');
    }
  });

  testWidgets('slider previews while dragging and writes on release',
      (tester) async {
    await tester.pumpWidget(sliderUnderTest());
    expect(find.text('2 列'), findsOneWidget);

    final slider = find.byType(Slider);
    final rect = tester.getRect(slider);
    final gesture = await tester.startGesture(rect.center);
    await tester.pump();
    await gesture.moveTo(Offset(rect.right - 4, rect.center.dy));
    await tester.pump();

    expect(find.text('3 列'), findsOneWidget);
    expect(appdata.settings[videoListColumnsSettingIndex], '1');
    expect(data.saves, 0);

    await gesture.up();
    await tester.pump();

    expect(appdata.settings[videoListColumnsSettingIndex], '2');
    expect(data.saves, 1);
    expect(videoListColumns(), 3);
  });

  testWidgets('slider reflects existing setting and fits narrow large text',
      (tester) async {
    appdata.settings[videoListColumnsSettingIndex] = '0';
    tester.view.physicalSize = const Size(280, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(sliderUnderTest(textScale: 2));
    expect(find.text('1 列'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.byType(Slider));
    expect(node.label, contains('视频列表每行数量'));
    expect(node.value, contains('1 列'));
    semantics.dispose();
  });
}

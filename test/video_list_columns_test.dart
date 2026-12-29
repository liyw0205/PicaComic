import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/settings_schema.dart';

void main() {
  late List<String> oldSettings;

  setUp(() {
    oldSettings = List.of(appdata.settings);
  });

  tearDown(() {
    appdata.settings = oldSettings;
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

  test('default video list setting shows two columns', () {
    expect(appdata.settings[videoListColumnsSettingIndex], '1');
    expect(videoListColumns(), 2);
    final layout = SliverGridDelegateWithComics.forSource('hanime')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(layout.crossAxisCount, 2);
  });

  test('switching to one per row uses single column for video source grids',
      () {
    appdata.settings[videoListColumnsSettingIndex] = '0';
    expect(videoListColumns(), 1);
    final layout = SliverGridDelegateWithComics.forSource('hanime')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(layout.crossAxisCount, 1);
    expect(layout.childCrossAxisExtent, 360);
  });

  test('comic grids are unaffected by video list setting', () {
    appdata.settings[44] = '0,1.0';
    final before = SliverGridDelegateWithComics.forSource('ehentai')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    appdata.settings[videoListColumnsSettingIndex] = '0';
    final after = SliverGridDelegateWithComics.forSource('ehentai')
        .getLayout(constraints(360)) as SliverGridRegularTileLayout;
    expect(after.crossAxisCount, before.crossAxisCount);
    expect(after.childCrossAxisExtent, before.childCrossAxisExtent);
  });

  test('schema validates video list setting and falls back to default', () {
    final defaults = Appdata().settings;
    expect(defaults[videoListColumnsSettingIndex], '1');
    final invalid = List<String>.from(defaults);
    invalid[videoListColumnsSettingIndex] = '2';
    expect(
        SettingsSchema.decode(invalid, defaults)[videoListColumnsSettingIndex],
        '1');
    final single = List<String>.from(defaults);
    single[videoListColumnsSettingIndex] = '0';
    expect(
        SettingsSchema.decode(single, defaults)[videoListColumnsSettingIndex],
        '0');
  });
}

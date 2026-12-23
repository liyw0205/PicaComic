import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/picacg.dart' as pica_source;
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/picacg_network/methods.dart' as pica_network;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('source-order-');
    App.dataPath = App.cachePath = root.path;
  });
  tearDownAll(() => root.delete(recursive: true));
  setUp(() async {
    for (final entry in root.listSync()) {
      await entry.delete(recursive: true);
    }
    SharedPreferences.setMockInitialValues({});
  });

  test('PicaCG catalog requests require login and do not reach the network',
      () async {
    final savedData = Map<String, dynamic>.from(pica_source.picacg.data);
    pica_source.picacg.data.clear();
    addTearDown(() {
      pica_source.picacg.data
        ..clear()
        ..addAll(savedData);
    });

    var networkFactoryCalls = 0;
    final network = pica_network.PicacgNetwork.forTesting(
      cachedNetworkFactory: () {
        networkFactoryCalls++;
        throw StateError('guest request reached the network');
      },
    );
    final results = await Future.wait([
      network.getLatest(1),
      network.getRandomComics(),
    ]);

    expect(results.every((result) => result.errorMessage == '未登录'), isTrue);
    expect(networkFactoryCalls, 0);
  });

  test('built-in display order is swapped without changing settings slots', () {
    expect(builtInSources, [
      'nhentai',
      'ehentai',
      'jm',
      'hitomi',
      'htmanga',
      'picacg',
      'hanime',
      'rule34video',
      'iwara',
      'missav',
      'jable',
    ]);
    expect(ComicSource.builtIn.map((source) => source.key), builtInSources);

    final previous = appdata;
    final testData = Appdata()..settings[82] = '100000';
    appdata = testData;
    addTearDown(() => appdata = previous);

    expect(appdata.appSettings.isComicSourceEnabled('picacg'), isTrue);
    expect(appdata.appSettings.isComicSourceEnabled('nhentai'), isFalse);
    appdata.appSettings.setComicSourceEnabled('nhentai', true);
    appdata.appSettings.setComicSourceEnabled('picacg', false);
    expect(appdata.settings[82], '000001');
  });

  test('legacy source tab orders migrate once and preserve enabled flags',
      () async {
    final legacySettings = Appdata().settings.take(103).toList();
    legacySettings[67] = 'picacg,ehentai,jm,htmanga,nhentai';
    legacySettings[68] = 'picacg,ehentai,jm,htmanga,nhentai';
    legacySettings[77] = 'picacg,Eh主页,Eh热门,禁漫主页,禁漫最新,hitomi,绅士漫画,nhentai';
    legacySettings[82] = '100000';
    await File('${root.path}/settings')
        .writeAsString(jsonEncode(legacySettings));

    final previous = appdata;
    final loaded = Appdata();
    appdata = loaded;
    addTearDown(() => appdata = previous);
    await loaded.readSettings(await SharedPreferences.getInstance());

    expect(loaded.settings[67], 'nhentai,ehentai,jm,htmanga,picacg');
    expect(loaded.settings[68], 'nhentai,ehentai,jm,htmanga,picacg');
    expect(
        loaded.settings[77], 'nhentai,Eh主页,Eh热门,禁漫主页,禁漫最新,hitomi,绅士漫画,picacg');
    expect(loaded.settings[82], '100000');
    expect(loaded.appSettings.isComicSourceEnabled('picacg'), isTrue);
    expect(loaded.appSettings.isComicSourceEnabled('nhentai'), isFalse);
    expect(loaded.settings[103], '1');

    final reloaded = Appdata();
    appdata = reloaded;
    await reloaded.readSettings(await SharedPreferences.getInstance());
    expect(reloaded.settings[67], 'nhentai,ehentai,jm,htmanga,picacg');
  });

  test('old imports swap only visible source positions and migrate once',
      () async {
    final previous = appdata;
    appdata = Appdata();
    addTearDown(() => appdata = previous);
    final legacy = Appdata().settings.take(103).toList();
    legacy[67] = 'custom,picacg,jm,nhentai,ehentai';
    legacy[68] = 'picacg,jm';
    legacy[77] = 'custom,nhentai,Eh主页,picacg';
    legacy[82] = '100000';

    await appdata.readDataFromJson({'settings': legacy}, persist: false);
    expect(appdata.settings[67], 'custom,nhentai,jm,picacg,ehentai');
    expect(appdata.settings[68], 'picacg,jm');
    expect(appdata.settings[77], 'custom,picacg,Eh主页,nhentai');
    expect(appdata.settings[82], '100000');
    expect(appdata.settings[103], '1');

    final exported = appdata.toJson();
    await appdata.readDataFromJson(exported, persist: false);
    expect(appdata.settings[67], 'custom,nhentai,jm,picacg,ehentai');
  });

  test('fresh installs and short old settings retain the new defaults',
      () async {
    final fresh = Appdata();
    await fresh.readSettings(await SharedPreferences.getInstance());
    expect(fresh.settings[67], 'nhentai,ehentai,jm,htmanga,picacg');
    expect(fresh.settings[77].split(',').first, 'nhentai');
    expect(fresh.settings[103], '1');

    final short = Appdata().settings.take(40).toList();
    await File('${root.path}/settings').writeAsString(jsonEncode(short));
    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[67], fresh.settings[67]);
    expect(loaded.settings[77], fresh.settings[77]);
    expect(loaded.settings[103], '1');
  });

  test('shared preferences and backup recovery migrate legacy orders',
      () async {
    final legacy = Appdata().settings.take(103).toList();
    legacy[67] = legacy[68] = 'picacg,ehentai,jm,htmanga,nhentai';
    legacy[77] = 'picacg,nhentai';
    SharedPreferences.setMockInitialValues({'settings': legacy});
    final loaded = Appdata();
    await loaded.readSettings(await SharedPreferences.getInstance());
    expect(loaded.settings[77], 'nhentai,picacg');

    await File('${root.path}/settings').writeAsString('invalid');
    await File('${root.path}/settings.bak').writeAsString(jsonEncode(legacy));
    final recovered = Appdata();
    await recovered.readSettings(await SharedPreferences.getInstance());
    expect(recovered.settings[67], 'nhentai,ehentai,jm,htmanga,picacg');
    expect(recovered.settings[77], 'nhentai,picacg');
    expect(jsonDecode(await File('${root.path}/settings').readAsString())[103],
        '1');
  });
}

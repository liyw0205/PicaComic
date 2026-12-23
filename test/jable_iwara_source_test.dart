import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/iwara.dart';
import 'package:pica_comic/comic_source/built_in/jable.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/comic_source/contract.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'package:pica_comic/foundation/source_ids.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';

class _SettingsData extends Appdata {
  @override
  Future<void> updateSettings([bool syncData = true]) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Appdata oldData;
  late List<ComicSource> oldSources;

  setUp(() {
    oldData = appdata;
    oldSources = ComicSource.sources;
    appdata = _SettingsData()..settings[82] = '000000';
    ComicSource.sources = [];
  });
  tearDown(() {
    jable.invalidateRequests();
    iwara.invalidateRequests();
    appdata = oldData;
    ComicSource.sources = oldSources;
  });

  test('both sources are registered as built-in video entries', () {
    expect(ComicSource.builtIn, contains(jable));
    expect(ComicSource.builtIn, contains(iwara));
    for (final source in [jable, iwara]) {
      expect(source.isBuiltIn, isTrue);
      expect(source.loadComicInfo, isNull);
      expect(source.loadComicPages, isNull);
      expect(source.searchPageData?.loadPage, isNotNull);
      expect(source.searchPageData?.createSession, isNotNull);
      expect(ComicSourceContract.validateDefinition(source), isEmpty);
      expect(builtInSources, contains(source.key));
      expect(videoSourceKeys, contains(source.key));
      expect(stableSourceId(source.key), isNotNull);
    }
  });

  test('sources stay disabled by default and never reuse the legacy flags',
      () {
    final defaults = Appdata().settings;
    expect(appdata.appSettings.isComicSourceEnabled(jableKey), isFalse);
    expect(appdata.appSettings.isComicSourceEnabled(iwaraKey), isFalse);
    expect(defaults[jableEnabledSettingIndex], '0');
    expect(defaults[iwaraEnabledSettingIndex], '0');
    expect(defaults[82].length, 6);
    appdata.appSettings.setComicSourceEnabled(jableKey, true);
    appdata.appSettings.setComicSourceEnabled(iwaraKey, true);
    expect(appdata.appSettings.isComicSourceEnabled(jableKey), isTrue);
    expect(appdata.appSettings.isComicSourceEnabled(iwaraKey), isTrue);
    expect(appdata.appSettings.explorePages, contains('Jable'));
    expect(appdata.appSettings.explorePages, contains('Iwara'));
    expect(appdata.settings[82], '000000');
  });

  test('enable flags validate through the settings schema', () {
    final defaults = Appdata().settings;
    for (final index in [jableEnabledSettingIndex, iwaraEnabledSettingIndex]) {
      final invalid = List.of(defaults)..[index] = 'yes';
      expect(SettingsSchema.decode(invalid, defaults)[index], '0');
      expect(() => SettingsSchema.decode(invalid, defaults, strict: true),
          throwsFormatException);
    }
  });

  test('stable ids resolve back to the new source keys', () {
    expect(sourceKeyForId(jableSourceId), jableKey);
    expect(sourceKeyForId(iwaraSourceId), iwaraKey);
    expect(sourceIdMatches(jableSourceId, jableKey), isTrue);
    expect(sourceIdMatches(iwaraSourceId, iwaraKey), isTrue);
  });

  test('listing and search URLs use the documented query shape', () {
    final list = IwaraNetwork.listUri(2, IwaraSort.views);
    expect(list.path, '/videos');
    expect(list.queryParameters['page'], '1');
    expect(list.queryParameters['sort'], 'views');
    expect(list.queryParameters['rating'], 'all');
    final search = IwaraNetwork.searchUri('two words', 1, IwaraSearchSort.likes);
    expect(search.path, '/search');
    expect(search.queryParameters['type'], 'videos');
    expect(search.queryParameters['query'], 'two words');
    expect(search.queryParameters['page'], '0');
    expect(() => IwaraNetwork.searchUri('   ', 1, IwaraSearchSort.date),
        throwsArgumentError);

    expect(JableNetwork.listUri('/hot/', 3).toString(),
        '$jableBaseUrl/hot/3/');
    expect(JableNetwork.listUri('/hot/', 1).toString(), '$jableBaseUrl/hot/');
    expect(JableNetwork.searchUri('a b', 2).toString(),
        '$jableBaseUrl/search/a%20b/2/');
  });

  test('network layers reject invalid identities before any request', () async {
    var requested = 0;
    final iwaraClient = IwaraNetwork.withLoader((uri, headers, token) async {
      requested++;
      return const Res('');
    });
    expect((await iwaraClient.getVideo('bad id')).error, isTrue);
    expect(requested, 0);

    final jableClient = JableNetwork.withLoader((uri, token) async {
      requested++;
      return const Res('');
    });
    expect((await jableClient.getVideo('bad/id')).error, isTrue);
    expect(requested, 0);
    expect(jableClient.acceptsVideoId('ABC-123'), isTrue);
    expect(jableClient.playbackIdentity('ABC-123'), 'abc-123');
  });

  test('Iwara detail surfaces documented API errors as readable messages',
      () async {
    final client = IwaraNetwork.withLoader((uri, headers, token) async {
      if (uri.path == '/video/k2ayoueezfkx6gvq') {
        return const Res('{"message": "errors.privateVideo"}');
      }
      return const Res('');
    });
    final result = await client.getVideo('k2ayoueezfkx6gvq');
    expect(result.error, isTrue);
    expect(result.errorMessage, contains('私密'));
  });

  test('Iwara list preserves CloudflareException for the shared retry UI',
      () async {
    final client = IwaraNetwork.withLoader((uri, headers, token) async =>
        Res.error(const CloudflareException(
                'https://www.iwara.tv/')
            .toString()));
    final result = await client.getList(1);
    expect(result.error, isTrue);
    expect(result.errorMessage, contains('CloudflareException:'));
  });

  test('Iwara detail requests the signed file URL with an X-Version header',
      () async {
    final calls = <(Uri, Map<String, String>)>[];
    final client = IwaraNetwork.withLoader((uri, headers, token) async {
      calls.add((uri, headers));
      if (uri.path == '/video/k2ayoueezfkx6gvq') {
        return const Res(
            '{"id":"k2ayoueezfkx6gvq","title":"Fixture","file":{"id":"fid","duration":60},'
            '"fileUrl":"https://filesq.iwara.tv/file/fid?expires=123"}');
      }
      if (uri.host == 'filesq.iwara.tv') {
        return const Res(
            '[{"name":"Source","src":{"view":"https://files.iwara.tv/v/a.mp4"}}]');
      }
      return const Res('{"results":[]}');
    });
    final result = await client.getVideo('k2ayoueezfkx6gvq');
    expect(result.error, isFalse);
    expect(result.data.title, 'Fixture');
    expect(result.data.sources.single.url, 'https://files.iwara.tv/v/a.mp4');
    expect(calls[0].$2['X-Site'], iwaraSiteHost);
    expect(calls[1].$1.host, 'filesq.iwara.tv');
    expect(RegExp(r'^[0-9a-f]{40}$').hasMatch(calls[1].$2['X-Version']!), isTrue);
  });

  test('Jable listing surfaces a parse failure instead of an empty page',
      () async {
    final client = JableNetwork.withLoader(
        (uri, token) async => const Res('<html><body>blocked</body></html>'));
    final result = await client.getList(JableNetwork.hotPath, 1);
    expect(result.error, isTrue);
    expect(result.errorMessage, contains('页面数据异常'));
  });
}

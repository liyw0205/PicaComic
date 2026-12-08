import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_requests.dart';
import 'package:pica_comic/foundation/secret_store.dart';

class _Provider implements HttpClientAdapter {
  final calls = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    calls.add(options);
    return ResponseBody.fromString('{"translations":["Translated"]}', 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const oldSource = '''
    function translate({texts, provider}) {
      return {texts:texts.map(() => 'old:' + provider.key)};
    }
  ''';
  const newSource = '''
    function translate({texts, provider}) {
      return {texts:texts.map(() => 'new:' + provider.key)};
    }
  ''';
  const original = TranslationConfig(
      'https://fixture.example/api', '', 'fixture-A', 'English',
      service: TranslationService.script, script: oldSource, profileId: 'A');
  setUp(() => SecretStoreRegistry.configure(MemorySecretStore()));

  test(
      'script configuration round-trips source identity in the existing secure value',
      () async {
    expect(original.valid, isTrue);
    expect(original.endpoint!.path, '/api');
    await original.save();
    final saved = (await TranslationConfig.load())!;
    expect(saved.service, TranslationService.script);
    expect(saved.script, oldSource);
    expect(saved.scriptDigest, original.scriptDigest);
    expect(
        saved.withKey('rotated').forTarget('日本語').withProfile('B').scriptDigest,
        original.scriptDigest);
    expect(await saved.listModels(), isEmpty);
    expect(
        const TranslationConfig('https://fixture.example', '', '', 'English',
                service: TranslationService.script)
            .valid,
        isFalse);
  });

  test(
      'unknown type altered source hash and total profile capacity fail closed',
      () {
    final encoded = original.toJson();
    for (final value in [
      {...encoded, 'service': 'unknown-script'},
      {...encoded, 'script': null},
      {
        ...encoded,
        'script': {...original.scriptDefinition!.toJson(), 'digest': '0' * 64}
      },
    ]) {
      expect(() => TranslationConfig.fromJson(value), throwsFormatException);
    }
    final profiles = TranslationProfiles('a', [
      for (final id in ['a', 'b', 'c'])
        TranslationProfile(
            id,
            id,
            TranslationConfig(original.base, '', '', 'English',
                service: TranslationService.script, script: '//${'x' * 50000}'))
    ]);
    expect(profiles.valid, isFalse);
    expect(() => TranslationProfiles.decode(jsonEncode(profiles.toJson())),
        throwsFormatException);
  });

  test(
      'old task uses its exact source snapshot and only its selected profile Key',
      () async {
    final current = TranslationConfig(
        original.base, '', 'fixture-current-A', 'English',
        service: TranslationService.script, script: newSource);
    final profiles = TranslationProfiles('B', [
      TranslationProfile('A', 'A', current),
      TranslationProfile('B', 'B', original.withKey('fixture-B'))
    ]);
    final task = <String, dynamic>{
      'profile': 'A',
      'base': original.base,
      'model': '',
      'target': 'English',
      'service': 'script',
      'script': original.scriptDefinition!.toJson(),
    };
    final resolved = profiles.forTask(task)!;
    expect(resolved.scriptDigest, original.scriptDigest);
    expect(resolved.script, oldSource);
    expect(resolved.key, 'fixture-current-A');
    expect(
        await resolved.translate(['Line'],
            client: Dio(), requests: TranslationRequests()),
        ['old:fixture-current-A']);
    expect(profiles.forTask({...task, 'profile': 'missing'}), isNull);
    expect(
        profiles.forTask({...task, 'base': 'https://changed.example'}), isNull);
    expect(profiles.forTask({...task, 'script': null}), isNull);
    expect(
        profiles.forTask({
          ...task,
          'script': {...original.scriptDefinition!.toJson(), 'digest': '0' * 64}
        }),
        isNull);
    expect(jsonEncode(task), isNot(contains('fixture-current-A')));
  });

  test(
      'Config script calls share one page permit and preserve actual send boundaries',
      () async {
    final adapter = _Provider();
    final client = Dio()..httpClientAdapter = adapter;
    final permits = TranslationRequests();
    final active = <int>[];
    const config = TranslationConfig(
        'https://fixture.example/endpoint', '', 'selected', 'English',
        service: TranslationService.script, script: '''
      async function translate({provider}) {
        await Network.sendRequest('GET', provider.url);
        const response = await Network.sendRequest('POST', provider.url,
          {'Authorization':'Bearer ' + provider.key});
        return {texts:JSON.parse(response.body).translations};
      }
    ''');
    expect(
        await config.translate(['Line'],
            client: client,
            requests: permits,
            beforeSend: () => active.add(permits.active)),
        ['Translated']);
    expect(active, [1, 1]);
    expect(adapter.calls.length, 2);
    expect(adapter.calls.first.headers['Authorization'], isNull);
    expect(adapter.calls.last.headers['authorization'], 'Bearer selected');
    expect((permits.active, permits.waiting), (0, 0));
  });

  test(
      'source and credential backup DTOs require separate matching authorization',
      () {
    final profiles = TranslationProfiles(
        'A', [const TranslationProfile('A', 'A', original)]);
    final credentials = TranslationCredentialsBackup.fromProfiles(profiles);
    final sources = TranslationScriptSourcesBackup.fromProfiles(profiles);
    final encoded = jsonEncode(credentials.toJson());
    expect(encoded, isNot(contains('function translate')));
    expect(encoded, contains('fixture-A'));
    expect(jsonEncode(sources.toJson()), isNot(contains('fixture-A')));
    expect(() => credentials.resolve(), throwsA(isA<TranslationError>()));
    expect(
        credentials.resolve(sources: sources).activeConfig.script, oldSource);
    expect(credentials.resolve(local: profiles).activeConfig.key, 'fixture-A');
    final changed = TranslationProfiles('A', [
      TranslationProfile(
          'A',
          'A',
          TranslationConfig(original.base, '', 'local-key', 'English',
              service: TranslationService.script, script: newSource))
    ]);
    expect(sources.mergeInto(changed).activeConfig.key, isEmpty);
    expect(() => credentials.resolve(local: changed),
        throwsA(isA<TranslationError>()));
    expect(sources.mergeInto(profiles).activeConfig.key, 'fixture-A');
  });

  test(
      'source-only restore cannot replace an unrelated service with the same id',
      () {
    const localConfig = TranslationConfig(
        'https://fixture.example/api', 'model', 'local-key', 'English');
    final local = TranslationProfiles(
        'A', [const TranslationProfile('A', 'A', localConfig)]);
    final incoming = TranslationProfiles(
        'A', [const TranslationProfile('A', 'A', original)]);
    final sources = TranslationScriptSourcesBackup.fromProfiles(incoming);
    expect(() => sources.mergeInto(local), throwsA(isA<TranslationError>()));
    expect(local.activeConfig.service, TranslationService.openai);
    expect(local.activeConfig.key, 'local-key');
    final credentials = TranslationCredentialsBackup.fromProfiles(incoming);
    expect(credentials.resolve(local: local, sources: sources).activeConfig.key,
        'fixture-A');
    expect(
        () => credentials.references['A'] = '0' * 64, throwsUnsupportedError);
    final json = sources.toJson();
    final raw = (json['profiles'] as List).single['config'] as Map;
    raw['key'] = 'unexpected-key';
    expect(() => TranslationScriptSourcesBackup.decode(jsonEncode(json)),
        throwsFormatException);
    raw['key'] = '';
    (raw['script'] as Map)['digest'] = '0' * 64;
    expect(() => TranslationScriptSourcesBackup.decode(jsonEncode(json)),
        throwsFormatException);
  });
}

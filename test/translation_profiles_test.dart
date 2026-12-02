import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';

void main() {
  const first = TranslationConfig(
      'https://first.example', 'm1', 'key1', 'English',
      prompt: 'Use short dialogue.');
  const second = TranslationConfig(
      'https://second.example', 'm2', 'key2', '简体中文',
      service: TranslationService.claude);
  setUp(() => SecretStoreRegistry.configure(MemorySecretStore()));

  test('legacy config becomes one named profile without losing settings',
      () async {
    await SecretStoreRegistry.instance
        .write(TranslationConfig.storageKey, jsonEncode(first.toJson()));
    final profiles = (await TranslationProfiles.load())!;
    expect(profiles.entries.single.name, 'OpenAI 兼容');
    expect(profiles.activeConfig.key, 'key1');
    expect(profiles.activeConfig.prompt, first.prompt);
    await profiles.save();
    expect((await TranslationConfig.load())?.model, 'm1');
  });

  test('switching and editing active profiles preserve other credentials',
      () async {
    await TranslationProfiles('a', [
      const TranslationProfile('a', 'First', first),
      const TranslationProfile('b', 'Second', second)
    ]).save();
    expect((await TranslationConfig.load())?.key, 'key1');
    await TranslationProfiles('b', (await TranslationProfiles.load())!.entries)
        .save();
    expect((await TranslationConfig.load())?.key, 'key2');
    await second.forTarget('English').withProfile('b').save();
    final profiles = (await TranslationProfiles.load())!;
    expect(profiles.entries.first.config.key, 'key1');
    expect(profiles.entries.last.name, 'Second');
    expect(profiles.activeConfig.target, 'English');
    expect(
        TranslationConfig.decode(jsonEncode(profiles.toJson())).profileId, 'b');
  });

  test(
      'tasks resolve their profile and prompt snapshot after active service changes',
      () async {
    final profiles = TranslationProfiles('b', [
      const TranslationProfile('a', 'First', first),
      const TranslationProfile('b', 'Second', second)
    ]);
    final task = <String, dynamic>{
      'profile': 'a',
      'base': first.base,
      'model': first.model,
      'target': 'English',
      'prompt': 'Earlier prompt'
    };
    final resolved = profiles.forTask(task)!;
    expect(resolved.key, 'key1');
    expect(resolved.prompt, 'Earlier prompt');
    expect(resolved.forTarget('日本語').prompt, 'Earlier prompt');
    expect(profiles.forTask({...task, 'model': 'changed'}), isNull);
    expect(profiles.forTask({...task, 'profile': 'missing'}), isNull);
    expect(profiles.forTask({...task..remove('profile')}), isNull);
  });

  test(
      'invalid, duplicate and oversized profiles are rejected without exposing Keys',
      () {
    for (final profiles in [
      TranslationProfiles('a', [const TranslationProfile('a', '', first)]),
      TranslationProfiles('a', [
        const TranslationProfile('a', 'A', first),
        const TranslationProfile('a', 'B', second)
      ]),
      TranslationProfiles(
          'missing', [const TranslationProfile('a', 'A', first)]),
      TranslationProfiles('0', [
        for (var i = 0; i < 10; i++)
          TranslationProfile(
              '$i',
              'Large',
              TranslationConfig(
                  first.base, first.model, 'k' * 16384, first.target))
      ]),
    ]) {
      expect(
          () => TranslationProfiles.decode(jsonEncode(profiles.toJson())),
          throwsA(isA<FormatException>().having(
              (e) => e.toString(), 'message', isNot(contains('key1')))));
    }
  });
}

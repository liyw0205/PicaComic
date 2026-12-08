part of 'translation_provider.dart';

/// Mixed credential archives reference source identities, never source bytes.
/// The old four-service archive remains the unchanged version-2 format.
class TranslationCredentialsBackup {
  TranslationCredentialsBackup._(this.active, this.entries, this.references);
  final String active;
  final List<TranslationProfile> entries;
  final Map<String, String> references;
  bool get hasScripts => references.isNotEmpty;

  factory TranslationCredentialsBackup.fromProfiles(TranslationProfiles value) {
    if (!value.valid) throw const FormatException('翻译服务配置无效');
    return TranslationCredentialsBackup._(
        value.active,
        value.entries,
        Map.unmodifiable({
          for (final entry in value.entries)
            if (entry.config.scriptDigest case final digest?) entry.id: digest
        }));
  }

  Map<String, Object> toJson() => {
        'version': hasScripts ? 3 : 2,
        'active': active,
        'profiles': [
          for (final entry in entries)
            {
              'id': entry.id,
              'name': entry.name,
              'config': {
                if (references.containsKey(entry.id)) ...{
                  'base': entry.config.base,
                  'model': entry.config.model,
                  'key': entry.config.key,
                  'target': entry.config.target,
                  'service': 'script',
                  if (entry.config.prompt.isNotEmpty)
                    'prompt': entry.config.prompt,
                  'scriptRef': references[entry.id]!,
                } else
                  ...entry.config.toJson(),
              }
            }
        ]
      };

  factory TranslationCredentialsBackup.decode(String encoded) {
    try {
      if (utf8.encode(encoded).length > TranslationProfiles.maxBytes) {
        throw const FormatException();
      }
      final value = jsonDecode(encoded);
      if (value is! Map) throw const FormatException();
      if (value['version'] != 3) {
        final legacy = TranslationProfiles.decode(encoded);
        if (!legacy.valid ||
            legacy.entries.any(
                (entry) => entry.config.service == TranslationService.script)) {
          throw const FormatException();
        }
        return TranslationCredentialsBackup._(
            legacy.active, legacy.entries, const {});
      }
      if (value['active'] is! String || value['profiles'] is! List) {
        throw const FormatException();
      }
      final references = <String, String>{};
      final entries = <TranslationProfile>[];
      for (final entry in value['profiles']) {
        final id = entry['id'] as String;
        final raw = entry['config'];
        TranslationConfig config;
        if (raw is Map && raw['service'] == 'script') {
          if (raw['scriptRef'] is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(raw['scriptRef']) ||
              raw.keys.any((key) => ![
                    'base',
                    'model',
                    'key',
                    'target',
                    'service',
                    'prompt',
                    'scriptRef'
                  ].contains(key))) {
            throw const FormatException();
          }
          config = TranslationConfig(
              raw['base'] as String,
              raw['model'] as String,
              raw['key'] as String,
              raw['target'] as String,
              service: TranslationService.script,
              prompt: raw['prompt'] as String? ?? '');
          if (!config._validSettings) throw const FormatException();
          references[id] = raw['scriptRef'];
        } else {
          config = TranslationConfig.fromJson(raw);
          if (!config.valid) throw const FormatException();
        }
        entries.add(TranslationProfile(id, entry['name'] as String, config));
      }
      final active = value['active'] as String;
      if (!TranslationProfiles._validIdentity(active, entries) ||
          references.isEmpty) {
        throw const FormatException();
      }
      return TranslationCredentialsBackup._(
          active, List.unmodifiable(entries), Map.unmodifiable(references));
    } catch (_) {
      throw const FormatException('翻译凭据备份格式无效');
    }
  }

  TranslationProfiles resolve(
      {TranslationProfiles? local, TranslationScriptSourcesBackup? sources}) {
    final available = [...?sources?.profiles.entries, ...?local?.entries];
    final result = TranslationProfiles(active, [
      for (final entry in entries)
        if (references[entry.id] case final digest?)
          TranslationProfile(entry.id, entry.name, () {
            final source = available
                .where((candidate) =>
                    candidate.id == entry.id &&
                    candidate.config.base == entry.config.base &&
                    candidate.config.model == entry.config.model &&
                    candidate.config.scriptDigest == digest)
                .firstOrNull;
            if (source == null) {
              throw const TranslationError('请同时选择对应的翻译脚本源码，或先恢复源码');
            }
            return TranslationConfig(entry.config.base, entry.config.model,
                entry.config.key, entry.config.target,
                service: TranslationService.script,
                prompt: entry.config.prompt,
                script: source.config.script);
          }())
        else
          entry
    ]);
    if (!result.valid) throw const FormatException('恢复的翻译配置超过限制');
    return result;
  }
}

/// Source-only restore does not authorize a changed script to use a local Key.
class TranslationScriptSourcesBackup {
  TranslationScriptSourcesBackup._(this.profiles);
  final TranslationProfiles profiles;

  factory TranslationScriptSourcesBackup.fromProfiles(
      TranslationProfiles value) {
    final entries = [
      for (final entry in value.entries)
        if (entry.config.service == TranslationService.script)
          TranslationProfile(entry.id, entry.name, entry.config.withKey(''))
    ];
    if (entries.isEmpty) throw const TranslationError('没有可备份的翻译脚本');
    final active = entries.any((entry) => entry.id == value.active)
        ? value.active
        : entries.first.id;
    final result = TranslationProfiles(active, entries);
    if (!result.valid) throw const FormatException('翻译脚本配置无效');
    return TranslationScriptSourcesBackup._(result);
  }

  Map<String, Object> toJson() => profiles.toJson();

  factory TranslationScriptSourcesBackup.decode(String encoded) {
    final value = TranslationProfiles.decode(encoded);
    if (!value.valid ||
        value.entries.any((entry) =>
            entry.config.service != TranslationService.script ||
            entry.config.key.isNotEmpty)) {
      throw const FormatException('翻译脚本备份不能包含凭据或其他服务');
    }
    return TranslationScriptSourcesBackup._(value);
  }

  TranslationProfiles mergeInto(TranslationProfiles? local) {
    final entries = List<TranslationProfile>.of(local?.entries ?? []);
    for (final incoming in profiles.entries) {
      final index = entries.indexWhere((entry) => entry.id == incoming.id);
      final previous = index < 0 ? null : entries[index].config;
      if (previous != null && previous.service != TranslationService.script) {
        throw const TranslationError('翻译脚本与现有服务配置冲突，请同时选择服务配置及 Key');
      }
      final same = previous?.service == TranslationService.script &&
          previous?.base == incoming.config.base &&
          previous?.model == incoming.config.model &&
          previous?.scriptDigest == incoming.config.scriptDigest;
      final entry = TranslationProfile(incoming.id, incoming.name,
          incoming.config.withKey(same ? previous!.key : ''));
      if (index < 0) {
        entries.add(entry);
      } else {
        entries[index] = entry;
      }
    }
    final result =
        TranslationProfiles(local?.active ?? profiles.active, entries);
    if (!result.valid) throw const FormatException('恢复的翻译配置超过限制');
    return result;
  }
}

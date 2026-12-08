part of 'translation_provider.dart';

class TranslationProfile {
  const TranslationProfile(this.id, this.name, this.config);
  final String id, name;
  final TranslationConfig config;

  Map<String, Object> toJson() =>
      {'id': id, 'name': name, 'config': config.toJson()};
}

/// A single secure value keeps profile edits and restore rollback atomic.
class TranslationProfiles {
  TranslationProfiles(this.active, Iterable<TranslationProfile> entries)
      : entries = List.unmodifiable(entries);
  final String active;
  final List<TranslationProfile> entries;
  static const maxBytes = 128 * 1024;

  TranslationConfig get activeConfig => entries
      .firstWhere((entry) => entry.id == active)
      .config
      .withProfile(active);

  static bool _validIdentity(String active, List<TranslationProfile> entries) =>
      entries.isNotEmpty &&
      entries.length <= 20 &&
      entries.map((entry) => entry.id).toSet().length == entries.length &&
      entries.any((entry) => entry.id == active) &&
      entries.every((entry) =>
          RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(entry.id) &&
          entry.name.trim().isNotEmpty &&
          entry.name.length <= 80);

  bool get valid =>
      _validIdentity(active, entries) &&
      entries.every((entry) => entry.config.valid) &&
      utf8.encode(jsonEncode(toJson())).length <= maxBytes;

  Map<String, Object> toJson() => {
        'version': 2,
        'active': active,
        'profiles': entries.map((entry) => entry.toJson()).toList()
      };

  static TranslationProfiles decode(String encoded) {
    try {
      if (utf8.encode(encoded).length > maxBytes) throw const FormatException();
      final data = jsonDecode(encoded);
      if (data is! Map) throw const FormatException();
      if (!data.containsKey('profiles')) {
        final config = TranslationConfig.fromJson(data);
        return TranslationProfiles('default',
            [TranslationProfile('default', config.service.label, config)]);
      }
      if (data['version'] != 2 ||
          data['active'] is! String ||
          data['profiles'] is! List) throw const FormatException();
      final result = TranslationProfiles(data['active'], [
        for (final entry in data['profiles'])
          TranslationProfile(entry['id'] as String, entry['name'] as String,
              TranslationConfig.fromJson(entry['config']))
      ]);
      if (!result.valid) throw const FormatException();
      return result;
    } catch (_) {
      throw const FormatException('翻译服务配置格式无效');
    }
  }

  static Future<TranslationProfiles?> load() async {
    final encoded =
        await SecretStoreRegistry.instance.read(TranslationConfig.storageKey);
    return encoded == null ? null : decode(encoded);
  }

  Future<void> save() async {
    if (!valid) throw const TranslationError('请检查配置名称、数量和翻译服务设置');
    await SecretStoreRegistry.instance
        .write(TranslationConfig.storageKey, jsonEncode(toJson()));
  }

  TranslationConfig? forTask(Map<String, dynamic> task) {
    final id = task['profile'];
    final candidates = id == null
        ? [activeConfig]
        : entries.where((entry) => entry.id == id).map((entry) => entry.config);
    for (final config in candidates) {
      if (config.base == task['base'] &&
          config.model == task['model'] &&
          config.service.name == (task['service'] ?? 'openai')) {
        String source = '';
        if (config.service == TranslationService.script) {
          try {
            source =
                TranslationScriptDefinition.fromJson(task['script']).source;
          } on FormatException {
            return null;
          }
        }
        return TranslationConfig(
            config.base, config.model, config.key, task['target'] as String,
            service: config.service,
            prompt: task['prompt'] as String? ?? '',
            script: source,
            profileId: id as String?);
      }
    }
    return null;
  }
}

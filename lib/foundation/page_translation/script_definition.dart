import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'script_runtime.dart';

/// Portable source identity has no separate provider credential field.
/// Decoding a definition validates its bytes; it does not evaluate JavaScript.
class TranslationScriptDefinition {
  factory TranslationScriptDefinition(String source) {
    final bytes = utf8.encode(source);
    if (source.trim().isEmpty ||
        bytes.length > TranslationScriptRuntime.maxSourceBytes) {
      throw const FormatException('翻译脚本源码为空或超过大小限制');
    }
    return TranslationScriptDefinition._(
        source, sha256.convert(bytes).toString());
  }

  const TranslationScriptDefinition._(this.source, this.digest);
  final String source, digest;
  static const version = 1;

  Map<String, Object> toJson() =>
      {'version': version, 'source': source, 'digest': digest};

  factory TranslationScriptDefinition.fromJson(Object? value) {
    try {
      if (value is! Map ||
          value['version'] != version ||
          value['source'] is! String ||
          value['digest'] is! String ||
          value.keys
              .any((key) => !['version', 'source', 'digest'].contains(key))) {
        throw const FormatException();
      }
      final result = TranslationScriptDefinition(value['source']);
      if (result.digest != value['digest']) throw const FormatException();
      return result;
    } catch (_) {
      throw const FormatException('翻译脚本定义格式或摘要无效');
    }
  }
}

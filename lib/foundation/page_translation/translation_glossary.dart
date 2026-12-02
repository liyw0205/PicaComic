import 'dart:convert';

import 'package:crypto/crypto.dart';

class TranslationGlossary {
  TranslationGlossary(Map<String, String> values)
      : terms = Map.unmodifiable(Map.fromEntries(
            values.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))) {
    if (terms.length > 200 ||
        terms.entries.any((entry) =>
            entry.key.trim().isEmpty ||
            entry.value.trim().isEmpty ||
            entry.key.length > 200 ||
            entry.value.length > 500)) {
      throw const FormatException('术语表最多 200 项，原文和译文分别不超过 200 和 500 字');
    }
  }

  factory TranslationGlossary.fromJson(Object? value) {
    if (value == null) return TranslationGlossary({});
    if (value is! Map ||
        value.entries.any((e) => e.key is! String || e.value is! String)) {
      throw const FormatException('术语表格式无效');
    }
    return TranslationGlossary(Map<String, String>.from(value));
  }

  final Map<String, String> terms;
  String get revision =>
      sha256.convert(utf8.encode(jsonEncode(terms))).toString();

  Map<String, String> relevant(List<String> lines) => {
        for (final entry in terms.entries)
          if (lines.any((line) => line.contains(entry.key)))
            entry.key: entry.value
      };

  /// One replacement pass prevents short terms or translated terms from
  /// matching inside a longer term or another term's replacement.
  ProtectedTerms protect(String text) {
    final found = relevant([text]);
    if (found.isEmpty) return ProtectedTerms(text, {});
    var prefix = '__PICA_TERM_';
    while (text.contains(prefix)) {
      prefix += 'X';
    }
    final keys = found.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final replacements = <String, String>{};
    final protected = text
        .replaceAllMapped(RegExp(keys.map(RegExp.escape).join('|')), (match) {
      final token = '$prefix${replacements.length}__';
      replacements[token] = found[match[0]]!;
      return token;
    });
    return ProtectedTerms(protected, replacements);
  }
}

class ProtectedTerms {
  const ProtectedTerms(this.text, this.replacements);
  final String text;
  final Map<String, String> replacements;

  String restore(String result) {
    for (final token in replacements.keys) {
      if (token.allMatches(result).length != 1) {
        throw const FormatException('翻译服务未保留术语标记');
      }
    }
    if (replacements.isEmpty) return result;
    return result.replaceAllMapped(
        RegExp(replacements.keys.map(RegExp.escape).join('|')),
        (match) => replacements[match[0]]!);
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';

import 'subtitle.dart';

/// Non-secret fingerprint of the active translation configuration.
///
/// The API key is deliberately excluded so cached subtitles neither depend on
/// nor leak credentials when the user rotates a key.
String subtitleTranslationDigest(TranslationConfig config) {
  final fields = {
    'service': config.service.name,
    'base': config.base,
    'model': config.model,
    'target': config.target,
    'prompt': config.prompt,
    'script': config.scriptDigest,
  };
  return sha1.convert(utf8.encode(jsonEncode(fields))).toString();
}

String? _languageCode(String? value) {
  final raw = (value ?? '').trim().toLowerCase().replaceAll('_', '-');
  if (raw.isEmpty) return null;
  if (raw.startsWith('zh')) {
    if (raw.contains('hant') ||
        raw.contains('tw') ||
        raw.contains('hk') ||
        raw.contains('mo')) {
      return 'zh-hant';
    }
    if (raw.contains('hans') ||
        raw.contains('cn') ||
        raw.contains('sg')) {
      return 'zh-hans';
    }
    return 'zh';
  }
  if (raw == 'en' || raw.startsWith('en-')) return 'en';
  if (raw == 'ja' || raw == 'jp' || raw.startsWith('ja-')) return 'ja';
  if (raw == 'ko' || raw == 'kr' || raw.startsWith('ko-')) return 'ko';
  return raw;
}

String? _targetLanguage(String target) {
  switch (target) {
    case '简体中文':
      return 'zh-hans';
    case '繁體中文':
      return 'zh-hant';
    case 'English':
      return 'en';
    case '日本語':
      return 'ja';
    case '한국어':
      return 'ko';
  }
  return null;
}

/// Whether a source track is already in the configured target language.
///
/// Generic `zh`/`中文` tracks count as Chinese for either Chinese target; an
/// explicitly Traditional track does not count as Simplified, and vice versa,
/// so users can still request conversion between scripts.
bool subtitleLanguageMatchesTarget(
    String? language, String? name, String target) {
  final code = _languageCode(language);
  final label = (name ?? '').trim().toLowerCase();
  final targetCode = _targetLanguage(target);
  if (targetCode == null) return false;
  final chineseLabel = label.contains('中文') ||
      label.contains('中字') ||
      label.contains('chinese') ||
      label.contains('简中') ||
      label.contains('繁中') ||
      label.contains('简体') ||
      label.contains('繁体') ||
      label.contains('繁體');
  final traditional = label.contains('繁') ||
      label.contains('繁體') ||
      label.contains('繁中') ||
      label.contains('traditional');
  final simplified = label.contains('简') ||
      label.contains('简体') ||
      label.contains('简中') ||
      label.contains('simplified');

  switch (targetCode) {
    case 'zh-hans':
      if (code == 'zh-hant' || traditional) return false;
      return code == 'zh' ||
          code == 'zh-hans' ||
          chineseLabel ||
          label.contains('简体');
    case 'zh-hant':
      if (code == 'zh-hans' || simplified) return false;
      return code == 'zh' ||
          code == 'zh-hant' ||
          chineseLabel ||
          traditional;
    case 'en':
      return code == 'en' || label.contains('english') || label.contains('英文');
    case 'ja':
      return code == 'ja' ||
          label.contains('日本語') ||
          label.contains('japanese') ||
          label.contains('日文');
    case 'ko':
      return code == 'ko' ||
          label.contains('한국어') ||
          label.contains('korean') ||
          label.contains('韩语');
  }
  return false;
}

/// Translate cue text in bounded batches, keeping original timings.
///
/// Each batch must come back with the same number of non-empty lines; any
/// mismatch or provider error aborts the whole translation so the player never
/// replaces a subtitle with a partial or misaligned one.
Future<List<MissAvSubtitleCue>> translateMissAvSubtitle({
  required List<MissAvSubtitleCue> cues,
  required TranslationConfig config,
  CancelToken? cancelToken,
  Dio? client,
  void Function(int completed, int total)? onProgress,
}) async {
  if (!config.valid) throw const TranslationError('翻译服务配置无效');
  if (cues.isEmpty) return const [];
  const maxLines = 40;
  const maxChars = 1800;

  final translated = List<MissAvSubtitleCue>.of(cues);
  final batches = <List<int>>[];
  var batch = <int>[];
  var chars = 0;
  for (var i = 0; i < cues.length; i++) {
    final length = cues[i].text.length;
    if (batch.isNotEmpty &&
        (batch.length >= maxLines || chars + length > maxChars)) {
      batches.add(batch);
      batch = <int>[];
      chars = 0;
    }
    batch.add(i);
    chars += length;
  }
  if (batch.isNotEmpty) batches.add(batch);

  var done = 0;
  for (final indices in batches) {
    if (cancelToken?.isCancelled == true) {
      throw const TranslationError('已取消翻译');
    }
    final lines = [for (final index in indices) cues[index].text];
    final result =
        await config.translate(lines, cancelToken: cancelToken, client: client);
    if (result.length != lines.length) {
      throw const TranslationError('翻译服务的回复与原文条数或格式不符');
    }
    for (var i = 0; i < indices.length; i++) {
      final source = cues[indices[i]];
      final text = result[i].trim();
      if (text.isEmpty) {
        throw const TranslationError('翻译服务的回复与原文条数或格式不符');
      }
      translated[indices[i]] =
          MissAvSubtitleCue(source.startMs, source.endMs, text);
    }
    done += indices.length;
    onProgress?.call(done, cues.length);
  }
  return List.unmodifiable(translated);
}

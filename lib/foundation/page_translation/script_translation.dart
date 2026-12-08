import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../network/http_client.dart';
import 'script_definition.dart';
import 'script_http.dart';
import 'script_runtime.dart';
import 'translation_error.dart';
import 'translation_glossary.dart';
import 'translation_performance_settings.dart';
import 'translation_preparation.dart';
import 'translation_requests.dart';

class TranslationScriptResult {
  TranslationScriptResult._(List<String> texts, this.suggestedGlossary)
      : texts = List.unmodifiable(texts);
  final List<String> texts;
  final TranslationGlossary suggestedGlossary;
  static const maxTextBytes = 128 * 1024;

  static TranslationScriptResult parse(String encoded, int count) {
    try {
      if (count < 0 ||
          count > 1000 ||
          utf8.encode(encoded).length >
              TranslationScriptRuntime.maxOutputBytes) {
        throw const FormatException();
      }
      final value = jsonDecode(encoded);
      final texts =
          value is List ? value : (value is Map ? value['texts'] : null);
      if (texts is! List ||
          texts.length != count ||
          texts.any((text) =>
              text is! String || text.trim().isEmpty || text.length > 100000)) {
        throw const FormatException();
      }
      final result = texts.cast<String>().map((text) => text.trim()).toList();
      if (result.fold<int>(0, (sum, text) => sum + utf8.encode(text).length) >
          maxTextBytes) {
        throw const FormatException();
      }
      final glossary =
          TranslationGlossary.fromJson(value is Map ? value['glossary'] : null);
      return TranslationScriptResult._(result, glossary);
    } catch (_) {
      throw const TranslationError('翻译脚本回复的条数、文本或术语格式无效');
    }
  }
}

/// A page owns one permit, including all script RPCs and worker cleanup.
/// Once admitted, the optional client is owned and closed by this run's HTTP.
abstract class TranslationScriptTranslator {
  static const template = '''
// One output string per input, in the same order.
async function translate({texts, sourceLang, targetLang, glossary, provider}) {
  const response = await Network.sendRequest(
    'POST', provider.url,
    {'Content-Type': 'application/json',
     'Authorization': 'Bearer ' + provider.key},
    JSON.stringify({texts, source: sourceLang, target: targetLang,
      glossary, model: provider.model})
  );
  if (response.status !== 200) throw new Error('Provider response failed');
  return {texts: JSON.parse(response.body).translations};
}
''';

  static Future<TranslationScriptResult> translate(
      TranslationScriptDefinition definition, List<String> texts,
      {required String base,
      required String model,
      required String key,
      required String target,
      String sourceLanguage = 'auto',
      TranslationGlossary? glossary,
      Dio? client,
      CancelToken? cancelToken,
      FutureOr<void> Function()? beforeSend,
      TranslationRequests? requests,
      Duration timeout = const Duration(seconds: 90)}) async {
    if (texts.isEmpty) {
      return TranslationScriptResult._([], TranslationGlossary({}));
    }
    final original = List<String>.of(texts);
    final input = <String, Object?>{
      'texts': original,
      'sourceLang': sourceLanguage,
      'targetLang': target,
      'glossary': glossary?.relevant(original) ?? <String, String>{},
      'provider': {'url': base, 'model': model, 'key': key},
    };
    final url = Uri.tryParse(base);
    if (url == null ||
        original.length > 1000 ||
        original.any((text) => text.trim().isEmpty || text.length > 100000) ||
        [target, sourceLanguage]
            .any((text) => text.isEmpty || text.length > 80) ||
        [model, key, base].any((text) => utf8.encode(text).length > 16384) ||
        utf8.encode(jsonEncode(input)).length >
            TranslationScriptRuntime.maxInputBytes) {
      throw const TranslationError('翻译脚本输入或服务配置无效');
    }
    if (requests == null) TranslationPerformanceSettings.instance.apply();
    final parent = TranslationScope.current;
    final scope = TranslationScope();
    var settled = false;
    void cancel() => scope.cancel();
    parent?.check();
    parent?.addListener(cancel);
    if (cancelToken?.isCancelled == true) scope.cancel();
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) {
        if (!settled) scope.cancel();
      }));
    }
    try {
      return await (requests ?? TranslationRequests.instance).run(() async {
        scope.check();
        if (client == null) await setNetworkProxy();
        scope.check();
        final http =
            TranslationScriptHttp(url, client: client, beforeSend: () async {
          scope.check();
          if (beforeSend != null) await beforeSend();
          scope.check();
        });
        try {
          final result = await TranslationScriptRuntime.run(
              definition.source, input,
              request: http.request,
              cancelRequests: http.cancel,
              scope: scope,
              timeout: timeout);
          scope.check();
          return TranslationScriptResult.parse(result, original.length);
        } finally {
          await http.close();
        }
      }, scope: scope);
    } on TranslationCancelledException {
      if (cancelToken?.isCancelled == true) {
        throw const TranslationError('已取消翻译');
      }
      rethrow;
    } finally {
      settled = true;
      parent?.removeListener(cancel);
    }
  }
}

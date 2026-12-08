import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/script_definition.dart';
import 'package:pica_comic/foundation/page_translation/script_runtime.dart';
import 'package:pica_comic/foundation/page_translation/script_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_error.dart';
import 'package:pica_comic/foundation/page_translation/translation_glossary.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';
import 'package:pica_comic/foundation/page_translation/translation_requests.dart';

class _DirectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('definition keeps exact source identity and rejects altered metadata',
      () {
    const source = 'function translate() { return []; }\n';
    final definition = TranslationScriptDefinition(source);
    expect(definition.digest, sha256.convert(utf8.encode(source)).toString());
    expect(TranslationScriptDefinition('$source ').digest,
        isNot(definition.digest));
    final encoded = jsonDecode(jsonEncode(definition.toJson()));
    expect(TranslationScriptDefinition.fromJson(encoded).source, source);
    for (final value in [
      null,
      {...definition.toJson(), 'version': 2},
      {...definition.toJson(), 'source': '$source '},
      {...definition.toJson(), 'digest': 'a' * 64},
      {...definition.toJson(), 'key': 'fixture-private-key'},
    ]) {
      expect(() => TranslationScriptDefinition.fromJson(value),
          throwsA(isA<FormatException>()));
    }
  });

  test('definition decode does not execute source and enforces UTF8 byte limit',
      () {
    final unexecuted = TranslationScriptDefinition(
        'throw new Error("fixture-do-not-execute");');
    expect(TranslationScriptDefinition.fromJson(unexecuted.toJson()).digest,
        unexecuted.digest);
    for (final source in ['', '  ', '\u4e2d' * 22000]) {
      expect(() => TranslationScriptDefinition(source),
          throwsA(isA<FormatException>()));
    }
  });

  test('result preserves order and returns immutable uncommitted glossary', () {
    final result = TranslationScriptResult.parse(
        '{"texts":[" Second ","First"],"glossary":{"Name":"Alias"}}', 2);
    expect(result.texts, ['Second', 'First']);
    expect(result.suggestedGlossary.terms, {'Name': 'Alias'});
    expect(() => result.texts.add('extra'), throwsUnsupportedError);
    expect(() => result.suggestedGlossary.terms['Name'] = 'Changed',
        throwsUnsupportedError);
    expect(TranslationScriptResult.parse('["Standalone"]', 1).texts,
        ['Standalone']);
  });

  test('malformed empty oversized text and glossary fail without echoing data',
      () {
    for (final value in [
      'fixture-private-key',
      'null',
      '{"texts":[]}',
      '{"texts":[1]}',
      '{"texts":["  "]}',
      '{"texts":["OK"],"glossary":{"Name":1}}',
      '{"texts":["OK"],"glossary":{"":"Alias"}}',
      jsonEncode({
        'texts': ['\u4e2d' * 50000]
      }),
      jsonEncode({
        'texts': ['x' * 100001]
      }),
      jsonEncode({
        'texts': ['OK'],
        'glossary': {for (var i = 0; i < 201; i++) 'name$i': 'alias'}
      }),
    ]) {
      expect(
          () => TranslationScriptResult.parse(value, 1),
          throwsA(isA<TranslationError>().having((error) => error.toString(),
              'message', isNot(contains('fixture-private-key')))));
    }
    expect(
        () => TranslationScriptResult.parse(
            jsonEncode({
              'texts': ['x' * 70000, 'y' * 70000]
            }),
            2),
        throwsA(isA<TranslationError>()));
  });

  group('real page request boundary', () {
    late HttpServer server;
    late String base;
    late TranslationRequests permits;
    final requests = <HttpRequest>[];
    final bodies = <String>[];
    final handlers = <Future<void>>[];
    final gates = <Completer<void>>[];
    final clients = <Dio>[];

    Future<void> handle(HttpRequest request) async {
      requests.add(request);
      bodies.add(await utf8.decoder.bind(request).join());
      try {
        if (request.uri.path == '/hold') {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"translations":["Translated"]}');
        await request.response.close();
      } on HttpException {
        // The page may cancel while this server still holds its response.
      } on SocketException {
        // A cancelled connection is not a new provider attempt.
      }
    }

    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 500 && !condition(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(condition(), isTrue);
    }

    Future<TranslationScriptResult> run(
        {String path = '/ok',
        String key = 'fixture-selected-key',
        String? source,
        TranslationScope? scope,
        CancelToken? token,
        String? providerBase,
        Duration timeout = const Duration(seconds: 3),
        FutureOr<void> Function()? beforeSend,
        TranslationGlossary? glossary,
        List<String>? texts}) {
      final client = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 2),
        receiveTimeout: const Duration(seconds: 2),
      ))
        ..httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () => HttpOverrides.runWithHttpOverrides(
                () => HttpClient()..findProxy = (_) => 'DIRECT',
                _DirectHttp()));
      clients.add(client);
      return (scope ?? TranslationScope())
          .run(() => TranslationScriptTranslator.translate(
              TranslationScriptDefinition(source ??
                  '''
                async function translate({texts, provider, glossary, sourceLang, targetLang}) {
                  const response = await Network.sendRequest('POST', provider.url,
                    {'Authorization':'Bearer ' + provider.key, 'Content-Type':'application/json'},
                    JSON.stringify({texts, glossary, sourceLang, targetLang, model:provider.model}));
                  return {texts:JSON.parse(response.body).translations, glossary:{Name:'Suggested'}};
                }
              '''),
              texts ?? ['Name speaks'],
              base: providerBase ?? '$base$path',
              model: 'fixture-model',
              key: key,
              target: 'English',
              client: client,
              cancelToken: token,
              requests: permits,
              beforeSend: beforeSend,
              glossary: glossary,
              timeout: timeout));
    }

    setUp(() async {
      requests.clear();
      bodies.clear();
      handlers.clear();
      gates.clear();
      clients.clear();
      permits = TranslationRequests();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((request) => handlers.add(handle(request)));
    });
    tearDown(() async {
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      for (final client in clients) {
        client.close(force: true);
      }
      await Future.wait(handlers);
      await server.close(force: true);
      expect((permits.active, permits.waiting), (0, 0));
    });

    test('selected Key and relevant glossary reach only the configured origin',
        () async {
      final glossary =
          TranslationGlossary({'Name': 'Known', 'Absent': 'Other'});
      final result = await run(glossary: glossary);
      expect(result.texts, ['Translated']);
      expect(result.suggestedGlossary.terms, {'Name': 'Suggested'});
      expect(glossary.terms, {'Name': 'Known', 'Absent': 'Other'});
      expect(requests.single.headers.value('authorization'),
          'Bearer fixture-selected-key');
      expect(requests.single.headers.value('cookie'), isNull);
      expect(jsonDecode(bodies.single), {
        'texts': ['Name speaks'],
        'glossary': {'Name': 'Known'},
        'sourceLang': 'auto',
        'targetLang': 'English',
        'model': 'fixture-model',
      });
    });

    test('multiple RPCs hold one permit and call beforeSend for every send',
        () async {
      final active = <int>[];
      final result =
          await run(beforeSend: () => active.add(permits.active), source: '''
        async function translate({provider}) {
          await Network.sendRequest('GET', provider.url);
          const second = await Network.sendRequest('GET', provider.url);
          return {texts:JSON.parse(second.body).translations};
        }
      ''');
      expect(result.texts, ['Translated']);
      expect(active, [1, 1]);
      expect(requests.length, 2);
      expect(requests.every((r) => r.headers.value('authorization') == null),
          isTrue);
    });

    test('queued cancellation makes no request and preserves active page',
        () async {
      final first = run(path: '/hold');
      await until(() => gates.isNotEmpty);
      final scope = TranslationScope();
      final second = run(scope: scope);
      second.ignore();
      await until(() => permits.waiting == 1);
      scope.cancel();
      await expectLater(second, throwsA(isA<TranslationCancelledException>()));
      expect((permits.active, permits.waiting), (1, 0));
      expect(requests.length, 1);
      gates.single.complete();
      expect((await first).texts, ['Translated']);
    });

    test('cancelled send boundary retains permit until callback settles',
        () async {
      final scope = TranslationScope();
      final entered = Completer<void>(), release = Completer<void>();
      final first = run(
          scope: scope,
          beforeSend: () {
            entered.complete();
            return release.future;
          });
      first.ignore();
      await entered.future;
      final second = run();
      await until(() => permits.waiting == 1);
      scope.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((permits.active, permits.waiting), (1, 1));
      expect(requests, isEmpty);
      release.complete();
      await expectLater(first, throwsA(isA<TranslationCancelledException>()));
      expect((await second).texts, ['Translated']);
      expect(requests.length, 1);
    });

    test('active HTTP cancellation finishes worker before next queued page',
        () async {
      final scope = TranslationScope();
      final first = run(path: '/hold', scope: scope);
      first.ignore();
      await until(() => gates.isNotEmpty);
      final second = run();
      await until(() => permits.waiting == 1);
      scope.cancel();
      await expectLater(first, throwsA(isA<TranslationCancelledException>()));
      expect((await second).texts, ['Translated']);
      expect(requests.map((request) => request.uri.path), ['/hold', '/ok']);
      expect(gates.single.isCompleted, isFalse);
    });

    test('token cancellation and host failures never echo credentials',
        () async {
      final token = CancelToken()..cancel('fixture-private-key');
      await expectLater(
          run(token: token),
          throwsA(isA<TranslationError>()
              .having((error) => error.message, 'message', '已取消翻译')));
      await expectLater(
          run(beforeSend: () => throw StateError('fixture-private-key')),
          throwsA(isA<ScriptRuntimeError>().having((error) => error.toString(),
              'message', isNot(contains('fixture-private-key')))));
      expect(requests, isEmpty);
    });

    test('parallel definitions keep selected credentials isolated', () async {
      permits.concurrency = 2;
      final first = run(path: '/hold', key: 'fixture-A');
      await until(() => gates.isNotEmpty);
      final second = await run(key: 'fixture-B');
      expect(second.texts, ['Translated']);
      gates.single.complete();
      expect((await first).texts, ['Translated']);
      expect(requests.map((r) => r.headers.value('authorization')),
          ['Bearer fixture-A', 'Bearer fixture-B']);
    });

    test('queued input remains a snapshot when caller edits its list',
        () async {
      final first = run(path: '/hold');
      await until(() => gates.isNotEmpty);
      final texts = ['Original snapshot'];
      final second = run(texts: texts);
      await until(() => permits.waiting == 1);
      texts[0] = 'Changed while queued';
      gates.single.complete();
      await first;
      await second;
      expect(jsonDecode(bodies.last)['texts'], ['Original snapshot']);
    });

    test('page wall timeout releases permit only after owned request cleanup',
        () async {
      final first =
          run(path: '/hold', timeout: const Duration(milliseconds: 250));
      first.ignore();
      await until(() => gates.isNotEmpty);
      final second = run();
      await until(() => permits.waiting == 1);
      await expectLater(
          first,
          throwsA(isA<ScriptRuntimeError>().having(
              (error) => error.failure, 'failure', ScriptFailure.timeout)));
      expect((await second).texts, ['Translated']);
      expect(requests.map((request) => request.uri.path), ['/hold', '/ok']);
      expect(gates.single.isCompleted, isFalse);
    });

    test('invalid source input and origin never reach send boundary', () async {
      var before = 0;
      for (final url in [
        'http://example.invalid/',
        '$base/?credential=fixture-private-key',
        'file:///fixture',
      ]) {
        await expectLater(run(providerBase: url, beforeSend: () => before++),
            throwsA(isA<TranslationError>()));
      }
      await expectLater(run(texts: [' '], beforeSend: () => before++),
          throwsA(isA<TranslationError>()));
      await expectLater(
          run(texts: ['\u4e2d' * 45000], beforeSend: () => before++),
          throwsA(isA<TranslationError>()));
      expect(before, 0);
      expect(requests, isEmpty);
    });

    test('invalid script result rejects without applying suggested terms',
        () async {
      final glossary = TranslationGlossary({'Name': 'Known'});
      await expectLater(
          run(
              glossary: glossary,
              source:
                  'function translate() { return {texts:[],glossary:{Name:"Changed"}}; }'),
          throwsA(isA<TranslationError>()));
      expect(glossary.terms, {'Name': 'Known'});
      expect(requests, isEmpty);
    });
  });
}

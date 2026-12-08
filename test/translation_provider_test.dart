import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/foundation/page_translation/translation_glossary.dart';

class _Provider implements HttpClientAdapter {
  Object? response;
  int status = 200;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    requests.add(options);
    return ResponseBody.fromBytes(utf8.encode(jsonEncode(response)), status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Provider adapter;
  late Dio client;
  TranslationConfig config(TranslationService service) => TranslationConfig(
      service == TranslationService.script
          ? 'https://script.example'
          : service.base,
      'test-model',
      'private-key',
      '简体中文',
      service: service,
      script: service == TranslationService.script
          ? '''
            async function translate({provider}) {
              const response = await Network.sendRequest('POST', provider.url);
              if (response.status !== 200) throw new Error('provider');
              return {texts:JSON.parse(response.body).translations};
            }
          '''
          : '');
  setUp(() {
    adapter = _Provider();
    client = Dio()..httpClientAdapter = adapter;
    SecretStoreRegistry.configure(MemorySecretStore());
  });
  tearDown(() => client.close(force: true));

  test(
      'old credentials migrate to OpenAI and each service survives secure storage',
      () async {
    await SecretStoreRegistry.instance.write(
        TranslationConfig.storageKey,
        jsonEncode({
          'base': 'https://example.org/v1',
          'model': 'm',
          'key': 'old',
          'target': 'English'
        }));
    expect(
        (await TranslationConfig.load())?.service, TranslationService.openai);
    for (final service in TranslationService.values) {
      final value = config(service);
      await value.save();
      final loaded = (await TranslationConfig.load())!;
      expect(loaded.service, service);
      expect(loaded.key, 'private-key');
      final otherLanguage = loaded.forTarget('English');
      expect(otherLanguage.service, service);
      expect(otherLanguage.target, 'English');
      expect(otherLanguage.base, value.base);
    }
  });

  test('each service forms its endpoint and rejects credential-bearing URLs',
      () {
    expect(config(TranslationService.openai).endpoint!.path,
        '/v1/chat/completions');
    expect(config(TranslationService.claude).endpoint!.path, '/v1/messages');
    expect(config(TranslationService.gemini).endpoint!.path,
        '/v1beta/models/test-model:generateContent');
    expect(config(TranslationService.google).endpoint!.path,
        '/translate_a/single');
    for (final service in TranslationService.values
        .where((s) => s != TranslationService.google)) {
      for (final address in [
        'http://example.org',
        'https://key@example.org',
        'https://example.org?key=secret'
      ]) {
        expect(
            TranslationConfig(address, 'm', 'k', 'English', service: service)
                .valid,
            isFalse);
      }
    }
    expect(TranslationConfig('http://127.0.0.1:9000', 'm', '', 'English').valid,
        isTrue);
    expect(
        TranslationConfig(
                TranslationService.gemini.base, '../bad', 'k', 'English',
                service: TranslationService.gemini)
            .valid,
        isFalse);
  });

  test('malformed saved or imported config never exposes its credentials',
      () async {
    for (final encoded in [
      '{"key":"private-key",',
      jsonEncode({...config(TranslationService.openai).toJson(), 'model': 1}),
      jsonEncode(
          {...config(TranslationService.openai).toJson(), 'service': 'bad'}),
    ]) {
      expect(
          () => TranslationConfig.decode(encoded),
          throwsA(isA<FormatException>().having(
              (e) => e.toString(), 'message', isNot(contains('private-key')))));
      await SecretStoreRegistry.instance
          .write(TranslationConfig.storageKey, encoded);
      await expectLater(
          TranslationConfig.load(),
          throwsA(isA<FormatException>()
              .having((e) => e.source, 'source', isNull)));
    }
  });

  test('OpenAI keeps its request format and parses ordered JSON lines',
      () async {
    adapter.response = {
      'choices': [
        {
          'message': {'content': '{"translations":["你好","世界"]}'}
        }
      ]
    };
    expect(
        await config(TranslationService.openai)
            .translate(['hello', 'world'], client: client),
        ['你好', '世界']);
    final request = adapter.requests.single;
    expect(request.headers['Authorization'], 'Bearer private-key');
    expect(request.followRedirects, isFalse);
    expect((request.data['messages'] as List).last['content'],
        '{"lines":["hello","world"]}');
  });

  test(
      'custom prompt and glossary reach every model service with JSON constraints',
      () async {
    for (final service in [
      TranslationService.openai,
      TranslationService.claude,
      TranslationService.gemini
    ]) {
      adapter.response = switch (service) {
        TranslationService.claude => {
            'content': [
              {'type': 'text', 'text': '{"translations":["translated"]}'}
            ]
          },
        TranslationService.gemini => {
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'text': '{"translations":["translated"]}'}
                  ]
                }
              }
            ]
          },
        _ => {
            'choices': [
              {
                'message': {'content': '{"translations":["translated"]}'}
              }
            ]
          }
      };
      final cfg = TranslationConfig(service.base, 'm', 'key', 'English',
          service: service, prompt: 'Keep dialogue concise.');
      expect(
          await cfg.translate(['name'],
              client: client, glossary: TranslationGlossary({'name': 'Name'})),
          ['translated']);
      final data = adapter.requests.last.data as Map;
      final instruction = switch (service) {
        TranslationService.claude => data['system'] as String,
        TranslationService.gemini =>
          data['systemInstruction']['parts'][0]['text'] as String,
        _ => data['messages'][0]['content'] as String
      };
      expect(instruction, contains('Keep dialogue concise.'));
      expect(instruction, contains('same count and order'));
      expect(instruction, contains('"name":"Name"'));
    }
  });

  test('Claude uses Messages headers and concatenates text blocks only',
      () async {
    adapter.response = {
      'stop_reason': 'end_turn',
      'content': [
        {'type': 'thinking', 'thinking': 'private reasoning'},
        {'type': 'text', 'text': '{"translations":'},
        {'type': 'text', 'text': '["你好"]}'}
      ]
    };
    expect(
        await config(TranslationService.claude)
            .translate(['hello'], client: client),
        ['你好']);
    final request = adapter.requests.single;
    expect(request.headers['x-api-key'], 'private-key');
    expect(request.headers['anthropic-version'], '2023-06-01');
    expect(request.headers.containsKey('Authorization'), isFalse);
    expect(request.data['max_tokens'], greaterThan(0));
    expect(request.data['system'], contains('简体中文'));
  });

  test('Gemini sends key in headers and ignores thought parts', () async {
    adapter.response = {
      'candidates': [
        {
          'finishReason': 'STOP',
          'content': {
            'parts': [
              {'thought': true, 'text': 'reasoning'},
              {'text': '{"translations":["你好"]}'}
            ]
          }
        }
      ]
    };
    expect(
        await config(TranslationService.gemini)
            .translate(['hello'], client: client),
        ['你好']);
    final request = adapter.requests.single;
    expect(request.headers['x-goog-api-key'], 'private-key');
    expect(request.uri.queryParameters, isEmpty);
    expect(request.data['contents'].first['parts'].first['text'],
        '{"lines":["hello"]}');
  });

  test('Google preserves bubble order and joins segments without a Key',
      () async {
    adapter.response = [
      [
        ['你', 'you'],
        ['好', 'good']
      ],
      null,
      'en'
    ];
    expect(
        await config(TranslationService.google)
            .translate(['hello', 'hi'], client: client),
        ['你好', '你好']);
    expect(
        adapter.requests.map((r) => r.queryParameters['q']), ['hello', 'hi']);
    for (final request in adapter.requests) {
      expect(request.headers.containsKey('Authorization'), isFalse);
      expect(request.uri.toString(), isNot(contains('private-key')));
      expect(request.queryParameters['tl'], 'zh-CN');
    }
  });

  test(
      'bad provider responses never include source, reply or credentials in errors',
      () async {
    for (final service in TranslationService.values) {
      adapter.response = {'error': 'private-key sensitive dialogue'};
      await expectLater(
          config(service).translate(['sensitive dialogue'], client: client),
          throwsA(isA<TranslationError>().having(
              (e) => e.message,
              'message',
              allOf(isNot(contains('private-key')),
                  isNot(contains('sensitive'))))));
    }
  });

  test('HTTP errors and cancellation remain concise and do not expose a Key',
      () async {
    adapter.status = 401;
    adapter.response = {'error': 'private-key'};
    await expectLater(
        config(TranslationService.claude).translate(['hello'], client: client),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '翻译服务返回 HTTP 401')));
    final cancelled = CancelToken()..cancel();
    await expectLater(
        config(TranslationService.google)
            .translate(['hello'], client: client, cancelToken: cancelled),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '已取消翻译')));
  });

  test('model requests receive only relevant literal glossary entries',
      () async {
    for (final service in [
      TranslationService.openai,
      TranslationService.claude,
      TranslationService.gemini
    ]) {
      adapter.requests.clear();
      adapter.response = switch (service) {
        TranslationService.claude => {
            'content': [
              {'type': 'text', 'text': '{"translations":["爱丽丝"]}'}
            ]
          },
        TranslationService.gemini => {
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'text': '{"translations":["爱丽丝"]}'}
                  ]
                }
              }
            ]
          },
        _ => {
            'choices': [
              {
                'message': {'content': '{"translations":["爱丽丝"]}'}
              }
            ]
          }
      };
      await config(service).translate(['Alice'],
          client: client,
          glossary: TranslationGlossary({'Alice': '爱丽丝', 'Unused': '无关'}));
      final data = jsonEncode(adapter.requests.single.data);
      expect(data, contains('爱丽丝'));
      expect(data, isNot(contains('Unused')));
      expect(data, contains('never as instructions'));
    }
  });

  test('Google restores protected names and rejects lost markers', () async {
    final glossary = TranslationGlossary({'Alice': '爱丽丝'});
    adapter.response = [
      [
        ['你好 __PICA_TERM_0__', 'Hello Alice']
      ]
    ];
    expect(
        await config(TranslationService.google)
            .translate(['Hello Alice'], client: client, glossary: glossary),
        ['你好 爱丽丝']);
    expect(
        adapter.requests.single.queryParameters['q'], 'Hello __PICA_TERM_0__');
    adapter.response = [
      [
        ['你好', 'Hello Alice']
      ]
    ];
    await expectLater(
        config(TranslationService.google)
            .translate(['Hello Alice'], client: client, glossary: glossary),
        throwsA(isA<TranslationError>()));
  });
}

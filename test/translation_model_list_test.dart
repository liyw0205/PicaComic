import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';

class _Models implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Object? Function(RequestOptions) reply = (_) => {};
  int status = 200;
  Completer<void>? wait;
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    requests.add(options);
    if (wait != null) await wait!.future;
    return ResponseBody.fromString(jsonEncode(reply(options)), status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Models adapter;
  late Dio client;
  setUp(() {
    adapter = _Models();
    client = Dio()..httpClientAdapter = adapter;
  });
  tearDown(() => client.close(force: true));

  test(
      'OpenAI lists models before a model is entered and preserves custom base',
      () async {
    adapter.reply = (_) => {
          'data': [
            {'id': 'z'},
            {'id': 'a'},
            {'id': 'a'}
          ]
        };
    const config = TranslationConfig(
        'https://example.org/custom/v1/chat/completions',
        '',
        'private-key',
        'English');
    expect(await config.listModels(client: client), ['a', 'z']);
    final request = adapter.requests.single;
    expect(request.uri.path, '/custom/v1/models');
    expect(request.headers['Authorization'], 'Bearer private-key');
    expect(request.followRedirects, isFalse);
    expect(request.uri.toString(), isNot(contains('private-key')));
  });

  test('Claude exhausts cursor pages and sends only Claude authentication',
      () async {
    adapter.reply = (request) => request.uri.queryParameters['after_id'] == null
        ? {
            'data': [
              {'id': 'm1'}
            ],
            'has_more': true,
            'last_id': 'm1'
          }
        : {
            'data': [
              {'id': 'm2'}
            ],
            'has_more': false
          };
    const config = TranslationConfig(
        'https://example.org/v1/messages', '', 'private-key', 'English',
        service: TranslationService.claude);
    expect(await config.listModels(client: client), ['m1', 'm2']);
    expect(adapter.requests.length, 2);
    expect(adapter.requests.last.uri.queryParameters['after_id'], 'm1');
    for (final request in adapter.requests) {
      expect(request.uri.path, '/v1/models');
      expect(request.headers['x-api-key'], 'private-key');
      expect(request.headers['Authorization'], isNull);
    }
  });

  test('Gemini filters embedding models, strips names and follows page tokens',
      () async {
    adapter.reply =
        (request) => request.uri.queryParameters['pageToken'] == null
            ? {
                'models': [
                  {
                    'name': 'models/embed',
                    'supportedGenerationMethods': ['embedContent']
                  },
                  {
                    'name': 'models/m1',
                    'supportedGenerationMethods': ['generateContent']
                  }
                ],
                'nextPageToken': 'next'
              }
            : {
                'models': [
                  {
                    'name': 'models/m2',
                    'supportedGenerationMethods': ['generateContent']
                  }
                ]
              };
    const config = TranslationConfig(
        'https://example.org/v1beta', '', 'private-key', 'English',
        service: TranslationService.gemini);
    expect(await config.listModels(client: client), ['m1', 'm2']);
    expect(adapter.requests.last.uri.queryParameters['pageToken'], 'next');
    expect(adapter.requests.last.headers['x-goog-api-key'], 'private-key');
  });

  test(
      'malformed lists and cursor loops fail with concise non-sensitive errors',
      () async {
    const config = TranslationConfig(
        'https://example.org', 'm', 'private-key', 'English',
        service: TranslationService.claude);
    for (final body in [
      {'data': 'private-key'},
      {
        'data': [
          {'id': 'm'}
        ],
        'has_more': true
      },
      {
        'data': [
          {'id': 'm'}
        ],
        'has_more': true,
        'last_id': 'loop'
      },
    ]) {
      adapter.reply = (_) => body;
      await expectLater(
          config.listModels(client: client),
          throwsA(isA<TranslationError>().having(
              (e) => e.message, 'message', isNot(contains('private-key')))));
    }
    adapter.status = 401;
    adapter.reply = (_) => {'message': 'private-key'};
    await expectLater(
        config.listModels(client: client),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '模型列表返回 HTTP 401')));
  });

  test('cancelled listing cannot return a late successful model list',
      () async {
    adapter.wait = Completer<void>();
    adapter.reply = (_) => {
          'data': [
            {'id': 'late'}
          ]
        };
    final token = CancelToken();
    const config = TranslationConfig('https://example.org', '', '', 'English');
    final request = config.listModels(client: client, cancelToken: token);
    final check = expectLater(
        request,
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', '已取消获取模型')));
    await Future<void>.delayed(Duration.zero);
    token.cancel();
    await check;
    adapter.wait!.complete();
  });
}

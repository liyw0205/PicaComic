import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/saucenao.dart';
import 'package:pica_comic/network/source_network_policy.dart';

import 'fixtures/saucenao_fixture.dart';

class _Transport extends AppHttpAdapter {
  _Transport() : super(false);
  final requests = <RequestOptions>[];
  int status = 200;
  bool fail = false;
  @override
  Future<ResponseBody> fetchOnce(RequestOptions options,
      Stream<Uint8List>? stream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (fail)
      throw DioException(
          requestOptions: options, type: DioExceptionType.connectionError);
    return ResponseBody.fromString(sauceNaoEmptyHtml, status);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SourceNetworkPolicy.instance.reset();
    final settings = List<String>.from(appdata.settings);
    final overrides = HttpOverrides.current;
    final proxy = proxyHttpOverrides;
    appdata.settings[8] = '';
    appdata.settings[91] = '0';
    addTearDown(() {
      appdata.settings = settings;
      HttpOverrides.global = overrides;
      proxyHttpOverrides = proxy;
    });
  });

  test('real HTTP adapter does not retry thumbnail server errors', () async {
    final transport = _Transport()..status = 500;
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = transport);
    addTearDown(client.close);
    await expectLater(
        client.thumbnail(
            Uri.parse('https://nhentai.net/thumb.png'), CancelToken()),
        throwsA(isA<SauceNaoError>().having(
            (e) => e.failure, 'failure', SauceNaoFailure.invalidResponse)));
    expect(transport.requests, hasLength(1));
  });

  test('real HTTP adapter does not retry thumbnail connection failures',
      () async {
    final transport = _Transport()..fail = true;
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = transport);
    addTearDown(client.close);
    await expectLater(
        client.thumbnail(
            Uri.parse('https://nhentai.net/thumb.png'), CancelToken()),
        throwsA(isA<SauceNaoError>()
            .having((e) => e.failure, 'failure', SauceNaoFailure.network)));
    expect(transport.requests, hasLength(1));
  });

  test(
      'search and thumbnail policy budgets are bounded and isolated from comic hosts',
      () async {
    final transport = _Transport();
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = transport);
    addTearDown(client.close);
    await client.search(SauceNaoUrl.parse('https://example.com/input.png'),
        SauceNaoConfig(), CancelToken());
    await expectLater(
        client.thumbnail(
            Uri.parse('https://nhentai.net/thumb.png'), CancelToken()),
        throwsA(isA<SauceNaoError>()));
    final policy = SourceNetworkPolicy.instance;
    final keys = transport.requests.map(policy.keyFor).toList();
    expect(keys.toSet(), hasLength(2));
    for (final key in keys) {
      expect(key, startsWith('tool:saucenao'));
      final config = policy.configFor(key);
      expect(config.maxRetries, 0);
      expect(config.maxResponseBytes, 2 * 1024 * 1024);
      expect(config.maxConcurrent, 2);
    }
    expect(policy.configFor('host:nhentai.net').maxResponseBytes,
        32 * 1024 * 1024);
  });
}

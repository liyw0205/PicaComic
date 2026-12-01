import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/nhentai_network/login_api.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object data, [int status = 200]) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );

void main() {
  test('PoW checks leading bits, including byte and digest boundaries', () {
    expect(hasNhentaiPowBits([0x7f], 1), isTrue);
    expect(hasNhentaiPowBits([0x7f], 2), isFalse);
    expect(hasNhentaiPowBits([0, 0x7f], 9), isTrue);
    expect(hasNhentaiPowBits([0, 0x80], 9), isFalse);
    expect(hasNhentaiPowBits(List.filled(32, 0), 256), isTrue);
    expect(hasNhentaiPowBits([0], 9), isFalse);
    expect(hasNhentaiPowBits([255], 0), isTrue);
    expect(hasNhentaiPowBits([0], -1), isFalse);
  });

  test('PoW solver returns a valid SHA-256 nonce off the UI isolate', () async {
    final nonce = await solveNhentaiPow('fixture-challenge', 8);
    final digest = sha256.convert(utf8.encode('fixture-challenge$nonce')).bytes;
    expect(digest.first, 0);
    expect(int.parse(nonce), greaterThanOrEqualTo(0));
  });

  test('zero difficulty does not require computing a nonce', () async {
    expect(await solveNhentaiPow('', 0), '');
  });

  test('invalid or exhausted PoW fails with a bounded calculation', () async {
    for (final difficulty in [-1, 257]) {
      expect(() => solveNhentaiPow('fixture', difficulty),
          throwsA(isA<FormatException>()));
    }
    expect(() => solveNhentaiPow('', 1), throwsA(isA<FormatException>()));
    await expectLater(solveNhentaiPow('fixture', 256, maxIterations: 1),
        throwsA(isA<FormatException>()));
  });

  late Dio dio;
  late NhentaiLoginApi api;
  late CancelToken cancelToken;
  setUp(() {
    dio = Dio();
    api = NhentaiLoginApi(dio: dio, baseUrl: 'https://nhentai.net');
    cancelToken = CancelToken();
  });
  tearDown(() => dio.close(force: true));

  test('CAPTCHA config is loaded from the official endpoint', () async {
    final adapter = _Adapter((_) async =>
        _json({'provider': 'turnstile', 'site_key': 'fixture-site-key'}));
    dio.httpClientAdapter = adapter;
    final config = await api.getCaptchaConfig(cancelToken);
    expect(config.provider, 'turnstile');
    expect(config.siteKey, 'fixture-site-key');
    expect(adapter.requests.single.uri.path, '/api/v2/captcha');
  });

  test('login gets a fresh challenge and sends official JSON fields', () async {
    var challenge = 0;
    final adapter = _Adapter((options) async {
      if (options.uri.path == '/api/v2/pow') {
        expect(options.queryParameters, {'action': 'login'});
        return _json({'challenge': 'fixture-${++challenge}', 'difficulty': 0});
      }
      expect(options.method, 'POST');
      expect(options.uri.path, '/api/v2/auth/login');
      expect(options.contentType, Headers.jsonContentType);
      expect(options.data, {
        'username': 'fixture@example.test',
        'password': ' password with spaces ',
        'captcha_response': 'fixture-captcha',
        'pow_challenge': 'fixture-$challenge',
        'pow_nonce': '',
      });
      return _json({
        'access_token': 'fixture-access',
        'refresh_token': 'fixture-refresh'
      });
    });
    dio.httpClientAdapter = adapter;
    for (var attempt = 0; attempt < 2; attempt++) {
      final tokens = await api.login(
        username: ' fixture@example.test ',
        password: ' password with spaces ',
        captchaResponse: 'fixture-captcha',
        cancelToken: cancelToken,
      );
      expect(tokens.accessToken, 'fixture-access');
      expect(tokens.refreshToken, 'fixture-refresh');
    }
    expect(challenge, 2);
    expect(adapter.requests.length, 4);
  });

  test('blank input is rejected without a network request', () async {
    final adapter = _Adapter((_) async => _json({}));
    dio.httpClientAdapter = adapter;
    await expectLater(
        api.login(
            username: ' ',
            password: 'fixture',
            captchaResponse: '',
            cancelToken: cancelToken),
        throwsA(isA<FormatException>()));
    expect(adapter.requests, isEmpty);
  });

  for (final data in [
    {},
    {'challenge': 'fixture', 'difficulty': '17'},
    {'challenge': 'fixture', 'difficulty': -1},
    {'challenge': '', 'difficulty': 1},
  ]) {
    test('malformed PoW cannot submit credentials: $data', () async {
      final adapter = _Adapter((_) async => _json(data));
      dio.httpClientAdapter = adapter;
      await expectLater(
          api.login(
              username: 'fixture',
              password: 'fixture',
              captchaResponse: 'fixture',
              cancelToken: cancelToken),
          throwsA(isA<FormatException>()));
      expect(adapter.requests.map((r) => r.uri.path), ['/api/v2/pow']);
    });
  }

  test('cancellation during a challenge prevents the login POST', () async {
    final started = Completer<void>();
    final release = Completer<ResponseBody>();
    final adapter = _Adapter((_) {
      started.complete();
      return release.future;
    });
    dio.httpClientAdapter = adapter;
    final login = api.login(
        username: 'fixture',
        password: 'fixture',
        captchaResponse: 'fixture',
        cancelToken: cancelToken);
    final check = expectLater(login, throwsA(isA<DioException>()));
    await started.future;
    cancelToken.cancel();
    release.complete(_json({'challenge': '', 'difficulty': 0}));
    await check;
    expect(adapter.requests.map((r) => r.uri.path), ['/api/v2/pow']);
  });

  test('HTML, missing, null and non-string tokens are never accepted', () {
    for (final data in [
      '<html>challenge</html>',
      {},
      {'access_token': 'null', 'refresh_token': 'fixture'},
      {'access_token': 'fixture', 'refresh_token': ''},
      {'access_token': 123, 'refresh_token': 'fixture'},
    ]) {
      expect(() => NhentaiLoginTokens.fromJson(data),
          throwsA(isA<FormatException>()));
    }
  });

  test('error messages classify failures without echoing sensitive responses',
      () {
    for (final entry in {
      401: '登录失败：用户名或密码错误',
      403: '验证未通过，请重新验证',
      429: '登录请求太频繁，请稍后再试',
    }.entries) {
      final request = RequestOptions(path: '/auth/login');
      final error = DioException(
          requestOptions: request,
          response: Response(
              requestOptions: request,
              statusCode: entry.key,
              data: {'error': 'secret password fixture'}));
      expect(nhentaiLoginErrorText(error), entry.value);
    }
  });
}

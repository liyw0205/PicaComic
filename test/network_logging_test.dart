import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.statusCode, this.body, {this.extraHeaders = const {}});

  final int statusCode;
  final String body;
  final Map<String, List<String>> extraHeaders;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    return ResponseBody.fromBytes(
      utf8.encode(body),
      statusCode,
      headers: {
        'content-type': ['application/json'],
        'set-cookie': ['session=private'],
        ...extraHeaders,
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ResponseAdapter implements HttpClientAdapter {
  _ResponseAdapter(
      {required this.headers, this.body = 'blocked', this.statusCode = 403});

  final Map<String, List<String>> headers;
  final String body;
  final int statusCode;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    return ResponseBody.fromString(body, statusCode, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('URLs remove credentials and redact secret parameters', () {
    final url = safeNetworkUrl(
        'https://user:password@example.org/path?access_token=private&rkey=private&imgkey=private&showkey=private&mpvkey=private&image_key=private&x-key=private&file_id=private&sid=private&jwt=private&code=private&state=private&nonce=private&csrf_token=private&page=2#private');
    expect(url, isNot(contains('private')));
    expect(url, isNot(contains('password')));
    expect(Uri.parse(url).queryParameters['page'], '2');
  });

  test('app link and proxy log URLs omit credentials', () {
    final appLink = safeNetworkUrl(
      'https://e-hentai.org/g/123/abc/?token=private&page=4#private',
    );
    final proxy = safeNetworkUrl(
      'socks5://proxy-user:proxy-password@proxy.example.org:1080',
    );

    expect(appLink, contains('page=4'));
    expect(appLink, isNot(contains('private')));
    expect(proxy, 'socks5://proxy.example.org:1080');
    expect(proxy, isNot(contains('proxy-password')));
  });

  test('EH image keys in path segments are redacted', () {
    final url = safeNetworkUrl(
      'https://ehgt.org/s/private-img-key/123456-7?nl=public-page-key',
    );

    expect(url, isNot(contains('private-img-key')));
    expect(url, contains('/s/%3Credacted%3E/123456-7'));
    expect(url, contains('nl=public-page-key'));
  });

  test('headers redact request, response and API credentials', () {
    final headers = safeNetworkHeaders({
      'Authorization': 'private',
      'Cookie': 'private',
      'Set-Cookie': ['private'],
      'invalid-cookie': ['private'],
      'X-Api-Key': 'private',
      'X-Auth-Key': 'private',
      'X-Signature': 'private',
      'X-Key': 'private',
      'Location': ['https://example.org/?token=private'],
      'Content-Location': 'https://example.org/?sid=private',
      'X-Request-URI': '/download?jwt=private',
      'Link': '<https://example.org/?code=private>; rel="next"',
      'Content-Type': 'application/json',
    });
    expect(headers.toString(), isNot(contains('private')));
    expect(headers['Content-Type'], 'application/json');
  });

  test('response logs never serialize authentication body values', () {
    LogManager.clear();
    final dio = Dio()
      ..httpClientAdapter =
          _JsonAdapter(200, '{"refresh":"private","value":"private"}')
      ..interceptors.add(MyLogInterceptor());
    addTearDown(() => dio.close(force: true));

    return dio
        .get<Map<String, dynamic>>(
      'https://example.org/auth/refresh',
      options: Options(responseType: ResponseType.json),
    )
        .then((_) {
      expect(LogManager.logs.last.content, isNot(contains('private')));
      LogManager.clear();
    });
  });

  test('error logs omit exception details and redact request secrets',
      () async {
    LogManager.clear();
    final dio = Dio()
      ..httpClientAdapter =
          _JsonAdapter(403, '{"error":"private"}', extraHeaders: {
        'cf-mitigated': ['challenge'],
      })
      ..interceptors.add(MyLogInterceptor());
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<Map<String, dynamic>>(
        'https://example.org/image?token=private&rkey=private',
        options: Options(responseType: ResponseType.json),
      ),
      throwsA(isA<DioException>()),
    );

    final content = LogManager.logs.last.content;
    expect(content, contains('https://example.org/image'));
    expect(content, contains('403'));
    expect(content, contains('cf-mitigated: [challenge]'));
    expect(content, contains('set-cookie: <redacted>'));
    expect(content, contains('response body:<Map entries:1>'));
    expect(content, isNot(contains('private')));
    LogManager.clear();
  });

  test('binary and text payloads only report size', () {
    expect(networkPayloadSummary('private'), '<Text length:7>');
    expect(networkPayloadSummary([1, 2, 3]), '<List length:3>');
    expect(safeNetworkError('private'), 'String(length:7)');
  });

  test('network error summaries omit messages and redact request secrets', () {
    final error = DioException(
      requestOptions: RequestOptions(
        path: 'https://example.org/image?token=private&rkey=private&page=3',
      ),
      message: 'private response body',
      error: 'private transport detail',
      response: Response(
        requestOptions:
            RequestOptions(path: 'https://example.org/image?token=private'),
        statusCode: 403,
        data: 'private response body',
      ),
    );

    final summary = safeNetworkError(error);
    expect(summary, contains('GET https://example.org/image'));
    expect(summary, contains('status:403'));
    expect(summary, contains('page=3'));
    expect(summary, isNot(contains('private')));
  });

  test('free-form log export redaction reuses network secret rules', () {
    const secret = 'private-log-secret';
    final text = redactLogText(
      'GET https://user:$secret@example.org/file?token=$secret&page=3\n'
      'X-Api-Key: $secret\nBearer $secret\n{"token":"$secret"}',
    );

    expect(text, isNot(contains(secret)));
    expect(text, contains('page=3'));
    expect(text, contains('X-Api-Key: <redacted>'));
    expect(text, contains('Bearer <redacted>'));
    expect(text, contains('"token":<redacted>'));
  });

  test('free-form URL redaction leaves surrounding map punctuation intact', () {
    expect(
      redactLogText('Referer: https://missav.ai/}'),
      'Referer: https://missav.ai/}',
    );
  });

  test('Cloudflare challenge errors expose the challenge URL', () async {
    final dio = Dio()
      ..httpClientAdapter = _ResponseAdapter(
        headers: <String, List<String>>{
          'cf-mitigated': <String>['challenge'],
        },
      )
      ..interceptors.add(CloudflareInterceptor());
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<void>('https://example.org/protected'),
      throwsA(isA<CloudflareException>().having(
        (error) => error.url,
        'url',
        'https://example.org/protected',
      )),
    );
  });

  test('configured Cloudflare hosts recognize challenge HTML without header',
      () async {
    final dio = Dio(BaseOptions(responseType: ResponseType.plain))
      ..httpClientAdapter = _ResponseAdapter(
        headers: const {},
        body:
            '<script src="/cdn-cgi/challenge-platform/h/g/orchestrate.js"></script>',
      )
      ..interceptors
          .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<String>('https://www.missav.ai/ja/new-releases?page=1'),
      throwsA(isA<CloudflareException>().having(
        (error) => error.url,
        'url',
        'https://www.missav.ai/ja/new-releases?page=1',
      )),
    );
  });

  test('ordinary 403 responses from configured hosts remain Dio errors',
      () async {
    final dio = Dio()
      ..httpClientAdapter = _ResponseAdapter(headers: const {})
      ..interceptors
          .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<void>('https://missav.ai/ja/new-releases'),
      throwsA(isA<DioException>().having(
        (error) => error,
        'not Cloudflare challenge',
        isNot(isA<CloudflareException>()),
      )),
    );
  });

  test('accepted status responses still expose a Cloudflare challenge',
      () async {
    final dio = Dio(BaseOptions(
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ))
      ..httpClientAdapter = _ResponseAdapter(
        headers: const {},
        body: '<script>window._cf_chl_opt = {};</script>',
      )
      ..interceptors
          .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
    addTearDown(() => dio.close(force: true));
    await expectLater(dio.get<String>('https://missav.ai/ja/new-releases'),
        throwsA(isA<CloudflareException>()));
  });

  test('successful pages with background Cloudflare JS are not challenges',
      () async {
    final dio = Dio(BaseOptions(responseType: ResponseType.plain))
      ..httpClientAdapter = _ResponseAdapter(
        statusCode: 200,
        headers: const {},
        body: '<title>MissAV</title>'
            '<script src="/cdn-cgi/challenge-platform/scripts/jsd/main.js">'
            '</script>',
      )
      ..interceptors
          .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
    addTearDown(() => dio.close(force: true));
    expect((await dio.get<String>('https://missav.ai/')).statusCode, 200);
  });

  test('200 and 503 standalone challenge pages are recognized', () async {
    for (final status in [200, 503]) {
      final dio = Dio(BaseOptions(responseType: ResponseType.plain))
        ..httpClientAdapter = _ResponseAdapter(
          statusCode: status,
          headers: const {},
          body: '<title>Just a moment...</title>'
              '<script>window._cf_chl_opt = {};</script>',
        )
        ..interceptors
            .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
      addTearDown(() => dio.close(force: true));
      await expectLater(dio.get<String>('https://missav.ai/ja/new-releases'),
          throwsA(isA<CloudflareException>()));
    }
  });

  test('challenge HTML fallback does not match lookalike hosts', () async {
    for (final host in [
      'other.test',
      'missav.ai.other.test',
      'evilmissav.ai'
    ]) {
      final dio = Dio(BaseOptions(responseType: ResponseType.plain))
        ..httpClientAdapter = _ResponseAdapter(
          headers: const {},
          body: '<script>window._cf_chl_opt = {};</script>',
        )
        ..interceptors
            .add(CloudflareInterceptor(challengeHosts: const {'missav.ai'}));
      addTearDown(() => dio.close(force: true));
      await expectLater(
        dio.get<String>('https://$host/'),
        throwsA(isA<DioException>().having((error) => error, 'not challenge',
            isNot(isA<CloudflareException>()))),
      );
    }
  });

  test('clearance reuses its own origin UA without duplicate headers',
      () async {
    SharedPreferences.setMockInitialValues({
      'cloudflare.userAgent.https://missav.ai': 'verified-missav-agent',
      'cloudflare.userAgent.https://other.test': 'other-agent',
    });
    final dio = Dio(BaseOptions(headers: {
      'Cookie': 'cf_clearance=fixture',
      'User-Agent': 'original-agent',
    }))
      ..httpClientAdapter = _ResponseAdapter(headers: const {}, statusCode: 200)
      ..interceptors.add(CloudflareInterceptor());
    addTearDown(() => dio.close(force: true));
    final headers =
        (await dio.get<String>('https://missav.ai/')).requestOptions.headers;
    final agents = headers.entries
        .where((entry) => entry.key.toLowerCase() == 'user-agent');
    expect(agents.single.value, 'verified-missav-agent');
  });

  test('cookie values mentioning clearance do not override the request UA',
      () async {
    final dio = Dio(BaseOptions(headers: {
      'Cookie': 'session=cf_clearance=fixture',
      'User-Agent': 'original-agent',
    }))
      ..httpClientAdapter = _ResponseAdapter(headers: const {}, statusCode: 200)
      ..interceptors.add(CloudflareInterceptor());
    addTearDown(() => dio.close(force: true));
    expect(
        (await dio.get<String>('https://missav.ai/'))
            .requestOptions
            .headers['User-Agent'],
        'original-agent');
  });

  test('concurrent Cloudflare prompts share one verification flow', () async {
    final coordinator = CloudflareVerificationCoordinator();
    final completion = Completer<bool>();
    var starts = 0;
    final uri = Uri.parse('https://missav.ai/ja/new-releases?page=1');

    final first = coordinator.run(uri, () {
      starts++;
      return completion.future;
    });
    final second = coordinator.run(uri, () async {
      starts++;
      return true;
    });

    expect(starts, 1);
    completion.complete(true);
    expect(await first, isTrue);
    expect(await second, isTrue);

    expect(
      await coordinator.run(uri, () async {
        starts++;
        return false;
      }),
      isFalse,
    );
    expect(starts, 2);
  });

  test('Cloudflare completion is delivered only once', () {
    final gate = CloudflareCompletionGate();

    expect(gate.tryComplete(), isTrue);
    expect(gate.tryComplete(), isFalse);
  });

  test('duplicate verification clicks retry each affected loader only once',
      () async {
    final coordinator = CloudflareVerificationCoordinator();
    final completion = Completer<bool>();
    var firstRetries = 0;
    var secondRetries = 0;
    void firstRetry() => firstRetries++;
    void secondRetry() => secondRetries++;
    final uri = Uri.parse('https://missav.ai/');
    final first =
        coordinator.run(uri, () => completion.future, onVerified: firstRetry);
    final duplicate =
        coordinator.run(uri, () async => false, onVerified: firstRetry);
    final other =
        coordinator.run(uri, () async => false, onVerified: secondRetry);
    completion.complete(true);
    expect(await Future.wait([first, duplicate, other]), [true, true, true]);
    expect(firstRetries, 1);
    expect(secondRetries, 1);
  });

  test('cancelled and failed verification flows release the coordinator',
      () async {
    final coordinator = CloudflareVerificationCoordinator();
    final uri = Uri.parse('https://missav.ai/');
    expect(
        await coordinator.run(uri, () async => false,
            onVerified: () => fail('retried a cancelled challenge')),
        isFalse);
    await expectLater(
        coordinator.run(uri, () => throw StateError('not available')),
        throwsStateError);
    expect(await coordinator.run(uri, () async => true), isTrue);
  });

  test('Cloudflare cookies are not accepted before clearance is issued',
      () async {
    var challengeChecks = 0;

    final cookies = await verifiedCloudflareCookies(
      uri: Uri.parse('https://missav.ai/'),
      readCookies: () async => [Cookie('session', 'fixture')],
      isVerifiedPage: () async {
        challengeChecks++;
        return true;
      },
    );

    expect(cookies, isNull);
    expect(challengeChecks, 0);
  });

  test('Cloudflare rejects empty clearance cookies', () async {
    final cookies = await verifiedCloudflareCookies(
      uri: Uri.parse('https://missav.ai/'),
      readCookies: () async => [Cookie('cf_clearance', '')],
      isVerifiedPage: () async => true,
    );

    expect(cookies, isNull);
  });

  test('Cloudflare clearance is not accepted while challenge is still active',
      () async {
    final cookies = await verifiedCloudflareCookies(
      uri: Uri.parse('https://missav.ai/'),
      readCookies: () async => [
        Cookie('cf_clearance', 'fixture-clearance'),
        Cookie('session', 'fixture-session'),
      ],
      isVerifiedPage: () async => false,
    );

    expect(cookies, isNull);
  });

  test('Cloudflare cookies are accepted only after challenge page exits',
      () async {
    final cookies = await verifiedCloudflareCookies(
      uri: Uri.parse('https://missav.ai/'),
      readCookies: () async => [
        Cookie('cf_clearance', 'fixture-clearance'),
        Cookie('session', 'fixture-session'),
      ],
      isVerifiedPage: () async => true,
    );

    expect({
      for (final cookie in cookies!) cookie.name: cookie.value
    }, {
      'cf_clearance': 'fixture-clearance',
      'session': 'fixture-session',
    });
  });

  test('expired, foreign and path-mismatched clearance is not verified',
      () async {
    for (final clearance in [
      Cookie('cf_clearance', 'expired')
        ..expires = DateTime.now().subtract(const Duration(seconds: 1)),
      Cookie('cf_clearance', 'foreign')..domain = '.other.test',
      Cookie('cf_clearance', 'wrong-path')..path = '/account',
    ]) {
      final cookies = await verifiedCloudflareCookies(
        uri: Uri.parse('https://missav.ai/ja/new-releases'),
        readCookies: () async => [clearance],
        isVerifiedPage: () async => fail('checked invalid clearance'),
      );
      expect(cookies, isNull);
    }
  });

  test('verified cookie metadata and existing login survive jar reopen',
      () async {
    final root = await Directory.systemTemp.createTemp('cloudflare-cookies-');
    addTearDown(() => root.delete(recursive: true));
    final path = '${root.path}/cookies.db';
    final uri = Uri.parse('https://missav.ai/ja/new-releases');
    final clearance = Cookie('cf_clearance', 'fixture-clearance')
      ..domain = '.missav.ai'
      ..path = '/'
      ..expires = DateTime.now().add(const Duration(hours: 2))
      ..secure = true
      ..httpOnly = true;
    final verified = await verifiedCloudflareCookies(
      uri: uri,
      readCookies: () async => [clearance],
      isVerifiedPage: () async => true,
    );
    final jar = CookieJarSql(path);
    try {
      jar.saveCookies([Cookie('login', 'kept')], defaultDomain: uri.host);
      jar.saveCookies([Cookie('cf_clearance', 'stale')],
          defaultDomain: uri.host);
      final oldResponseGuard = jar.responseCookieGuard(uri);
      jar.saveVerifiedCookies(uri, verified!,
          replaceNames: const {'cf_clearance'});
      expect(oldResponseGuard(), isFalse);
    } finally {
      jar.dispose();
    }
    final reopened = CookieJarSql(path);
    addTearDown(reopened.dispose);
    expect(reopened.containsCookie(clearance), isTrue);
    expect(reopened.loadForRequestCookieHeader(uri), contains('login=kept'));
    expect(reopened.loadForRequestCookieHeader(uri),
        contains('cf_clearance=fixture-clearance'));
    expect(
        reopened
            .loadForRequest(uri)
            .where((cookie) => cookie.name == 'cf_clearance'),
        hasLength(1));
    expect(
        reopened
            .loadForRequest(Uri.parse('http://missav.ai/'))
            .where((cookie) => cookie.name == 'cf_clearance'),
        isEmpty);
    expect(reopened.loadForRequest(Uri.parse('https://missav.ai.other.test/')),
        isEmpty);
  });

  test('ordinary 403 responses remain Dio errors', () async {
    final dio = Dio()
      ..httpClientAdapter = _ResponseAdapter(headers: <String, List<String>>{})
      ..interceptors.add(CloudflareInterceptor());
    addTearDown(() => dio.close(force: true));

    await expectLater(
      dio.get<void>('https://example.org/protected'),
      throwsA(isA<DioException>()),
    );
  });
}

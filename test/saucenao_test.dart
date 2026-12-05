import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/saucenao.dart';

import 'fixtures/saucenao_fixture.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  final requests = <RequestOptions>[];
  final bodies = <Uint8List>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? data,
      Future<void>? cancelFuture) async {
    requests.add(options);
    if (data != null) {
      final body = BytesBuilder(copy: false);
      await for (final chunk in data) {
        body.add(chunk);
      }
      bodies.add(body.takeBytes());
    }
    return await respond(options);
  }

  @override
  void close({bool force = false}) {}
}

Matcher fails(SauceNaoFailure failure) =>
    throwsA(isA<SauceNaoError>().having((e) => e.failure, 'failure', failure));

Future<Uint8List> imageBytes() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff269c79), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(16, 24);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HTML keeps hidden and text-only matches and safe distinct links', () {
    final results = parseSauceNaoHtml(sauceNaoResultsHtml);
    expect(results, hasLength(3));
    expect(results.first.title, 'Fixture Gallery Author');
    expect(results.first.similarity, 94.52);
    expect(results.first.thumbnail.toString(),
        'https://saucenao.com/thumb/test.jpg');
    expect(results.first.links.map((e) => e.toString()), [
      'https://nhentai.net/g/123/',
      'https://e-hentai.org/g/123/token/',
    ]);
    expect(results[1].thumbnail, isNull);
    expect(results[1].links.single.host, 'hitomi.la');
    expect(results.last.thumbnail, isNull);
    expect(results.last.links.single.toString(),
        'https://saucenao.com/source/789');
  });

  test('explicit no-result page is not a parse failure', () {
    expect(parseSauceNaoHtml(sauceNaoEmptyHtml), isEmpty);
  });

  for (final html in [
    '',
    '<html>upstream proxy error</html>',
    '<html><title>SauceNAO</title><form action="search.php"></form></html>',
    '<table class="resulttable"><img src="test.jpg"></table>'
  ]) {
    test('unknown or malformed response is not successful no-result: $html',
        () {
      expect(() => parseSauceNaoHtml(html),
          fails(SauceNaoFailure.invalidResponse));
    });
  }

  test('verification and rate limits are distinguishable', () {
    expect(
        () => parseSauceNaoHtml(
            '<title>Just a moment...</title><div id="challenge-running"></div>'),
        fails(SauceNaoFailure.verification));
    expect(
        () => parseSauceNaoHtml(
            '<div class="servererror">Daily Search Limit Exceeded</div>'),
        fails(SauceNaoFailure.rateLimited));
    expect(
        () =>
            parseSauceNaoHtml('<div class="servererror">Invalid API key</div>'),
        fails(SauceNaoFailure.invalidKey));
    expect(
        () => parseSauceNaoHtml(
            '<div class="servererror">Cannot read image</div>'),
        fails(SauceNaoFailure.service));
  });

  test('URL validation rejects schemes, credentials and malformed input', () {
    for (final url in [
      '',
      'https://',
      'ftp://example.com/image',
      'javascript:alert(1)',
      'https://user:secret@example.com/image',
      'file:///tmp/image'
    ]) {
      expect(() => SauceNaoUrl.parse(url), fails(SauceNaoFailure.invalidInput));
    }
    expect(SauceNaoUrl.parse(' https://example.com/a.jpg?x=1 ').uri.toString(),
        'https://example.com/a.jpg?x=1');
  });

  test('multipart URL uses database IDs and carries no source cookies',
      () async {
    final adapter =
        _Adapter((_) => ResponseBody.fromString(sauceNaoEmptyHtml, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await client.search(SauceNaoUrl.parse('https://example.com/image.png'),
        SauceNaoConfig(apiKey: 'test-key', databases: {38, 18}), CancelToken());
    final request = adapter.requests.single;
    expect(request.method, 'POST');
    expect(request.uri.host, 'saucenao.com');
    expect(request.uri.queryParameters['output_type'], '0');
    expect(request.uri.queryParameters['numres'], '10');
    expect(request.uri.queryParameters['hide'], '0');
    expect(request.uri.queryParametersAll['dbs[]'], ['18', '38']);
    expect(request.queryParameters['api_key'], 'test-key');
    expect(Map.fromEntries((request.data as FormData).fields)['url'],
        'https://example.com/image.png');
    expect(utf8.decode(adapter.bodies.single), contains('name="url"'));
    expect(request.headers.keys.map((e) => e.toLowerCase()),
        isNot(contains(anyOf('cookie', 'authorization'))));
    expect(request.followRedirects, isFalse);
  });

  test('file upload keeps original bytes and uses all databases by default',
      () async {
    final original = await imageBytes();
    final image = await SauceNaoImage.prepare('private-name.png', original);
    expect(image.bytes, original);
    expect(image.preview, isNotEmpty);
    final adapter =
        _Adapter((_) => ResponseBody.fromString(sauceNaoResultsHtml, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    expect(await client.search(image, SauceNaoConfig(), CancelToken()),
        hasLength(3));
    final request = adapter.requests.single;
    expect(request.queryParameters['db'], 999);
    expect(request.queryParameters, isNot(contains('api_key')));
    final file = (request.data as FormData).files.single;
    expect(file.key, 'file');
    expect(file.value.length, original.length);
    expect(file.value.filename, 'image.png');
    expect(String.fromCharCodes(adapter.bodies.single),
        contains(String.fromCharCodes(original)));
    expect(String.fromCharCodes(adapter.bodies.single),
        isNot(contains('private-name')));
  });

  for (final entry in {
    429: SauceNaoFailure.rateLimited,
    401: SauceNaoFailure.invalidKey,
    403: SauceNaoFailure.verification,
    500: SauceNaoFailure.service,
    302: SauceNaoFailure.invalidResponse
  }.entries) {
    test('HTTP ${entry.key} is classified without following redirects',
        () async {
      final adapter = _Adapter(
          (_) => ResponseBody.fromString('failure', entry.key, headers: {
                'location': ['https://other.example/search']
              }));
      final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
      addTearDown(client.close);
      await expectLater(
          client.search(SauceNaoUrl.parse('https://example.com/a'),
              SauceNaoConfig(apiKey: 'private-key'), CancelToken()),
          fails(entry.value));
      expect(adapter.requests, hasLength(1));
    });
  }

  test('oversized HTML is bounded while streaming', () async {
    final adapter = _Adapter((_) => ResponseBody(
        Stream.fromIterable([Uint8List(SauceNaoClient.maxHtmlBytes + 1)]),
        200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await expectLater(
        client.search(SauceNaoUrl.parse('https://example.com/a'),
            SauceNaoConfig(), CancelToken()),
        fails(SauceNaoFailure.invalidResponse));
  });

  test('cancel before sending never calls transport', () async {
    final adapter =
        _Adapter((_) => ResponseBody.fromString(sauceNaoEmptyHtml, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    final token = CancelToken()..cancel();
    await expectLater(
        client.search(SauceNaoUrl.parse('https://example.com/a'),
            SauceNaoConfig(), token),
        fails(SauceNaoFailure.cancelled));
    expect(adapter.requests, isEmpty);
  });

  test('cancel while response stream is stalled releases the subscription',
      () async {
    final started = Completer<void>();
    var cancelled = false;
    final response = StreamController<Uint8List>(
        onListen: () => started.complete(), onCancel: () => cancelled = true);
    final adapter = _Adapter((_) => ResponseBody(response.stream, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    final token = CancelToken();
    final query = client.search(
        SauceNaoUrl.parse('https://example.com/a'), SauceNaoConfig(), token);
    final result = expectLater(query, fails(SauceNaoFailure.cancelled));
    await started.future;
    token.cancel();
    await result;
    expect(cancelled, isTrue);
    await response.close();
  });

  test('bad and oversized images fail before upload', () async {
    await expectLater(SauceNaoImage.prepare('bad.png', Uint8List(12)),
        fails(SauceNaoFailure.invalidImage));
    await expectLater(
        SauceNaoImage.prepare('big.png', Uint8List(SauceNaoImage.maxBytes + 1)),
        fails(SauceNaoFailure.imageTooLarge));
  });

  test('plain error output cannot contain an input or credential', () {
    expect(const SauceNaoError(SauceNaoFailure.network).toString(),
        isNot(contains('private-key')));
    expect(utf8.encode(sauceNaoResultsHtml).length,
        lessThan(SauceNaoClient.maxHtmlBytes));
  });

  test('thumbnail GET is isolated and returns a decoded preview', () async {
    final bytes = await imageBytes();
    final adapter = _Adapter((_) => ResponseBody.fromBytes(bytes, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    final preview = await client.thumbnail(
        Uri.parse('https://nhentai.net/thumb.png'), CancelToken());
    final codec = await ui.instantiateImageCodec(preview);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 16);
    expect(frame.image.height, 24);
    frame.image.dispose();
    codec.dispose();
    final request = adapter.requests.single;
    expect(request.method, 'GET');
    expect(request.followRedirects, isFalse);
    expect(request.uri.queryParameters, isEmpty);
    expect(request.headers.keys.map((e) => e.toLowerCase()),
        isNot(contains(anyOf('cookie', 'authorization'))));
    expect(request.headers['user-agent'], isNotEmpty);
    expect(adapter.bodies, isEmpty);
  });

  test('thumbnail rejects unsafe URLs and cancellation before transport',
      () async {
    final adapter = _Adapter((_) => ResponseBody.fromString('bad', 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await expectLater(
        client.thumbnail(Uri.parse('file:///private'), CancelToken()),
        fails(SauceNaoFailure.invalidInput));
    await expectLater(
        client.thumbnail(
            Uri.parse('https://example.com/a'), CancelToken()..cancel()),
        fails(SauceNaoFailure.cancelled));
    expect(adapter.requests, isEmpty);
  });

  test('bad thumbnail does not become an image', () async {
    final adapter =
        _Adapter((_) => ResponseBody.fromString('<html>bad</html>', 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await expectLater(
        client.thumbnail(Uri.parse('https://example.com/a'), CancelToken()),
        fails(SauceNaoFailure.invalidImage));
  });

  test('thumbnail stream is bounded and a redirect is not followed', () async {
    var redirect = false;
    final adapter = _Adapter((_) => redirect
        ? ResponseBody.fromString('', 302, headers: {
            'location': ['https://other.example/image']
          })
        : ResponseBody(
            Stream.value(Uint8List(SauceNaoClient.maxThumbnailBytes + 1)),
            200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    await expectLater(
        client.thumbnail(Uri.parse('https://example.com/a'), CancelToken()),
        fails(SauceNaoFailure.invalidResponse));
    redirect = true;
    await expectLater(
        client.thumbnail(Uri.parse('https://example.com/a'), CancelToken()),
        fails(SauceNaoFailure.invalidResponse));
    expect(adapter.requests, hasLength(2));
  });

  test('cancel stalled thumbnail releases the response stream', () async {
    final started = Completer<void>();
    var cancelled = false;
    final response = StreamController<Uint8List>(
        onListen: () => started.complete(), onCancel: () => cancelled = true);
    final adapter = _Adapter((_) => ResponseBody(response.stream, 200));
    final client = SauceNaoClient(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(client.close);
    final token = CancelToken();
    final result = expectLater(
        client.thumbnail(Uri.parse('https://example.com/a'), token),
        fails(SauceNaoFailure.cancelled));
    await started.future;
    token.cancel();
    await result;
    expect(cancelled, isTrue);
    await response.close();
  });
}

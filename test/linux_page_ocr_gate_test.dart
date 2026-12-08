import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/ocr_model_catalog.dart';
import 'package:pica_comic/foundation/page_translation/translation_models.dart';

import '../tool/verify_linux_page_ocr.dart';

void main() {
  late Directory temporary;
  late HttpServer server;
  late List<int> response;
  late int requests;
  final good = utf8.encode('pinned model fixture');
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('linux-ocr-models-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    response = good;
    requests = 0;
    server.listen((request) async {
      requests++;
      request.response.add(response);
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await temporary.delete(recursive: true);
  });

  List<(String, int, String, String)> files() => [
        (
          'det.onnx',
          good.length,
          sha256.convert(good).toString(),
          'http://127.0.0.1:${server.port}/model'
        )
      ];
  File model() => File('${temporary.path}/det.onnx');
  File part() => File('${temporary.path}/det.onnx.part');
  Future<void> install() => ensureLinuxOcrModels(temporary, files: files());

  test('application and CI share the exact pinned model catalog', () {
    expect(TranslationModels.files, same(ocrModelFiles));
    expect(TranslationModels.base, ocrModelBase);
    expect(ocrModelFiles.map((file) => file.$1),
        ['det.onnx', 'rec.onnx', 'dict.txt']);
    expect(ocrModelFiles.map((file) => file.$2), [4745517, 16631306, 74012]);
    for (final file in ocrModelFiles) {
      expect(file.$3, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(file.$4, startsWith('$ocrModelBase/'));
    }
  });

  test('downloads and verifies a missing model, then reuses verified cache',
      () async {
    await install();
    expect(await model().readAsBytes(), good);
    expect(await part().exists(), isFalse);
    await install();
    expect(requests, 1);
  });

  test('a cache with incorrect length is replaced', () async {
    await model().writeAsString('short');
    await install();
    expect(await model().readAsBytes(), good);
    expect(requests, 1);
  });

  test('same-length corrupted cache is not trusted', () async {
    await model().writeAsBytes(List.filled(good.length, 0));
    await install();
    expect(await model().readAsBytes(), good);
    expect(requests, 1);
  });

  test('bad download hash preserves the previous file and removes partial data',
      () async {
    await model().writeAsString('previous model');
    response = List.filled(good.length, 0);
    await expectLater(install(), throwsFormatException);
    expect(await model().readAsString(), 'previous model');
    expect(await part().exists(), isFalse);
    response = good;
    await install();
    expect(await model().readAsBytes(), good);
    expect(requests, 2);
  });

  test('truncated download is rejected without leaving partial data', () async {
    response = good.sublist(0, good.length - 1);
    await expectLater(install(), throwsFormatException);
    expect(await model().exists(), isFalse);
    expect(await part().exists(), isFalse);
  });

  test('oversized download is rejected and preserves the previous file',
      () async {
    await model().writeAsString('previous model');
    response = [...good, 0];
    await expectLater(install(), throwsA(isA<DioException>()));
    expect(await model().readAsString(), 'previous model');
    expect(await part().exists(), isFalse);
  });
}

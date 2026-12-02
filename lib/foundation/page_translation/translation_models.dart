import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../app.dart';
import '../../network/http_client.dart';
import 'ocr_engine.dart';

class TranslationModels {
  TranslationModels(this.directory);
  final Directory directory;

  static final instance =
      TranslationModels(Directory('${App.dataPath}/translation_models'));
  static const base =
      'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/master';
  static const files = [
    (
      'det.onnx',
      4745517,
      'd2a7720d45a54257208b1e13e36a8479894cb74155a5efe29462512d42f49da9',
      '$base/onnx/PP-OCRv4/det/ch_PP-OCRv4_det_mobile.onnx'
    ),
    (
      'rec.onnx',
      16631306,
      '5825fc7ebf84ae7a412be049820b4d86d77620f204a041697b0494669b1742c5',
      '$base/onnx/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile.onnx'
    ),
    (
      'dict.txt',
      74012,
      'd1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b',
      '$base/paddle/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile/ppocrv5_dict.txt'
    ),
  ];

  OcrModelPaths get paths => OcrModelPaths(
      detector: '${directory.path}/det.onnx',
      recognizer: '${directory.path}/rec.onnx',
      dictionary: '${directory.path}/dict.txt');

  Future<void>? _installing;
  final _verified = <String, DateTime>{};
  Future<void> ensureInstalled() =>
      _installing ??= _install().whenComplete(() => _installing = null);

  Future<void> _install() async {
    await directory.create(recursive: true);
    final client = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 60)));
    try {
      for (final (name, size, hash, url) in files) {
        final file = File('${directory.path}/$name');
        final stat = await file.stat();
        if (stat.size == size && _verified[name] == stat.modified) continue;
        Future<bool> valid(File f) async =>
            await f.exists() &&
            await f.length() == size &&
            (await sha256.bind(f.openRead()).first).toString() == hash;
        if (await valid(file)) {
          _verified[name] = stat.modified;
          continue;
        }
        await setNetworkProxy();
        final part = File('${file.path}.part');
        try {
          final limit = CancelToken();
          await client.download(url, part.path, cancelToken: limit,
              onReceiveProgress: (n, total) {
            if (n > size) limit.cancel('模型大小错误');
          });
          if (!await valid(part)) throw const FormatException('模型校验失败');
          await part.rename(file.path);
          _verified[name] = await file.lastModified();
        } finally {
          if (await part.exists()) await part.delete();
        }
      }
    } finally {
      client.close(force: true);
    }
  }
}

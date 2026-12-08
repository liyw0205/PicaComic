import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../app.dart';
import '../../network/http_client.dart';
import 'ocr_engine.dart';
import 'ocr_model_catalog.dart';

class TranslationModels {
  TranslationModels(this.directory);
  final Directory directory;

  static final instance =
      TranslationModels(Directory('${App.dataPath}/translation_models'));
  static const base = ocrModelBase;
  static const files = ocrModelFiles;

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

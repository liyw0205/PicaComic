import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/page_translation/ocr_model_catalog.dart';
import 'package:pica_comic/foundation/page_translation/ort.dart';

import 'verify_page_ocr.dart' as verification;

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    stderr.writeln('Usage: dart tool/verify_linux_page_ocr.dart '
        'INSTALLED_EXECUTABLE MODEL_DIR OUTPUT_JSON');
    exitCode = 64;
    return;
  }
  if (Abi.current() != Abi.linuxX64) {
    throw UnsupportedError('This gate requires a Linux x64 host');
  }
  final library = OrtRuntime.defaultLibraryPath(executablePath: args[0]);
  final models = Directory(args[1]).absolute;
  await ensureLinuxOcrModels(models);
  stdout.writeln('Verifying installed OCR runtime: $library');
  await verification.main([library, models.path, args[2]]);
  final output = File(args[2]);
  final report =
      jsonDecode(await output.readAsString()) as Map<String, dynamic>;
  report.addAll({
    'hostAbi': Abi.current().toString(),
    'installedExecutable': args[0],
    'library': library,
    'librarySha256':
        (await sha256.bind(File(library).openRead()).first).toString(),
    'modelSha256': {
      for (final file in ocrModelFiles)
        file.$1: (await sha256
                .bind(File(p.join(models.path, file.$1)).openRead())
                .first)
            .toString()
    },
  });
  await output
      .writeAsString(const JsonEncoder.withIndent('  ').convert(report));
}

/// CI uses the shipping model identities without importing Flutter app state.
Future<void> ensureLinuxOcrModels(Directory directory,
    {List<(String, int, String, String)> files = ocrModelFiles}) async {
  await directory.create(recursive: true);
  final client = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60)));
  try {
    for (final (name, size, hash, url) in files) {
      Future<bool> valid(File file) async =>
          await file.exists() &&
          await file.length() == size &&
          (await sha256.bind(file.openRead()).first).toString() == hash;
      final file = File(p.join(directory.path, name));
      if (await valid(file)) continue;
      final part = File('${file.path}.part');
      try {
        final limit = CancelToken();
        await client.download(url, part.path, cancelToken: limit,
            onReceiveProgress: (received, total) {
          if (received > size) limit.cancel('OCR model exceeds pinned size');
        });
        if (!await valid(part)) {
          throw FormatException('OCR model verification failed: $name');
        }
        await part.rename(file.path);
      } finally {
        try {
          await part.delete();
        } on FileSystemException {
          // Cleanup must not mask the download/verification error above.
        }
      }
    }
  } finally {
    client.close(force: true);
  }
}

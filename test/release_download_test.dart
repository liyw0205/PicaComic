import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/release_update.dart';

const name = 'PicaComic-4.3.97-arm64-v8a.apk';
const prefix = '$releasesPage/download/v4.3.97/';
final sample = utf8.encode('test package');
final digest = sha256.convert(sample).toString();

class _Assets implements HttpClientAdapter {
  final files = <String, List<int>>{};
  final requests = <String>[];
  Map<String, Object?> entry(String name) => {
        'name': name,
        'browser_download_url': '$prefix$name',
        'digest': 'sha256:${sha256.convert(files[name]!)}',
        'size': files[name]!.length
      };

  AppRelease release({bool wrongSum = false, bool omitChecks = false}) {
    files[name] = sample;
    files['apk-metadata.json'] = utf8.encode(jsonEncode({
      'buildMode': 'release',
      'versionName': '4.3.97',
      'apks': [
        {
          'name': 'app-arm64-v8a-release.apk',
          'sizeBytes': sample.length,
          'sha256': digest,
          'signerSha256': 'A' * 64
        }
      ]
    }));
    files['SHA256SUMS'] =
        utf8.encode('${wrongSum ? "0" * 64 : digest}  release/$name\n');
    return AppRelease.fromJson({
      'tag_name': 'v4.3.97',
      'assets': [
        for (final key in files.keys)
          if (!omitChecks || key != 'SHA256SUMS') entry(key)
      ]
    });
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    final asset = options.uri.pathSegments.last;
    requests.add(asset);
    return ResponseBody.fromBytes(files[asset]!, 200, headers: {
      Headers.contentLengthHeader: ['${files[asset]!.length}']
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory root;
  late _Assets assets;
  late ReleaseDownloader downloader;
  setUp(() async {
    assets = _Assets();
    root = await Directory.systemTemp.createTemp('pica-update-test-');
    downloader = ReleaseDownloader(Dio()..httpClientAdapter = assets, root);
  });
  tearDown(() async {
    downloader.client.close(force: true);
    await root.delete(recursive: true);
  });

  test('recommends matching ABI or universal and ignores unrelated APKs', () {
    final release = assets.release();
    expect(release.recommend('arm64-v8a'), 'arm64-v8a');
    expect(release.recommend('x86_64'), isNull);
    const universal = 'PicaComic-4.3.97.apk';
    assets.files[universal] = sample;
    final multi = AppRelease.fromJson({
      'tag_name': 'v4.3.97',
      'assets': [
        assets.entry(universal),
        {
          ...assets.entry(name),
          'browser_download_url': 'https://example.org/$name'
        }
      ]
    });
    expect(multi.packages.keys, ['universal']);
    expect(multi.recommend('arm64-v8a'), 'universal');
  });

  test(
      'downloads selected bytes and checks release checksums before handing off',
      () async {
    int received = 0;
    final result = await downloader.download(
        assets.release(), 'arm64-v8a', CancelToken(), (n, _) => received = n);
    expect(await result.file.readAsBytes(), sample);
    expect(result.signer, 'A' * 64);
    expect(received, sample.length);
    expect(assets.requests, ['apk-metadata.json', 'SHA256SUMS', name]);
    await result.discard();
    expect(await root.list().toList(), isEmpty);
  });

  test('missing or conflicting checksums prevent the APK request', () async {
    for (final missing in [false, true]) {
      final release = assets.release(wrongSum: !missing, omitChecks: missing);
      await expectLater(
          downloader.download(release, 'arm64-v8a', CancelToken(), (_, __) {}),
          throwsFormatException);
      expect(assets.requests, isNot(contains(name)));
    }
  });

  test('removes partial, truncated, oversized and same-length corrupt packages',
      () async {
    final release = assets.release();
    for (final bytes in [
      sample.sublist(1),
      [...sample, 1],
      sample.reversed.toList()
    ]) {
      assets.files[name] = bytes;
      await expectLater(
          downloader.download(release, 'arm64-v8a', CancelToken(), (_, __) {}),
          throwsFormatException);
      expect(await root.list().toList(), isEmpty);
    }
  });

  test('cancel cleans only this attempt and a fresh download can retry',
      () async {
    final release = assets.release();
    final other = await File('${root.path}/unrelated').create();
    final cancel = CancelToken();
    await expectLater(
        downloader.download(
            release, 'arm64-v8a', cancel, (_, __) => cancel.cancel()),
        throwsA(isA<DioException>()));
    final result = await downloader.download(
        release, 'arm64-v8a', CancelToken(), (_, __) {});
    await result.discard();
    expect((await root.list().toList()).single.path, other.path);
  });

  test('corrupt metadata and checksums stop before creating a download',
      () async {
    for (final file in ['apk-metadata.json', 'SHA256SUMS']) {
      final release = assets.release();
      assets.files[file] = assets.files[file]!.reversed.toList();
      await expectLater(
          downloader.download(release, 'arm64-v8a', CancelToken(), (_, __) {}),
          throwsFormatException);
      expect(await root.list().toList(), isEmpty);
    }
  });
}

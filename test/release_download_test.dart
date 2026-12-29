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

  test(
      'real tool/android_apk_metadata.sh output matches ReleaseDownloader for raw and renamed names',
      () async {
    final pubspec = await File('pubspec.yaml').readAsString();
    final versionLine = pubspec
        .split('\n')
        .firstWhere((line) => line.startsWith('version:'))
        .substring(8)
        .trim();
    final versionName = versionLine.split('+').first;
    const signerHex =
        '1B313333B0E64FC5CF22A23371ADA37DDF1E1A3D0785308E9CB293F7D7BD030F';

    final work = await Directory.systemTemp.createTemp('metadata-script-');
    addTearDown(() => work.delete(recursive: true));
    final fakeAndroidHome = Directory('${work.path}/sdk');
    final buildTools = Directory('${fakeAndroidHome.path}/build-tools/35.0.0');
    await buildTools.create(recursive: true);
    final fakeApksigner = File('${buildTools.path}/apksigner');
    await fakeApksigner.writeAsString(
        '#!/bin/sh\necho "Signer #1 certificate SHA-256 digest: ${signerHex.toLowerCase()}"\n');
    await Process.run('chmod', ['+x', fakeApksigner.path]);

    final apkRoot = Directory('${work.path}/release');
    await apkRoot.create(recursive: true);
    final abis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
    final bytesByAsset = <String, List<int>>{};
    final shaByAsset = <String, String>{};

    for (final abi in abis) {
      final apkName = 'app-$abi-release.apk';
      final staging = Directory('${work.path}/stage-$abi');
      await Directory('${staging.path}/lib/$abi').create(recursive: true);
      await File('${staging.path}/lib/$abi/libpica_curl.so')
          .writeAsBytes([1, 2, 3, abi.length]);
      await File('${staging.path}/lib/$abi/libcurl.so')
          .writeAsBytes([4, 5, 6, abi.length]);
      final zip = await Process.run(
          'zip', ['-qr', '${apkRoot.path}/$apkName', 'lib'],
          workingDirectory: staging.path);
      expect(zip.exitCode, 0);
      final assetName = 'PicaComic-$versionName-$abi.apk';
      final bytes = await File('${apkRoot.path}/$apkName').readAsBytes();
      bytesByAsset[assetName] = bytes;
      shaByAsset[assetName] = sha256.convert(bytes).toString();
    }

    final metadataFile = File('${work.path}/apk-metadata.json');
    final env = Map<String, String>.of(Platform.environment)
      ..['ANDROID_HOME'] = fakeAndroidHome.path
      ..['FLUTTER_VERSION'] = '3.44.0';
    final run = await Process.run(
        'bash',
        [
          'tool/android_apk_metadata.sh',
          '--apk-root',
          apkRoot.path,
          '--build-mode',
          'release',
          '--output',
          metadataFile.path,
        ],
        environment: env);
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final rawJson = (jsonDecode(await metadataFile.readAsString()) as Map)
        .cast<String, Object?>();
    expect(rawJson['versionName'], versionName);
    final apks = (rawJson['apks'] as List).cast<Map>();
    expect(apks, hasLength(3));
    for (final record in apks) {
      final n = record['name'] as String;
      expect(n, matches(RegExp(r'^app-[\w-]+-release\.apk$')));
      expect(record['path'], endsWith('/$n'));
      expect(record['signerSha256'], signerHex);
    }

    // Variant A: unmodified script output name app-<abi>-release.apk, uploaded
    // asset renamed to PicaComic-<ver>-<abi>.apk.
    final metaBytesA = await metadataFile.readAsBytes();
    final adapterA = _ReleaseVariantAdapter(bytesByAsset, metaBytesA);
    final releaseJsonA = _releaseJsonFor(versionName, bytesByAsset, metaBytesA);
    final dioA = Dio()..httpClientAdapter = adapterA;
    addTearDown(() => dioA.close(force: true));
    final dlA = ReleaseDownloader(dioA, Directory('${work.path}/dlA'));
    for (final abi in abis) {
      final result = await dlA.download(
          AppRelease.fromJson(releaseJsonA), abi, CancelToken(), (_, __) {});
      expect(sha256.convert(await result.file.readAsBytes()).toString(),
          shaByAsset['PicaComic-$versionName-$abi.apk']);
      expect(result.signer, signerHex);
      await result.discard();
    }

    // Variant B: metadata name field also rewritten to PicaComic-...apk
    final renamedMeta = Map<String, Object?>.from(rawJson);
    renamedMeta['apks'] = [
      for (final record in apks)
        {
          ...Map<String, Object?>.from(record),
          'name':
              'PicaComic-$versionName-${record['name'].toString().replaceAll('app-', '').replaceAll('-release.apk', '')}.apk',
        }
    ];
    final metaBytesB = utf8.encode(jsonEncode(renamedMeta));
    final adapterB = _ReleaseVariantAdapter(bytesByAsset, metaBytesB);
    final dioB = Dio()..httpClientAdapter = adapterB;
    addTearDown(() => dioB.close(force: true));
    final dlB = ReleaseDownloader(dioB, Directory('${work.path}/dlB'));
    final releaseJsonB = _releaseJsonFor(versionName, bytesByAsset, metaBytesB);
    for (final abi in abis) {
      final result = await dlB.download(
          AppRelease.fromJson(releaseJsonB), abi, CancelToken(), (_, __) {});
      await result.discard();
    }
  });
}

Map<String, Object?> _releaseJsonFor(String versionName,
    Map<String, List<int>> bytesByAsset, List<int> metadataBytes) {
  final tag = 'v$versionName';
  return {
    'tag_name': tag,
    'assets': [
      for (final entry in bytesByAsset.entries)
        {
          'name': entry.key,
          'size': entry.value.length,
          'browser_download_url':
              'https://github.com/liyw0205/PicaComic/releases/download/$tag/${entry.key}',
          'digest': 'sha256:${sha256.convert(entry.value)}',
        },
      for (final entry in {
        'apk-metadata.json': metadataBytes,
        'SHA256SUMS': utf8.encode([
          for (final e in bytesByAsset.entries)
            '${sha256.convert(e.value)}  ${e.key}'
        ].join('\n')),
      }.entries)
        {
          'name': entry.key,
          'size': entry.value.length,
          'browser_download_url':
              'https://github.com/liyw0205/PicaComic/releases/download/$tag/${entry.key}',
          'digest': 'sha256:${sha256.convert(entry.value)}',
        },
    ]
  };
}

class _ReleaseVariantAdapter implements HttpClientAdapter {
  _ReleaseVariantAdapter(this.files, this.metaBytes);

  final Map<String, List<int>> files;
  final List<int> metaBytes;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    final last = options.uri.pathSegments.last;
    if (last == 'apk-metadata.json') {
      return ResponseBody.fromBytes(metaBytes, 200);
    }
    if (last == 'SHA256SUMS') {
      final text = [
        for (final entry in files.entries)
          '${sha256.convert(entry.value)}  ${entry.key}'
      ].join('\n');
      return ResponseBody.fromBytes(utf8.encode(text), 200);
    }
    final data = files[last]!;
    return ResponseBody.fromBytes(data, 200);
  }

  @override
  void close({bool force = false}) {}
}

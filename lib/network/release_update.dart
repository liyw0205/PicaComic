import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

const updateRepository = 'liyw0205/PicaComic';
const releasesPage = 'https://github.com/$updateRepository/releases';
const releasesApi = 'https://api.github.com/repos/$updateRepository/releases';
const _abis = ['arm64-v8a', 'armeabi-v7a', 'x86_64', 'universal'];
final _hash = RegExp(r'^[0-9a-fA-F]{64}$');

class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size, this.digest);
  final String name, url;
  final int size;
  final String? digest;
}

class AppRelease {
  AppRelease._(this.tag, this.notes, this.assets);

  final String tag, notes;
  final Map<String, ReleaseAsset> assets;
  String get version => tag.replaceFirst(RegExp(r'^[vV]'), '');
  String get page => '$releasesPage/tag/$tag';

  factory AppRelease.fromJson(Object? value) {
    if (value is! Map || value['tag_name'] is! String) {
      throw const FormatException('发行记录缺少 tag');
    }
    final tag = value['tag_name'] as String;
    if (!RegExp(r'^[vV]?[0-9][0-9A-Za-z.+-]*$').hasMatch(tag)) {
      throw const FormatException('发行记录版本无效');
    }
    final assets = <String, ReleaseAsset>{};
    final raw = value['assets'];
    if (raw is List) {
      for (final item in raw.whereType<Map>()) {
        final name = item['name'], size = item['size'];
        if (name is! String || size is! int || size <= 0) continue;
        final url = '$releasesPage/download/$tag/$name';
        if (url != item['browser_download_url']) continue;
        assets[name] = ReleaseAsset(name, url, size, item['digest'] as String?);
      }
    }
    final notes = (value['body']?.toString() ?? '').replaceAll('\r\n', '\n');
    return AppRelease._(tag, notes, assets);
  }

  Map<String, ReleaseAsset> get packages => {
        for (final abi in _abis)
          if (assets[
                  'PicaComic-$version${abi == 'universal' ? '' : '-$abi'}.apk']
              case final asset?)
            abi: asset,
      };

  String? recommend(String? deviceAbi) {
    final available = packages;
    if (available.containsKey(deviceAbi)) return deviceAbi;
    return available.containsKey('universal') ? 'universal' : null;
  }
}

class VerifiedUpdate {
  const VerifiedUpdate(this.file, this.signer);
  final File file;
  final String signer;

  Future<void> discard() async {
    if (await file.parent.exists()) await file.parent.delete(recursive: true);
  }
}

class ReleaseDownloader {
  ReleaseDownloader(this.client, this.directory,
      {this.allowPackageNamedRecords = true});
  final Dio client;
  final Directory directory;
  final bool allowPackageNamedRecords;

  Future<VerifiedUpdate> download(AppRelease release, String abi,
      CancelToken token, void Function(int, int) progress) async {
    final apk = release.packages[abi];
    if (apk == null) throw const FormatException('版本缺少所选安装包');
    final metadata =
        jsonDecode(await _read(release.assets['apk-metadata.json'], token));
    if (metadata is! Map ||
        metadata['versionName'] != release.version ||
        metadata['buildMode'] != 'release' ||
        metadata['apks'] is! List) {
      throw const FormatException('版本与打包记录不符');
    }
    final allRecords = (metadata['apks'] as List).whereType<Map>().toList();
    final standardName = 'app-$abi-release.apk';
    final packageName =
        'PicaComic-${release.version}${abi == 'universal' ? '' : '-$abi'}.apk';
    var records = allRecords
        .where((item) =>
            item['name'] == standardName ||
            item['path'] == 'build/app/outputs/apk/release/$standardName' ||
            item['name'] == packageName ||
            (item['name'] is String &&
                (item['name'] as String).endsWith('-$abi-release.apk') &&
                (item['name'] as String).contains('app')))
        .toList();
    if (records.isEmpty && allowPackageNamedRecords) {
      // Some release pipelines rename APKs after building. Fallback to ABI
      // membership and exact byte size; sha256 / SHA256SUMS are still strict.
      records = allRecords.where((item) {
        final abis = item['abis'];
        if (abi == 'universal') {
          return item['name'] == 'app-universal-release.apk' ||
              (abis is List && abis.length > 1) ||
              item['name'] == packageName;
        }
        final abiMatch = abis is List
            ? abis.contains(abi) &&
                (abis.length == 1 || item['name'] == standardName)
            : false;
        return abiMatch && item['sizeBytes'] == apk.size;
      }).toList();
    }
    if (records.length != 1) throw const FormatException('缺少安装包的打包记录');
    final record = records.single;
    final expected = record['sha256'], signer = record['signerSha256'];
    if (expected is! String ||
        !_hash.hasMatch(expected) ||
        signer is! String ||
        !_hash.hasMatch(signer) ||
        record['sizeBytes'] != apk.size ||
        (apk.digest != null && apk.digest != 'sha256:$expected')) {
      throw const FormatException('安装包校验信息不一致');
    }
    final sums = await _read(release.assets['SHA256SUMS'], token);
    final entries = const LineSplitter()
        .convert(sums)
        .map((line) =>
            RegExp(r'^([0-9a-fA-F]{64})\s+\*?(?:release/)?([^/\s]+)$')
                .firstMatch(line.trim()))
        .whereType<RegExpMatch>()
        .where((match) => match[2] == apk.name);
    if (entries.length != 1 || entries.single[1] != expected) {
      throw const FormatException('SHA256SUMS 与打包记录不符');
    }

    await directory.create(recursive: true);
    final attempt = await directory.createTemp('download-');
    final file = File('${attempt.path}/update.apk');
    try {
      bool oversized = false;
      await client.download(apk.url, file.path, cancelToken: token,
          onReceiveProgress: (count, _) {
        if (count > apk.size) {
          oversized = true;
          token.cancel('安装包大小与发布记录不符');
        } else {
          progress(count, apk.size);
        }
      }).catchError((Object e) {
        if (oversized) throw const FormatException('安装包超过发布大小');
        throw e;
      });
      if (await file.length() != apk.size ||
          (await sha256.bind(file.openRead()).first).toString() != expected) {
        throw const FormatException('下载的安装包未通过 SHA-256 或长度校验');
      }
      if (token.isCancelled) throw token.cancelError!;
      return VerifiedUpdate(file, signer);
    } catch (_) {
      await attempt.delete(recursive: true);
      rethrow;
    }
  }

  Future<String> _read(ReleaseAsset? asset, CancelToken token) async {
    if (asset == null || asset.size > 64 * 1024) {
      throw const FormatException('缺少有效的发布校验文件');
    }
    final response = await client.get<ResponseBody>(asset.url,
        options: Options(responseType: ResponseType.stream),
        cancelToken: token);
    final bytes = <int>[];
    await for (final chunk in response.data!.stream) {
      if (bytes.length + chunk.length > asset.size) {
        throw const FormatException('发布校验文件过大');
      }
      bytes.addAll(chunk);
    }
    if (bytes.length != asset.size ||
        (asset.digest != null &&
            asset.digest != 'sha256:${sha256.convert(bytes)}')) {
      throw const FormatException('发布校验文件损坏');
    }
    return utf8.decode(bytes);
  }
}

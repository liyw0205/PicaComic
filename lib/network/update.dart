import 'package:dio/dio.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'release_update.dart';

export 'release_update.dart';

AppRelease? _latestRelease;
AppRelease? get latestRelease => _latestRelease;

Future<String> getLatestVersion({Dio? client}) async {
  var dio = client ?? logDio();
  try {
    final res = await dio.get('$releasesApi/latest');
    final release = AppRelease.fromJson(res.data);
    _latestRelease = release;
    return release.version;
  } finally {
    if (client == null) dio.close();
  }
}

Future<({List<AppRelease> releases, bool more})> releaseHistory(int page,
    {Dio? client}) async {
  final dio = client ?? logDio();
  try {
    final res = await dio
        .get(releasesApi, queryParameters: {'page': page, 'per_page': 20});
    final data = res.data;
    if (data is! List) throw const FormatException('版本历史格式无效');
    final releases = <AppRelease>[];
    for (final item in data.whereType<Map>()) {
      if (item['draft'] == true) continue;
      try {
        releases.add(AppRelease.fromJson(item));
      } on FormatException {
        continue;
      }
    }
    return (releases: releases, more: data.length == 20);
  } finally {
    if (client == null) dio.close();
  }
}

Future<bool?> checkUpdate() async {
  try {
    var version = appVersion;
    var res = await getLatestVersion();
    return compareSemVer(res, version);
  } catch (e) {
    return null;
  }
}

Future<bool?> checkUpdateWithThrottle(
  SharedPreferences preferences,
  Future<bool?> Function() check, {
  DateTime Function()? clock,
}) async {
  final now = clock?.call() ?? DateTime.now();
  final lastCheck = preferences.getInt('lastCheckUpdate');
  if (lastCheck != null &&
      now.difference(DateTime.fromMillisecondsSinceEpoch(lastCheck)).inDays <
          1) {
    return null;
  }

  final result = await check();
  if (result != null) {
    final checkedAt = clock?.call() ?? DateTime.now();
    await preferences.setInt(
        'lastCheckUpdate', checkedAt.millisecondsSinceEpoch);
  }
  return result;
}

bool compareSemVer(String ver1, String ver2) {
  final v1 = _parseVersion(ver1);
  final v2 = _parseVersion(ver2);
  if (v1 == null || v2 == null) return false;

  final components1 = [v1.major, v1.minor, v1.patch];
  final components2 = [v2.major, v2.minor, v2.patch];
  for (var i = 0; i < components1.length; i++) {
    final comparison =
        _compareNumericIdentifier(components1[i], components2[i]);
    if (comparison != 0) return comparison > 0;
  }

  final prerelease1 = v1.prerelease;
  final prerelease2 = v2.prerelease;
  if (prerelease1 == null) return prerelease2 != null;
  if (prerelease2 == null) return false;
  for (var i = 0; i < prerelease1.length && i < prerelease2.length; i++) {
    final a = prerelease1[i];
    final b = prerelease2[i];
    if (a == b) continue;
    final aNumber = RegExp(r'^\d+$').hasMatch(a);
    final bNumber = RegExp(r'^\d+$').hasMatch(b);
    if (aNumber && bNumber) {
      return _compareNumericIdentifier(a, b) > 0;
    }
    if (aNumber) return false;
    if (bNumber) return true;
    return a.compareTo(b) > 0;
  }
  return prerelease1.length > prerelease2.length;
}

class _ParsedVersion {
  final String major;
  final String minor;
  final String patch;
  final List<String>? prerelease;

  const _ParsedVersion(this.major, this.minor, this.patch, this.prerelease);
}

int _compareNumericIdentifier(String a, String b) {
  if (a.length != b.length) return a.length.compareTo(b.length);
  return a.compareTo(b);
}

_ParsedVersion? _parseVersion(String value) {
  final match = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:[-.]([0-9A-Za-z-]+(?:[.-][0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$',
  ).firstMatch(value.trim());
  if (match == null) return null;
  final core = [match[1]!, match[2]!, match[3]!];
  if (core.any((part) => part.length > 1 && part.startsWith('0'))) return null;
  final prerelease = match[4]?.split('.');
  if (prerelease != null &&
      prerelease.any((part) =>
          part.isEmpty ||
          (RegExp(r'^\d+$').hasMatch(part) &&
              part.length > 1 &&
              part.startsWith('0')))) {
    return null;
  }
  return _ParsedVersion(
    core[0],
    core[1],
    core[2],
    prerelease,
  );
}

Future<String?> getUpdatesInfo() async => _latestRelease?.notes;

Future<String> getDownloadUrl() async {
  return "https://github.com/$updateRepository/releases/latest";
}

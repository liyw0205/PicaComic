import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/release_update.dart';
import 'package:pica_comic/tools/atomic_file.dart';

typedef UpdateDownloaderFactory = ReleaseDownloader Function(Dio client);

const _updateChannel = MethodChannel('pica_comic/update');

String describeReleaseDownloadError(Object error, {bool cancelled = false}) {
  if (cancelled) return '已取消下载';
  if (error is FormatException) return '安装包校验失败：${error.message}';
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (error.type == DioExceptionType.cancel) return '已取消下载';
    if (status != null) return '下载失败：服务器返回 HTTP $status';
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return '下载超时：请检查网络或代理后重试';
    }
    return '下载失败（网络错误，请检查代理/连接）：${error.type.name}';
  }
  return '下载失败：${safeNetworkError(error)}';
}

/// Opens the Android installer for an already verified APK file. Never bypasses
/// signature / versionCode checks performed by `UpdateInstaller.kt`.
Future<String> installVerifiedUpdateFile({
  required String path,
  required String signer,
  required String version,
}) async {
  try {
    final result = await _updateChannel.invokeMethod<String>('install', {
      'path': path,
      'signer': signer,
      'version': version,
    });
    return result ?? 'unknown';
  } on PlatformException catch (e) {
    return 'error:${e.code}';
  } on MissingPluginException {
    return 'error:unsupported';
  }
}

Future<void> openInstallUnknownAppPermission() async {
  try {
    await _updateChannel.invokeMethod<void>('permission');
  } catch (_) {}
}

class AppUpdateTask {
  AppUpdateTask({
    required this.release,
    required this.abi,
  });

  final AppRelease release;
  final String abi;
  String? directoryPath;
  VerifiedUpdate? verified;
  CancelToken? token;
  bool running = false;
  bool verifiedFile = false;
  bool handingOff = false;
  double? progress;
  String? error;
  String? statusNote;

  String get id => '${release.tag}/$abi';
  String get displayName => 'PicaComic ${release.version}';
}

/// Shared queue/task center for APK update packages. Lives outside any dialog
/// so closing the update dialog never interrupts downloads, and download
/// manager pages can show live progress and install buttons.
class AppUpdateDownloadCenter extends ChangeNotifier {
  AppUpdateDownloadCenter._();

  static final instance = AppUpdateDownloadCenter._();

  @visibleForTesting
  AppUpdateDownloadCenter.testable() : this._();

  final tasks = <String, AppUpdateTask>{};
  UpdateDownloaderFactory? downloaderFactory;
  Dio Function()? dioFactory;

  static const _persistName = 'app_update_tasks.json';

  AppUpdateTask? find(AppRelease release, String abi) =>
      tasks['${release.tag}/$abi'];

  AppUpdateTask? activeFor(AppRelease release, String abi) {
    final task = tasks['${release.tag}/$abi'];
    if (task == null) return null;
    if (task.verified != null || task.directoryPath != null || task.running) {
      return task;
    }
    return null;
  }

  List<AppUpdateTask> get visibleTasks {
    final values = tasks.values.toList()
      ..sort((a, b) => b.release.version.compareTo(a.release.version));
    return values
        .where((t) =>
            t.running ||
            t.verified != null ||
            t.verifiedFile ||
            t.error != null)
        .toList();
  }

  AppUpdateTask _ensure(AppRelease release, String abi) {
    final key = '${release.tag}/$abi';
    return tasks.putIfAbsent(
        key, () => AppUpdateTask(release: release, abi: abi));
  }

  Future<AppUpdateTask> start(AppRelease release, String abi,
      {String? cachePath}) async {
    final task = _ensure(release, abi);
    if (task.running) return task;
    if (task.verified != null) {
      // Already verified and present on disk.
      if (await task.verified!.file.exists()) return task;
      task.verified = null;
    }
    final root = cachePath ??
        (App.cachePath.isNotEmpty ? App.cachePath : Directory.systemTemp.path);
    task.running = true;
    task.error = null;
    task.statusNote = null;
    task.progress = null;
    task.verifiedFile = false;
    task.token = CancelToken();
    notifyListeners();

    final client = dioFactory?.call() ??
        logDio(BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 5),
          sendTimeout: const Duration(seconds: 30),
        ));
    try {
      final downloader = downloaderFactory?.call(client) ??
          ReleaseDownloader(client, Directory('$root/release-updates'));
      final result = await downloader.download(release, abi, task.token!,
          (received, total) {
        task.progress = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
        notifyListeners();
      });
      if (task.token!.isCancelled) {
        await result.discard();
        task.error = '已取消下载';
      } else {
        task.directoryPath = result.file.parent.path;
        task.verified = result;
        task.verifiedFile = true;
        task.progress = 1;
        task.error = null;
        await _persistTask(task);
      }
    } catch (e) {
      task.error = describeReleaseDownloadError(e,
          cancelled: task.token?.isCancelled == true);
    } finally {
      client.close(force: true);
      task.token = null;
      task.running = false;
      notifyListeners();
    }
    return task;
  }

  void cancel(String id) {
    tasks[id]?.token?.cancel('cancelled by user');
    notifyListeners();
  }

  Future<void> discard(AppUpdateTask task, {bool removeFromList = true}) async {
    task.token?.cancel('discarded');
    if (task.verified != null) {
      await task.verified!.discard();
    } else if (task.directoryPath != null) {
      final dir = Directory(task.directoryPath!);
      if (await dir.exists()) await dir.delete(recursive: true);
    }
    task.verified = null;
    task.directoryPath = null;
    task.verifiedFile = false;
    task.progress = null;
    task.error = null;
    if (removeFromList) tasks.remove(task.id);
    notifyListeners();
  }

  /// Returns `'opened'` when the system installer was launched; in that case
  /// the native installer owns the APK directory lifecycle.
  Future<String> install(AppUpdateTask task) async {
    final verified = task.verified;
    if (verified == null || task.handingOff) return 'invalid';
    task.handingOff = true;
    notifyListeners();
    try {
      final result = await installVerifiedUpdateFile(
          path: verified.file.path,
          signer: verified.signer,
          version: task.release.version);
      if (result == 'opened') {
        task.handingOff = false;
        // Keep metadata until the next cleanup so installer can finish reading.
        task.verified = null;
        task.verifiedFile = false;
        task.statusNote = '已调起系统安装器';
        tasks.remove(task.id);
      }
      notifyListeners();
      return result;
    } finally {
      task.handingOff = false;
      notifyListeners();
    }
  }

  Future<void> _persistTask(AppUpdateTask task) async {
    try {
      if (App.dataPath.isEmpty) return;
      final target = File('${App.dataPath}/$_persistName');
      if (task.directoryPath != null && task.verified != null) {
        await writeTextFileAtomically(
            target,
            jsonEncode({
              'tag': task.release.tag,
              'abi': task.abi,
              'directoryPath': task.directoryPath,
              'filePath': task.verified!.file.path,
              'signer': task.verified!.signer,
            }));
      } else if (await target.exists()) {
        await target.delete();
      }
    } catch (e) {
      Log.warning('Update', 'Persist task failed: ${safeNetworkError(e)}');
    }
  }
}

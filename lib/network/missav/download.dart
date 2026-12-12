import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/tools/io_tools.dart';
import 'hls.dart';
import 'media.dart';
import 'missav_network.dart';
import 'models.dart';

const missAvPlaylistName = 'video.m3u8';
String missAvDownloadId(String id) {
  MissAvVideoUrl.urlFor(id);
  if (missAvHistoryVideoId(id) != id)
    throw const FormatException('Invalid video ID');
  return 'missav-$id';
}

class MissAvDownloadedVideo extends DownloadedItem {
  MissAvDownloadedVideo(this.video, this.quality, this.size);
  final MissAvVideo video;
  final String quality;
  double? size;
  @override
  DownloadType get type => DownloadType.missav;
  @override
  String get id => missAvDownloadId(video.brief.id);
  @override
  String get name => video.brief.title;
  @override
  String get subTitle => video.brief.id.toUpperCase();
  @override
  List<String> get eps => [quality];
  @override
  List<int> get downloadedEps => const [0];
  @override
  List<String> get tags =>
      video.links.map((link) => link.bilingualName).toList();
  @override
  double? get comicSize => size;
  @override
  set comicSize(double? value) => size = value;
  String filePath(String root) => '$root/$directory/$missAvPlaylistName';
  @override
  Map<String, dynamic> toJson() =>
      {'video': video.toJson(), 'quality': quality, 'size': size};
  factory MissAvDownloadedVideo.fromJson(Map<String, dynamic> json) =>
      MissAvDownloadedVideo(
          MissAvVideo.fromJson(Map<String, dynamic>.from(json['video'] as Map)),
          json['quality'] as String,
          (json['size'] as num?)?.toDouble());
}

class MissAvDownloadingItem extends DownloadingItem {
  MissAvDownloadingItem(
      this.video,
      this.quality,
      DownloadProgressCallback? onFinish,
      DownloadProgressCallback? onError,
      DownloadProgressCallbackAsync? updateInfo,
      {String? initialMediaUrl})
      : _initialMediaUrl = initialMediaUrl,
        super(onFinish, onError, updateInfo, missAvDownloadId(video.brief.id),
            type: DownloadType.missav);
  final MissAvVideo video;
  final int quality;
  String? _initialMediaUrl;
  String _actualQuality = '自动';
  int _bytes = 0,
      _total = 0,
      _speed = 0,
      _generation = 0,
      _resourcesDone = 0,
      _resourcesTotal = 0;
  Future<void>? _work, _stopping;
  CancelToken? _requests;
  FileDownloader? _downloader;
  @override
  Map<String, String> get headers =>
      {'User-Agent': webUA, 'Referer': '${MissAvNetwork.baseUrl}/'};
  @override
  String get title => video.brief.title;
  @override
  String get cover => video.brief.cover;
  @override
  bool get haveEps => false;
  @override
  bool get countsBytes => false;
  @override
  int get downloadedPages => _resourcesDone;
  @override
  int get totalPages => _resourcesTotal;
  @override
  int get currentSpeed => _speed;
  @override
  Future<Map<int, List<String>>> getLinks() =>
      throw UnsupportedError('HLS has no image pages');
  @override
  Stream<DownloadProgress> downloadImage(String link) =>
      throw UnsupportedError('HLS has no image pages');
  @visibleForTesting
  Future<String> loadMedia(CancelToken token) =>
      resolveMissAvMedia(MissAvNetwork(), video.url, token);
  @visibleForTesting
  Future<String?> loadProxy() => getProxy();
  @visibleForTesting
  FileDownloader createDownloader(MissAvHlsResource resource,
          String destination, String? proxy, String resumeKey) =>
      FileDownloader(resource.url.toString(), destination, proxy,
          headers: headers, resumeKey: resumeKey, maxConcurrent: 1);
  @visibleForTesting
  Future<String> loadPlaylist(Uri url, CancelToken token) async {
    final dio = logDio(BaseOptions(headers: headers));
    try {
      final response = await dio.get<String>(url.toString(),
          cancelToken: token,
          options: Options(responseType: ResponseType.plain));
      if (response.data == null || response.data!.length > 8 * 1024 * 1024) {
        throw const FormatException('Invalid playlist size');
      }
      return response.data!;
    } finally {
      dio.close(force: true);
    }
  }

  bool _current(int run) => run == _generation;
  @override
  void start() {
    if (_work != null && _stopping == null) return;
    final run = ++_generation;
    unawaited(_begin(run));
  }

  Future<void> _begin(int run) async {
    try {
      await _stopping;
      if (!_current(run)) return;
      final token = _requests = CancelToken();
      final work = _transfer(run, token);
      _work = work;
      Object? failure;
      try {
        await work;
      } catch (error) {
        failure = error;
      } finally {
        if (identical(_work, work)) _work = null;
      }
      if (!_current(run)) return;
      _requests = null;
      _speed = 0;
      if (failure != null) {
        Log.error('Download', 'HLS download failed: ${failure.runtimeType}');
        await onError?.call();
      } else if (identical(DownloadManager().downloading.firstOrNull, this)) {
        await onFinish?.call();
      }
    } catch (error) {
      Log.error('Download', 'HLS queue callback failed: ${error.runtimeType}');
      if (_current(run)) {
        try {
          await onError?.call();
        } catch (_) {}
      }
    }
  }

  Future<void> _transfer(int run, CancelToken token) async {
    await onStart();
    if (!_current(run)) return;
    await updateInfo?.call();
    if (!_current(run)) return;
    if (cover.isNotEmpty) {
      try {
        await downloadCover(
            shouldContinue: () => _current(run), cancelToken: token);
      } catch (_) {
        if (!_current(run)) return;
      }
    }
    final initial = _initialMediaUrl;
    _initialMediaUrl = null;
    var url = hlsUrl(Uri.parse(video.url), initial ?? await loadMedia(token));
    if (!_current(run)) return;
    var playlist = await loadPlaylist(url, token);
    if (!_current(run)) return;
    final variants = hlsVariants(playlist, url);
    if (variants.isNotEmpty) {
      final selected = variants.where((v) => v.height <= quality).lastOrNull ??
          variants.first;
      url = selected.url;
      _actualQuality = '${selected.height}p';
      playlist = await loadPlaylist(url, token);
      if (!_current(run)) return;
    }
    final plan = MissAvHlsPlan(playlist, url);
    _resourcesDone = 0;
    _resourcesTotal = plan.resources.length;
    final folder = Directory('$path/hls-${plan.fingerprint}');
    await folder.create(recursive: true);
    if (!_current(run)) return;
    final proxy = await loadProxy();
    if (!_current(run)) return;
    _bytes = _total = 0;
    for (final resource in plan.resources) {
      final file = File('${folder.path}/${resource.name}');
      final cachedLength = await file.exists() ? await file.length() : 0;
      if (cachedLength > 0 && (!resource.key || cachedLength == 16)) {
        final length = cachedLength;
        _bytes += length;
        _total += length;
        _resourcesDone++;
        continue;
      }
      if (!_current(run)) return;
      final downloader = createDownloader(resource, '${file.path}.part', proxy,
          '${plan.fingerprint}:${resource.name}');
      _downloader = downloader;
      final previous = _bytes;
      var finished = false, length = 0;
      try {
        await for (final status in downloader.start()) {
          if (!_current(run)) return;
          _bytes = previous + status.downloadedBytes;
          _total = previous + status.totalBytes;
          _speed = status.bytesPerSecond;
          length = status.downloadedBytes;
          finished =
              status.isFinished && status.downloadedBytes == status.totalBytes;
          await updateInfo?.call();
        }
      } finally {
        await downloader.stop();
        if (identical(_downloader, downloader)) _downloader = null;
      }
      if (!_current(run)) return;
      if (!finished || length <= 0 || resource.key && length != 16) {
        throw const FormatException('Incomplete HLS resource');
      }
      await File('${file.path}.part').rename(file.path);
      _resourcesDone++;
      await updateInfo?.call();
    }
    if (!_current(run)) return;
    // Publish the playable manifest only after every referenced file is complete.
    final local = plan.playlist.replaceAllMapped(
        RegExp(r'resource-\d+\.(?:bin|key)'),
        (match) =>
            '${folder.uri.pathSegments.where((s) => s.isNotEmpty).last}/${match[0]}');
    final manifest = File('$path/$missAvPlaylistName.part');
    await manifest.writeAsString(local, flush: true);
    if (!_current(run)) return;
    await manifest.rename('$path/$missAvPlaylistName');
    _total = _bytes;
  }

  @override
  Future<void> pause() {
    ++_generation;
    _speed = 0;
    if (_stopping != null) return _stopping!;
    _requests?.cancel('HLS paused');
    final work = _work, downloader = _downloader;
    final stop = () async {
      await downloader?.stop();
      try {
        await work;
      } catch (_) {}
    }();
    _stopping = stop;
    return stop.whenComplete(() {
      if (identical(_stopping, stop)) _stopping = null;
    });
  }

  @override
  Future<void> stop() async {
    await pause();
    if (directory == null || DownloadManager().isExists(id)) return;
    final folder = Directory(path);
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  @override
  Map<String, dynamic> toMap() => {
        ...toBaseMap(),
        'video': video.toJson(),
        'quality': quality,
        'actualQuality': _actualQuality,
        'bytes': _bytes,
        'total': _total,
        'resourcesDone': _resourcesDone,
        'resourcesTotal': _resourcesTotal,
      };
  MissAvDownloadingItem.fromMap(
      Map<String, dynamic> map,
      DownloadProgressCallback onFinish,
      DownloadProgressCallback onError,
      DownloadProgressCallbackAsync updateInfo)
      : video = MissAvVideo.fromJson(
            Map<String, dynamic>.from(map['video'] as Map)),
        quality = map['quality'] as int,
        _actualQuality = map['actualQuality'] as String? ?? '自动',
        _resourcesDone = map['resourcesDone'] as int? ?? 0,
        _resourcesTotal = map['resourcesTotal'] as int? ?? 0,
        super.fromMap(map, onFinish, onError, updateInfo) {
    if (id != missAvDownloadId(video.brief.id) ||
        type != DownloadType.missav ||
        quality <= 0) {
      throw const FormatException('Invalid HLS download identity');
    }
  }
  @override
  Future<DownloadedItem> toDownloadedItem() async {
    final manifest = File('$path/$missAvPlaylistName');
    if (!await manifest.exists() ||
        !await manifest
            .readAsString()
            .then((s) => s.contains('#EXT-X-ENDLIST'))) {
      throw const FormatException('Missing HLS manifest');
    }
    return MissAvDownloadedVideo(
        video, _actualQuality, await getFolderSize(Directory(path)));
  }
}

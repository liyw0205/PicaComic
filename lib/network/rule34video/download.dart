// Site model and quality policy adapted from Et3rW/PicaComic at 06ff90f6 (MIT).
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/video_download_http.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/io_tools.dart';

import 'models.dart';
import 'rule34video_network.dart';
import 'stream_relay.dart';

const r34VideoFileName = 'video.mp4';

String r34DownloadId(String number) {
  if (!RegExp(r'^[1-9][0-9]*$').hasMatch(number)) {
    throw const FormatException('Invalid video number');
  }
  return '$rule34videoKey-$number';
}

R34VideoSource? pickR34Source(List<R34VideoSource> sources, String label) {
  if (sources.isEmpty) return null;
  final ordered = [...sources]..sort((a, b) => a.height.compareTo(b.height));
  for (final source in ordered) {
    if (source.label == label) return source;
  }
  final height = R34VideoSource(label, '').height;
  return ordered.where((source) => source.height <= height).lastOrNull ??
      ordered.first;
}

String defaultR34Quality(List<R34VideoSource> sources) {
  final ordered = [...sources]..sort((a, b) => a.height.compareTo(b.height));
  return (ordered.where((s) => s.height > 0 && s.height <= 1080).lastOrNull ??
              ordered.firstOrNull)
          ?.label ??
      '';
}

class R34DownloadedVideo extends DownloadedItem {
  R34DownloadedVideo(this.video, this.quality, this.size);

  final R34Video video;
  final String quality;
  double? size;

  @override
  DownloadType get type => DownloadType.rule34video;
  @override
  String get name => video.title;
  @override
  List<String> get eps => [quality];
  @override
  List<int> get downloadedEps => const [0];
  @override
  String get id => r34DownloadId(video.number);
  @override
  String get subTitle => video.subTitle ?? '';
  @override
  double? get comicSize => size;
  @override
  set comicSize(double? value) => size = value;
  @override
  List<String> get tags => [
        for (final link in [
          ...video.artists,
          ...video.categories,
          ...video.tags
        ])
          link.name,
      ];

  String filePath(String downloadPath) =>
      '$downloadPath/$directory/$r34VideoFileName';

  @override
  Map<String, dynamic> toJson() =>
      {'video': video.toJson(), 'quality': quality, 'size': size};

  R34DownloadedVideo.fromJson(Map<String, dynamic> json)
      : video =
            R34Video.fromJson(Map<String, dynamic>.from(json['video'] as Map)),
        quality = json['quality'] as String,
        size = (json['size'] as num?)?.toDouble();
}

class R34VideoDownloadingItem extends DownloadingItem {
  R34VideoDownloadingItem(
    this.video,
    this.quality,
    DownloadProgressCallback? onFinish,
    DownloadProgressCallback? onError,
    DownloadProgressCallbackAsync? updateInfo,
  ) : super(onFinish, onError, updateInfo, r34DownloadId(video.number),
            type: DownloadType.rule34video) {
    _validateIdentity();
  }

  final R34Video video;
  final String quality;
  String? _actualQuality;
  R34Video? _freshVideo;
  int _currentBytes = 0;
  int _totalBytes = 0;
  int _generation = 0;
  Future<void>? _work;
  Future<void>? _stopping;
  FileDownloader? _downloader;
  CancelToken? _requests;

  @override
  Map<String, String> get headers => {
        'User-Agent': webUA,
        'Referer': '${Rule34VideoNetwork.baseUrl}/',
      };
  @override
  String get cover => video.poster;
  @override
  String get title => video.title;
  @override
  bool get haveEps => false;
  @override
  bool get countsBytes => true;
  @override
  int get totalPages => _totalBytes;
  @override
  int get downloadedPages => _currentBytes;
  @override
  int get downloadedBytes => _currentBytes;
  @override
  Future<Map<int, List<String>>> getLinks() =>
      throw UnsupportedError('Videos do not have image pages');
  @override
  Stream<DownloadProgress> downloadImage(String link) =>
      throw UnsupportedError('Videos do not have image pages');

  @visibleForTesting
  Future<Res<R34Video>> loadVideo(CancelToken token) =>
      Rule34VideoNetwork().getVideo(video.id, cancelToken: token);

  @visibleForTesting
  Future<String?> loadProxy() => getProxy();

  bool _current(int run) => run == _generation;

  @override
  void start() {
    if (_work != null && _stopping == null) return;
    runRecorder(externalSamples: true);
    final run = ++_generation;
    unawaited(_begin(run));
  }

  Future<void> _begin(int run) async {
    try {
      await _stopping;
      if (!_current(run)) return;
      final token = CancelToken();
      _requests = token;
      final operation = _transfer(run, token);
      _work = operation;
      Object? failure;
      try {
        await operation;
      } catch (error) {
        failure = error;
      } finally {
        if (identical(_work, operation)) _work = null;
        if (identical(_requests, token)) _requests = null;
      }
      if (!_current(run)) return;
      stopRecorder();
      if (failure != null) {
        // Stream URLs contain expiring credentials, so keep diagnostics typed.
        failureReason = describeVideoDownloadFailure(failure);
        Log.error('Download',
            'Video download failed: ${failure is VideoTransportException ? failure.summary : safeNetworkError(failure)}');
        await onError?.call();
      } else if (identical(DownloadManager().downloading.firstOrNull, this)) {
        await onFinish?.call();
      }
    } catch (error) {
      Log.error(
          'Download', 'Video queue callback failed: ${error.runtimeType}');
      if (_current(run)) {
        stopRecorder();
        try {
          await onError?.call();
        } catch (_) {}
      }
    }
  }

  Future<R34Video> _loadFreshVideo(int run, CancelToken token) async {
    final fresh = await loadVideo(token);
    if (!_current(run) || token.isCancelled) {
      throw DioException(
          requestOptions: RequestOptions(), type: DioExceptionType.cancel);
    }
    if (fresh.error) {
      final msg = fresh.errorMessageWithoutNull;
      throw VideoTransportException(
          msg.contains('CloudflareException') ? '需 CF 验证后重试' : '获取视频信息失败',
          cloudflare: msg.contains('CloudflareException'));
    }
    if (fresh.data.number != video.number) {
      throw const FormatException('Video identity changed');
    }
    return fresh.data;
  }

  Future<void> _downloadMp4Once(int run, R34VideoSource source) async {
    final destination = path;
    final proxy = await loadProxy();
    if (!_current(run)) return;
    _actualQuality = source.label;
    final temporary = File('$destination/$r34VideoFileName.part');
    final proxyConfig = proxy == null ? null : AppProxyConfig.tryParse(proxy);
    final relay = await R34StreamRelay.start(Uri.parse(source.url),
        maxCacheBytes: 0,
        client: ProxyHttpOverrides(proxyConfig?.proxyRule, proxyConfig)
            .createHttpClient(null));
    if (!_current(run)) {
      await relay.close();
      return;
    }
    final downloader = FileDownloader(
        relay.uri.toString(), temporary.path, null,
        client: ProxyHttpOverrides(null).createHttpClient(null),
        headers: headers,
        maxConcurrent: 1,
        resumeKey: '$id:${source.label}');
    _downloader = downloader;
    var finished = false;
    try {
      await for (final status in downloader.start()) {
        if (!_current(run)) return;
        _currentBytes = status.downloadedBytes;
        _totalBytes = status.totalBytes;
        recordSpeed(status.bytesPerSecond);
        if (status.isFinished) finished = true;
        await updateInfo?.call();
      }
    } finally {
      await downloader.stop();
      await relay.close();
      if (identical(_downloader, downloader)) _downloader = null;
    }
    if (!_current(run)) return;
    if (!finished || _currentBytes != _totalBytes) {
      throw const FormatException('Incomplete video download');
    }
  }

  Future<void> _transfer(int run, CancelToken token) async {
    final oldDirectory = directory;
    await onStart();
    if (!_current(run)) return;
    if (oldDirectory != directory) await updateInfo?.call();
    if (!_current(run)) return;
    final destination = path;
    await DownloadManager().refreshDownloadNotification(owner: this);
    if (!_current(run)) return;
    if (cover.isNotEmpty) {
      try {
        await downloadCover(
            shouldContinue: () => _current(run), cancelToken: token);
      } catch (error) {
        if (!_current(run)) return;
        Log.warning('Download', 'Video cover failed: ${error.runtimeType}');
      }
    }
    if (!_current(run)) return;
    R34Video currentVideo = await _loadFreshVideo(run, token);
    _freshVideo = currentVideo;
    Object? lastFailure;
    for (var round = 0; round < 3; round++) {
      if (!_current(run)) return;
      final source = pickR34Source(currentVideo.sources, quality);
      if (source == null) {
        lastFailure = const FormatException('Missing video stream');
      } else {
        try {
          await _downloadMp4Once(run, source);
          await verifyMp4File(
              File('$destination/$r34VideoFileName.part'), _totalBytes);
          if (!_current(run)) return;
          await File('$destination/$r34VideoFileName.part')
              .rename('$destination/$r34VideoFileName');
          return;
        } catch (error) {
          if (!_current(run) || token.isCancelled) rethrow;
          lastFailure = error;
        }
      }
      if (round < 2) {
        Log.info('Rule34Video',
            'Refreshing stream token after download failure (round ${round + 1})');
        currentVideo = await _loadFreshVideo(run, token);
        if (!_current(run)) return;
        _freshVideo = currentVideo;
      }
    }
    if (lastFailure != null) throw lastFailure;
  }

  @override
  Future<void> pause() {
    ++_generation;
    stopRecorder();
    if (_stopping != null) return _stopping!;
    final work = _work;
    final downloader = _downloader;
    _requests?.cancel('Video download paused');
    final stop = () async {
      try {
        await downloader?.stop().timeout(const Duration(seconds: 2));
      } catch (_) {}
      try {
        await work?.timeout(const Duration(seconds: 4));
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
    if (directory == null) return;
    final destination = path;
    if (!DownloadManager().isExists(id)) {
      final folder = Directory(destination);
      if (await folder.exists()) await folder.delete(recursive: true);
    } else {
      for (final suffix in ['.part', '.part.download', '.part.download.tmp']) {
        final file = File('$destination/$r34VideoFileName$suffix');
        if (await file.exists()) await file.delete();
      }
    }
  }

  @override
  Map<String, dynamic> toMap() => {
        ...toBaseMap(),
        'video': (_freshVideo ?? video).toJson(),
        'quality': quality,
        'actualQuality': _actualQuality,
        'currentBytes': _currentBytes,
        'totalBytes': _totalBytes,
      };

  R34VideoDownloadingItem.fromMap(
    Map<String, dynamic> map,
    DownloadProgressCallback onFinish,
    DownloadProgressCallback onError,
    DownloadProgressCallbackAsync updateInfo,
  )   : video =
            R34Video.fromJson(Map<String, dynamic>.from(map['video'] as Map)),
        quality = map['quality'] as String,
        _actualQuality = map['actualQuality'] as String?,
        _currentBytes = map['currentBytes'] as int? ?? 0,
        _totalBytes = map['totalBytes'] as int? ?? 0,
        super.fromMap(map, onFinish, onError, updateInfo) {
    _validateIdentity();
    if (type != DownloadType.rule34video ||
        _currentBytes < 0 ||
        _totalBytes < _currentBytes) {
      throw const FormatException('Invalid video download state');
    }
  }

  void _validateIdentity() {
    if (!isR34VideoId(video.id) ||
        id != r34DownloadId(video.number) ||
        quality.trim().isEmpty) {
      throw const FormatException('Invalid video download identity');
    }
  }

  @override
  Future<DownloadedItem> toDownloadedItem() async {
    final file = File('$path/$r34VideoFileName');
    await verifyMp4File(file, _totalBytes);
    return R34DownloadedVideo(_freshVideo ?? video, _actualQuality ?? quality,
        await getFolderSize(Directory(path)));
  }
}

Future<void> verifyMp4File(File file, int length) async {
  if (length < 16 || await file.length() != length) {
    throw const FormatException('Invalid video length');
  }
  final handle = await file.open();
  try {
    final header = await handle.read(16);
    final boxSize =
        (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
    if (String.fromCharCodes(header.sublist(4, 8)) != 'ftyp' ||
        boxSize < 16 ||
        boxSize > length) {
      throw const FormatException('Expected an MP4 file');
    }
  } finally {
    await handle.close();
  }
}

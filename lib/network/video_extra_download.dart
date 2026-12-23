import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/iwara/iwara_network.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/jable/jable_network.dart';
import 'package:pica_comic/network/jable/models.dart';
import 'package:pica_comic/network/missav/hls.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/tools/io_tools.dart';

const extraVideoFileName = 'video.mp4';
const extraVideoPlaylistName = 'video.m3u8';

DownloadType extraVideoType(String sourceKey) => switch (sourceKey) {
      hanimeKey => DownloadType.hanime,
      iwaraKey => DownloadType.iwara,
      jableKey => DownloadType.jable,
      _ => throw const FormatException('Unsupported video source'),
    };

String extraVideoDownloadId(String sourceKey, String id) {
  if (sourceKey == hanimeKey && !isHanimeId(id)) {
    throw const FormatException('Invalid Hanime ID');
  }
  if (sourceKey == iwaraKey && !isIwaraId(id)) {
    throw const FormatException('Invalid Iwara ID');
  }
  if (sourceKey == jableKey && !isJableId(normalizeJableId(id))) {
    throw const FormatException('Invalid Jable ID');
  }
  if (!const {hanimeKey, iwaraKey, jableKey}.contains(sourceKey)) {
    throw const FormatException('Unsupported video source');
  }
  return '$sourceKey-${sourceKey == jableKey ? normalizeJableId(id) : id}';
}

String defaultExtraVideoQuality(String sourceKey, List<VideoStream> sources) {
  if (sourceKey == jableKey) return '1080p';
  if (sourceKey == iwaraKey) {
    return sources.isEmpty ? 'Source' : sources.first.label;
  }
  return sources.isEmpty ? '1080p' : defaultR34Quality(sources);
}

List<String> _videoTags(PlayableVideo video) => switch (video) {
      HanimeVideo() => video.tags,
      IwaraVideo() => [for (final tag in video.tags) tag.name],
      JableVideo() => [
          for (final link in [...video.performers, ...video.tags]) link.name,
        ],
      _ => const [],
    };

class ExtraVideoDownloadedItem extends DownloadedItem {
  ExtraVideoDownloadedItem({
    required this.sourceKey,
    required this.videoId,
    required this.title,
    required this.subtitle,
    required this.poster,
    required this.videoTags,
    required this.quality,
    this.size,
  }) : id = extraVideoDownloadId(sourceKey, videoId);

  final String sourceKey;
  final String videoId;
  final String title;
  final String subtitle;
  final String poster;
  final List<String> videoTags;
  final String quality;
  @override
  final String id;
  double? size;

  bool get isHls => sourceKey == jableKey;

  @override
  DownloadType get type => extraVideoType(sourceKey);
  @override
  String get name => title;
  @override
  String get subTitle => subtitle;
  @override
  List<String> get eps => [quality];
  @override
  List<int> get downloadedEps => const [0];
  @override
  List<String> get tags => videoTags;
  @override
  double? get comicSize => size;
  @override
  set comicSize(double? value) => size = value;

  String filePath(String root) =>
      '$root/$directory/${isHls ? extraVideoPlaylistName : extraVideoFileName}';

  @override
  Map<String, dynamic> toJson() => {
        'sourceKey': sourceKey,
        'videoId': videoId,
        'title': title,
        'subtitle': subtitle,
        'poster': poster,
        'tags': videoTags,
        'quality': quality,
        'size': size,
      };

  factory ExtraVideoDownloadedItem.fromJson(Map<String, dynamic> json) {
    final sourceKey = json['sourceKey'];
    final videoId = json['videoId'];
    final title = json['title'];
    final subtitle = json['subtitle'];
    final poster = json['poster'];
    final tags = json['tags'];
    final quality = json['quality'];
    if (sourceKey is! String ||
        videoId is! String ||
        title is! String ||
        title.trim().isEmpty ||
        subtitle is! String ||
        poster is! String ||
        tags is! List ||
        tags.any((tag) => tag is! String) ||
        quality is! String ||
        quality.isEmpty) {
      throw const FormatException('Invalid downloaded video metadata');
    }
    extraVideoDownloadId(sourceKey, videoId);
    return ExtraVideoDownloadedItem(
      sourceKey: sourceKey,
      videoId: sourceKey == jableKey ? normalizeJableId(videoId) : videoId,
      title: title,
      subtitle: subtitle,
      poster: poster,
      videoTags: List<String>.from(tags),
      quality: quality,
      size: (json['size'] as num?)?.toDouble(),
    );
  }
}

class ExtraVideoDownloadingItem extends DownloadingItem {
  factory ExtraVideoDownloadingItem.fromVideo(
    PlayableVideo video, {
    String? quality,
    DownloadProgressCallback? onFinish,
    DownloadProgressCallback? onError,
    DownloadProgressCallbackAsync? updateInfo,
  }) {
    final sourceKey = video.sourceKey;
    final videoId =
        sourceKey == jableKey ? normalizeJableId(video.id) : video.id;
    return ExtraVideoDownloadingItem(
      sourceKey: sourceKey,
      videoId: videoId,
      title: video.title,
      subtitle: video.subTitle ?? '',
      poster: video.cover,
      tags: _videoTags(video),
      quality: quality ?? defaultExtraVideoQuality(sourceKey, video.sources),
      onFinish: onFinish,
      onError: onError,
      updateInfo: updateInfo,
    );
  }

  ExtraVideoDownloadingItem({
    required this.sourceKey,
    required this.videoId,
    required String title,
    required String subtitle,
    required String poster,
    required List<String> tags,
    required String quality,
    DownloadProgressCallback? onFinish,
    DownloadProgressCallback? onError,
    DownloadProgressCallbackAsync? updateInfo,
  })  : _title = title,
        _subtitle = subtitle,
        _poster = poster,
        _tags = tags,
        _quality = quality,
        _actualQuality = quality,
        super(onFinish, onError, updateInfo,
            extraVideoDownloadId(sourceKey, videoId),
            type: extraVideoType(sourceKey)) {
    _validate();
  }

  final String sourceKey;
  final String videoId;
  String _title;
  String _subtitle;
  String _poster;
  List<String> _tags;
  final String _quality;
  String _actualQuality;
  int _bytes = 0, _total = 0, _speed = 0, _generation = 0;
  int _resourcesDone = 0, _resourcesTotal = 0;
  Future<void>? _work, _stopping;
  FileDownloader? _downloader;
  CancelToken? _requests;
  R34StreamRelay? _relay;

  bool get _isHls => sourceKey == jableKey;
  String get quality => _quality;

  @override
  Map<String, String> get headers => switch (sourceKey) {
        hanimeKey => hanimeImageHeaders,
        iwaraKey => iwaraImageHeaders,
        jableKey => jableImageHeaders,
        _ => const {},
      };
  @override
  String get title => _title;
  @override
  String get cover => _poster;
  @override
  bool get haveEps => false;
  @override
  bool get countsBytes => !_isHls;
  @override
  int get totalPages => _isHls ? _resourcesTotal : _total;
  @override
  int get downloadedPages => _isHls ? _resourcesDone : _bytes;
  @override
  int get currentSpeed => _speed;
  @override
  Future<Map<int, List<String>>> getLinks() =>
      throw UnsupportedError('Videos have no image pages');
  @override
  Stream<DownloadProgress> downloadImage(String link) =>
      throw UnsupportedError('Videos have no image pages');

  @visibleForTesting
  Future<Res<PlayableVideo>> loadVideo(CancelToken token) async {
    final result = switch (sourceKey) {
      hanimeKey => await HanimeNetwork().getVideo(videoId, cancelToken: token),
      iwaraKey => await IwaraNetwork().getVideo(videoId, cancelToken: token),
      jableKey => await JableNetwork().getVideo(videoId, cancelToken: token),
      _ => const Res<PlayableVideo>.error('Unsupported video source'),
    };
    return result;
  }

  @visibleForTesting
  Future<String?> loadProxy() => getProxy();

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

  @visibleForTesting
  FileDownloader createDownloader(
          String url, String destination, String? proxy, String resumeKey) =>
      FileDownloader(url, destination, proxy,
          headers: headers, resumeKey: resumeKey, maxConcurrent: 1);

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
        Log.error('Download', 'Video download failed: ${failure.runtimeType}');
        await onError?.call();
      } else if (identical(DownloadManager().downloading.firstOrNull, this)) {
        await onFinish?.call();
      }
    } catch (error) {
      Log.error(
          'Download', 'Video queue callback failed: ${error.runtimeType}');
      if (_current(run)) {
        try {
          await onError?.call();
        } catch (_) {}
      }
    }
  }

  Future<void> _transfer(int run, CancelToken token) async {
    final oldDirectory = directory;
    await onStart();
    if (!_current(run)) return;
    if (oldDirectory != directory) await updateInfo?.call();
    if (!_current(run)) return;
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
    final fresh = await loadVideo(token);
    if (!_current(run)) return;
    if (fresh.error ||
        fresh.data.sourceKey != sourceKey ||
        fresh.data.id != videoId) {
      throw StateError('Video page unavailable');
    }
    _refreshMetadata(fresh.data);
    if (fresh.data.sources.isEmpty) {
      throw const FormatException('Missing video stream');
    }
    final selected = _isHls
        ? null
        : pickR34Source([
            for (final item in fresh.data.sources)
              VideoStream(item.label, item.url)
          ], _quality);
    if (_isHls || (selected != null && isHlsStream(selected.url))) {
      await _downloadHls(run, token, fresh.data, initialUrl: selected?.url);
    } else {
      if (selected == null) {
        throw const FormatException('Missing video stream');
      }
      await _downloadMp4(run, token, selected);
    }
  }

  void _refreshMetadata(PlayableVideo video) {
    _title = video.title;
    _subtitle = video.subTitle ?? '';
    _poster = video.cover;
    _tags = _videoTags(video);
  }

  Future<void> _downloadMp4(
      int run, CancelToken token, VideoStream source) async {
    _actualQuality = source.label;
    final proxy = await loadProxy();
    if (!_current(run)) return;
    final temporary = File('$path/$extraVideoFileName.part');
    final proxyConfig = proxy == null ? null : AppProxyConfig.tryParse(proxy);
    final relay = _relay = await R34StreamRelay.start(Uri.parse(source.url),
        maxCacheBytes: 0,
        referer: switch (sourceKey) {
          hanimeKey => '$hanimeBaseUrl/',
          iwaraKey => '$iwaraBaseUrl/',
          _ => '$jableBaseUrl/',
        },
        client: ProxyHttpOverrides(proxyConfig?.proxyRule, proxyConfig)
            .createHttpClient(null));
    if (!_current(run)) {
      await relay.close();
      return;
    }
    final downloader = _downloader = FileDownloader(
        relay.uri.toString(), temporary.path, null,
        client: ProxyHttpOverrides(null).createHttpClient(null),
        headers: headers,
        resumeKey: '$id:${source.label}');
    var finished = false;
    try {
      await for (final status in downloader.start()) {
        if (!_current(run)) return;
        _bytes = status.downloadedBytes;
        _total = status.totalBytes;
        _speed = status.bytesPerSecond;
        if (status.isFinished) finished = true;
        await updateInfo?.call();
      }
    } finally {
      await downloader.stop();
      if (identical(_downloader, downloader)) _downloader = null;
      await relay.close();
      if (identical(_relay, relay)) _relay = null;
    }
    if (!_current(run)) return;
    if (!finished || _bytes != _total) {
      throw const FormatException('Incomplete video download');
    }
    await verifyMp4File(temporary, _total);
    if (!_current(run)) return;
    await temporary.rename('$path/$extraVideoFileName');
  }

  Future<void> _downloadHls(int run, CancelToken token, PlayableVideo video,
      {String? initialUrl}) async {
    final sourceUrl = initialUrl ?? video.sources.first.url;
    var url = hlsUrl(Uri.parse(sourceUrl), sourceUrl);
    var playlist = await loadPlaylist(url, token);
    if (!_current(run)) return;
    final variants = hlsVariants(playlist, url);
    if (variants.isNotEmpty) {
      final requested =
          int.tryParse(RegExp(r'\d+').firstMatch(_quality)?[0] ?? '') ?? 1080;
      final selected =
          variants.where((item) => item.height <= requested).lastOrNull ??
              variants.first;
      url = selected.url;
      _actualQuality = '${selected.height}p';
      _bytes = _total = 0;
      playlist = await loadPlaylist(url, token);
      if (!_current(run)) return;
    } else {
      _actualQuality = 'HLS';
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
        _bytes += cachedLength;
        _total += cachedLength;
        _resourcesDone++;
        continue;
      }
      if (!_current(run)) return;
      final downloader = _downloader = createDownloader(
          resource.url.toString(),
          '${file.path}.part',
          proxy,
          '$id:${plan.fingerprint}:${resource.name}');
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
      if (!finished || length <= 0 || (resource.key && length != 16)) {
        throw const FormatException('Incomplete HLS resource');
      }
      await File('${file.path}.part').rename(file.path);
      _resourcesDone++;
      await updateInfo?.call();
    }
    if (!_current(run)) return;
    final local = plan.playlist.replaceAllMapped(
        RegExp(r'resource-\d+\.(?:bin|key)'),
        (match) =>
            '${folder.uri.pathSegments.where((s) => s.isNotEmpty).last}/${match[0]}');
    final manifest = File('$path/$extraVideoPlaylistName.part');
    await manifest.writeAsString(local, flush: true);
    if (!_current(run)) return;
    await manifest.rename('$path/$extraVideoPlaylistName');
  }

  @override
  Future<void> pause() {
    ++_generation;
    _speed = 0;
    if (_stopping != null) return _stopping!;
    final work = _work, downloader = _downloader, relay = _relay;
    _requests?.cancel('Video download paused');
    final stop = () async {
      await downloader?.stop();
      await relay?.close();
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
        'sourceKey': sourceKey,
        'videoId': videoId,
        'title': _title,
        'subtitle': _subtitle,
        'poster': _poster,
        'tags': _tags,
        'quality': _quality,
        'actualQuality': _actualQuality,
        'bytes': _bytes,
        'total': _total,
        'resourcesDone': _resourcesDone,
        'resourcesTotal': _resourcesTotal,
      };

  ExtraVideoDownloadingItem.fromMap(
    Map<String, dynamic> map,
    DownloadProgressCallback onFinish,
    DownloadProgressCallback onError,
    DownloadProgressCallbackAsync updateInfo,
  )   : sourceKey = map['sourceKey'] as String,
        videoId = map['videoId'] as String,
        _title = map['title'] as String,
        _subtitle = map['subtitle'] as String,
        _poster = map['poster'] as String,
        _tags = List<String>.from(map['tags'] as List),
        _quality = map['quality'] as String,
        _actualQuality = map['actualQuality'] as String? ?? '',
        _bytes = map['bytes'] as int? ?? 0,
        _total = map['total'] as int? ?? 0,
        _resourcesDone = map['resourcesDone'] as int? ?? 0,
        _resourcesTotal = map['resourcesTotal'] as int? ?? 0,
        super.fromMap(map, onFinish, onError, updateInfo) {
    if (_bytes < 0 ||
        _total < _bytes ||
        _resourcesDone < 0 ||
        _resourcesTotal < _resourcesDone) {
      throw const FormatException('Invalid video download progress');
    }
    _validate();
  }

  void _validate() {
    if (_title.trim().isEmpty ||
        _quality.trim().isEmpty ||
        _tags.any((tag) => tag.trim().isEmpty) ||
        type != extraVideoType(sourceKey) ||
        id != extraVideoDownloadId(sourceKey, videoId)) {
      throw const FormatException('Invalid video download identity');
    }
  }

  @override
  Future<DownloadedItem> toDownloadedItem() async {
    if (_isHls) {
      final manifest = File('$path/$extraVideoPlaylistName');
      if (!await manifest.exists() ||
          !await manifest
              .readAsString()
              .then((text) => text.contains('#EXT-X-ENDLIST'))) {
        throw const FormatException('Missing HLS manifest');
      }
    } else {
      await verifyMp4File(File('$path/$extraVideoFileName'), _total);
    }
    return ExtraVideoDownloadedItem(
      sourceKey: sourceKey,
      videoId: videoId,
      title: _title,
      subtitle: _subtitle,
      poster: _poster,
      videoTags: _tags,
      quality: _actualQuality.isEmpty ? _quality : _actualQuality,
      size: await getFolderSize(Directory(path)),
    );
  }
}

bool isHlsStream(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && uri.path.toLowerCase().endsWith('.m3u8');
}

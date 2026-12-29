import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_progress.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/video_download_http.dart';
import 'package:pica_comic/network/missav/browser_download_transport.dart';
import 'package:pica_comic/network/network_logging.dart';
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

Map<String, String> missAvHlsHeaders(String targetUrl) => hlsCrossSiteHeaders(
    sourceOrigin: MissAvNetwork.baseUrl,
    userAgent: verifiedUserAgentFor(Uri.parse(MissAvNetwork.baseUrl)) ?? webUA,
    targetUrl: targetUrl);

class MissAvDownloadingItem extends DownloadingItem {
  /// Session-level hint: once Dio playlist fetch is blocked by surrit WAF (403),
  /// subsequent transfers go straight to the WebView fetch transport.
  static bool preferBrowserTransport = false;
  MissAvDownloadingItem(
      this.video,
      this.quality,
      DownloadProgressCallback? onFinish,
      DownloadProgressCallback? onError,
      DownloadProgressCallbackAsync? updateInfo,
      {String? initialMediaUrl,
      this.transportFactory})
      : _initialMediaUrl = initialMediaUrl,
        super(onFinish, onError, updateInfo, missAvDownloadId(video.brief.id),
            type: DownloadType.missav);
  final MissAvVideo video;
  final int quality;
  final MissAvDownloadTransport Function(String pageUrl)? transportFactory;
  String? _initialMediaUrl;
  String _actualQuality = '自动';
  int _bytes = 0,
      _total = 0,
      _generation = 0,
      _resourcesDone = 0,
      _resourcesTotal = 0;
  Future<void>? _work, _stopping;
  CancelToken? _requests;
  FileDownloader? _downloader;
  MissAvDownloadTransport? _browserTransport;
  bool _browserTransportActive = false;
  CancelToken? _transportCancel;
  @override
  Map<String, String> get headers => missAvHlsHeaders('https://missav.ai/');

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
  int get downloadedBytes => _bytes;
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
      String destination, String? proxy, String resumeKey) {
    if (_browserTransportActive && _browserTransport != null) {
      return _BrowserSegmentFileDownloader(
          resourceUrl: resource.url,
          savePath: destination,
          transport: _browserTransport!,
          cancelToken: _transportCancel ??= CancelToken());
    }
    return FileDownloader(resource.url.toString(), destination, proxy,
        headers: missAvHlsHeaders(resource.url.toString()),
        resumeKey: resumeKey,
        maxConcurrent: 1,
        shareCookies: true,
        challengeHosts: const {'missav.ai', 'surrit.com'});
  }

  @visibleForTesting
  Future<String> loadDirectPlaylist(Uri url, CancelToken token) async {
    return fetchVideoPlaylist(
        url: url,
        headers: missAvHlsHeaders(url.toString()),
        cancelToken: token,
        challengeHosts: const {'missav.ai', 'surrit.com'},
        sourceKey: missavKey,
        sourceOrigin: MissAvNetwork.baseUrl);
  }

  @visibleForTesting
  Future<String> loadPlaylist(Uri url, CancelToken token) async {
    if (_browserTransportActive && _browserTransport != null) {
      return _fetchBrowserTextWithHostFallback(url, token);
    }
    if (preferBrowserTransport) {
      _browserTransport ??= transportFactory?.call(video.url) ??
          WebViewMissAvDownloadTransport(pageUrl: video.url);
      final text = await _fetchBrowserTextWithHostFallback(url, token);
      _browserTransportActive = true;
      preferBrowserTransport = true;
      _transportCancel = token;
      return text;
    }
    try {
      return await loadDirectPlaylist(url, token);
    } catch (error) {
      if (token.isCancelled) rethrow;
      // Surrit's Cloudflare WAF blocks non-browser TLS fingerprints with a bare
      // 403 (no cf-mitigated header). Switch to real WebView fetch for the rest
      // of this transfer instead of burning retries through Dio.
      _browserTransport ??= transportFactory?.call(video.url) ??
          WebViewMissAvDownloadTransport(pageUrl: video.url);
      Log.warning('MissAV',
          'Direct playlist fetch blocked (${error.runtimeType}); switching to browser transport');
      final text = await _fetchBrowserTextWithHostFallback(url, token);
      _browserTransportActive = true;
      _transportCancel = token;
      return text;
    }
  }

  Future<String> _fetchBrowserTextWithHostFallback(
      Uri url, CancelToken token) async {
    final transport = _browserTransport!;
    try {
      return await transport.fetchText(url, cancelToken: token);
    } catch (_) {
      final host = url.host.toLowerCase();
      if (host != 'surrit.com' && host != 'c.surrit.com') rethrow;
      final altHost = host == 'surrit.com' ? 'c.surrit.com' : 'surrit.com';
      return await transport.fetchText(url.replace(host: altHost),
          cancelToken: token);
    }
  }

  @visibleForTesting
  Future<void> debugRunTransferWithToken(CancelToken token) async {
    if (directory == null) await onStart();
    try {
      await _transfer(_generation, token);
    } catch (e) {
      // Re-throw nothing only when paused/cancelled, otherwise surface errors.
      if (!token.isCancelled) rethrow;
    }
  }

  @visibleForTesting
  Future<List<String>> debugListHlsFolders() async {
    final dir = Directory(path);
    if (!await dir.exists()) return [];
    final names = <String>[];
    await for (final e in dir.list()) {
      if (e is Directory &&
          e.path.split(Platform.pathSeparator).last.startsWith('hls-')) {
        names.add(e.path);
      }
    }
    return names;
  }

  @visibleForTesting
  Future<void> debugRunTransfer() async {
    if (directory == null) await onStart();
    final token = _transportCancel ??= CancelToken();
    try {
      await _transfer(_generation, token);
    } finally {
      await _disposeBrowserTransport();
    }
  }

  @visibleForTesting
  Future<void> debugDisposeForTest() => _disposeBrowserTransport();

  Future<void> _disposeBrowserTransport() async {
    final transport = _browserTransport;
    _browserTransport = null;
    _browserTransportActive = false;
    _transportCancel?.cancel('Browser transport closed');
    _transportCancel = null;
    await transport?.dispose();
  }

  bool _current(int run) => run == _generation;
  @override
  void start() {
    if (_work != null && _stopping == null) {
      // Previous run hasn't finished unwinding yet; stop it first then restart
      // instead of silently dropping the user's resume request.
      unawaited(pause().then((_) {
        if (_stopping == null) start();
      }));
      return;
    }
    runRecorder(externalSamples: true);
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
      stopRecorder();
      await _disposeBrowserTransport();
      if (failure != null) {
        failureReason = describeVideoDownloadFailure(failure);
        Log.error('Download',
            'HLS download failed: ${safeNetworkError(failure)}; reason=${failure is VideoTransportException ? failure.summary : failureReason}');
        await onError?.call();
      } else if (identical(DownloadManager().downloading.firstOrNull, this)) {
        await onFinish?.call();
      }
    } catch (error) {
      Log.error('Download', 'HLS queue callback failed: ${error.runtimeType}');
      if (_current(run)) {
        stopRecorder();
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
    final folder = await resolveReusableHlsFolder(Directory(path),
        qualityLabel:
            '${variants.isNotEmpty ? _actualQuality : quality.toString()}');
    _resourcesTotal = plan.resources.length;
    if (!_current(run)) return;
    // Count already-downloaded segments once up front so progress resumes from
    // its previous value instead of flashing 0 while looping.
    var doneCount = 0, doneBytes = 0;
    for (final resource in plan.resources) {
      final file = File('${folder.path}/${resource.name}');
      final len = file.existsSync() ? file.lengthSync() : 0;
      if (len > 0 && (!resource.key || len == 16)) {
        doneCount++;
        doneBytes += len;
      }
    }
    _resourcesDone = doneCount;
    _bytes = doneBytes;
    _total = doneBytes;
    await updateInfo?.call();
    if (!_current(run)) return;
    final proxy = await loadProxy();
    if (!_current(run)) return;
    final pending = <MissAvHlsResource>[
      for (final resource in plan.resources)
        if (!_isCompleteFile(
            File('${folder.path}/${resource.name}'), resource.key))
          resource
    ];
    if (pending.isEmpty) {
      // All segments already cached.
    } else if (_browserTransportActive) {
      await _downloadBrowserSegmentsConcurrently(
          run, folder, plan, pending, proxy);
    } else {
      for (final resource in pending) {
        await _downloadOneSegment(run, folder, plan, resource, proxy);
      }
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

  bool _isCompleteFile(File file, bool isKey) {
    if (!file.existsSync()) return false;
    final len = file.lengthSync();
    return len > 0 && (!isKey || len == 16);
  }

  Future<void> _downloadBrowserSegmentsConcurrently(
      int run,
      Directory folder,
      MissAvHlsPlan plan,
      List<MissAvHlsResource> pending,
      String? proxy) async {
    var nextIndex = 0;
    var concurrency = 2;
    final attempts = <String, int>{};
    Object? fatalError;

    Future<void> worker() async {
      while (_current(run) && fatalError == null) {
        if (nextIndex >= pending.length) return;
        final resource = pending[nextIndex++];
        final file = File('${folder.path}/${resource.name}');
        if (_isCompleteFile(file, resource.key)) continue;
        try {
          await _downloadOneSegment(run, folder, plan, resource, proxy);
        } catch (e) {
          if (!_current(run) || _requests?.isCancelled == true) return;
          attempts[resource.name] = (attempts[resource.name] ?? 0) + 1;
          if ((attempts[resource.name] ?? 0) >= 3) {
            fatalError = e;
            return;
          }
          // Reduce pressure on 403s by serializing further requests briefly.
          concurrency = 1;
          pending.add(resource);
          await Future<void>.delayed(const Duration(milliseconds: 600));
        }
      }
    }

    final first = worker();
    final second =
        Future<void>.delayed(const Duration(milliseconds: 120)).then((_) {
      if (concurrency >= 2) return worker();
    });
    await Future.wait([first, second]);
    final failure = fatalError;
    if (failure != null) {
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
  }

  Future<void> _downloadOneSegment(int run, Directory folder,
      MissAvHlsPlan plan, MissAvHlsResource resource, String? proxy) async {
    final file = File('${folder.path}/${resource.name}');
    final downloader = createDownloader(resource, '${file.path}.part', proxy,
        '${plan.fingerprint}:${resource.name}');
    _downloader = downloader;
    var finished = false;
    final downloaded = <int>[0];
    Timer? liveSpeedTimer;
    if (_browserTransportActive && _browserTransport != null) {
      final transport = _browserTransport!;
      var lastBytes = transport.receivedBytes;
      liveSpeedTimer = Timer.periodic(const Duration(milliseconds: 400), (_) {
        if (!_current(run)) return;
        final received = transport.receivedBytes;
        final delta = received - lastBytes;
        lastBytes = received;
        if (delta > 0) {
          recordSpeed((delta * 2.5).round());
          DownloadManager().notifyListeners();
        }
      });
    }
    try {
      await for (final status in downloader.start()) {
        if (!_current(run)) break;
        downloaded[0] = status.downloadedBytes;
        if (status.bytesPerSecond > 0) {
          recordSpeed(status.bytesPerSecond);
        }
        if (status.isFinished) finished = true;
        await updateInfo?.call();
      }
    } finally {
      liveSpeedTimer?.cancel();
      await downloader.stop();
      if (identical(_downloader, downloader)) _downloader = null;
    }
    if (!_current(run)) return;
    final written = downloaded[0];
    if (!finished || written <= 0 || (resource.key && written != 16)) {
      throw const FormatException('Incomplete HLS resource');
    }
    await File('${file.path}.part').rename(file.path);
    _resourcesDone++;
    _bytes += written;
    _total = _bytes;
    await updateInfo?.call();
  }

  @override
  Future<void> pause() {
    ++_generation;
    stopRecorder();
    if (_stopping != null) return _stopping!;
    _requests?.cancel('HLS paused');
    final work = _work, downloader = _downloader;
    final stop = () async {
      try {
        await downloader?.stop().timeout(const Duration(seconds: 2));
      } catch (_) {}
      try {
        await _disposeBrowserTransport().timeout(const Duration(seconds: 3));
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
    if (directory == null || DownloadManager().isExists(id)) return;
    try {
      final folder = Directory(path);
      if (await folder.exists()) {
        await folder
            .delete(recursive: true)
            .timeout(const Duration(seconds: 4));
      }
    } catch (_) {
      // Leftover partial files are handled by the residue cleaner.
    }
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
      DownloadProgressCallbackAsync updateInfo,
      {this.transportFactory})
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

class _BrowserSegmentFileDownloader extends FileDownloader {
  _BrowserSegmentFileDownloader({
    required Uri resourceUrl,
    required String savePath,
    required this.transport,
    required this.cancelToken,
  }) : super(resourceUrl.toString(), savePath, null);

  final MissAvDownloadTransport transport;
  final CancelToken cancelToken;
  bool _stopped = false;

  @override
  Stream<DownloadingStatus> start() async* {
    final sw = Stopwatch()..start();
    final uri = Uri.parse(url);
    Uint8List bytes;
    try {
      bytes = await transport.fetchBytes(uri, cancelToken: cancelToken);
    } catch (_) {
      final host = uri.host.toLowerCase();
      if (host == 'surrit.com' || host == 'c.surrit.com') {
        final altHost = host == 'surrit.com' ? 'c.surrit.com' : 'surrit.com';
        bytes = await transport.fetchBytes(uri.replace(host: altHost),
            cancelToken: cancelToken);
      } else {
        rethrow;
      }
    }
    if (_stopped || cancelToken.isCancelled) return;
    final file = File(savePath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    final seconds = sw.elapsedMilliseconds / 1000.0;
    final speed = seconds > 0 ? (bytes.length / seconds).round() : bytes.length;
    yield DownloadingStatus(
        bytes.length, bytes.length, speed > 0 ? speed : 1, true);
  }

  @override
  Future<void> stop() async {
    _stopped = true;
  }
}

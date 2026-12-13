import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/built_in/rule34video.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/file_downloader.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';

const _enabled = bool.fromEnvironment('R34_LIVE');
const _maxVideoBytes = 32 * 1024 * 1024;

int _seconds(String value) {
  final parts = value.split(':');
  if (parts.isEmpty || parts.length > 3) return 1 << 30;
  var total = 0;
  for (final part in parts) {
    final number = int.tryParse(part);
    if (number == null || number < 0) return 1 << 30;
    total = total * 60 + number;
  }
  return total > 0 ? total : 1 << 30;
}

T _data<T>(Res<T> response, String stage) {
  if (response.error) {
    throw StateError('$stage failed: ${response.errorMessage}');
  }
  return response.data;
}

Future<({int size, Uint8List bytes})> _range(Uri uri, String range) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != HttpStatus.partialContent) {
      throw StateError('Relay Range status ${response.statusCode}');
    }
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(
        response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    if (match == null) throw StateError('Missing Content-Range');
    final start = int.parse(match[1]!);
    final end = int.parse(match[2]!);
    final total = int.parse(match[3]!);
    if ('bytes=$start-$end' != range ||
        total <= end ||
        total > _maxVideoBytes) {
      throw StateError('Range response exceeds the short-download budget');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      bytes.add(chunk);
      if (bytes.length > end - start + 1) {
        throw StateError('Range body too large');
      }
    }
    if (bytes.length != end - start + 1) throw StateError('Incomplete Range');
    return (size: total, bytes: bytes.takeBytes());
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('live source, two pages, categories, search, relay Range and short MP4',
      () async {
    final root = await Directory.systemTemp.createTemp('r34-live-');
    final oldData = appdata;
    final oldSources = ComicSource.sources;
    final oldOverrides = HttpOverrides.current;
    final oldProxy = proxyHttpOverrides;
    final oldJar = SingleInstanceCookieJar.instance;
    SingleInstanceCookieJar.instance = null;
    final jar = SingleInstanceCookieJar(':memory:');
    final evidence = <String, Object?>{'passed': false, 'stages': <String>[]};
    final stages = evidence['stages'] as List<String>;
    R34StreamRelay? relay;
    FileDownloader? downloader;
    String stage = 'setup';
    try {
      App.dataPath = App.cachePath = root.path;
      appdata = Appdata();
      appdata.settings[networkProxySettingIndex] =
          const String.fromEnvironment('R34_LIVE_PROXY');
      appdata.settings[vpnAutoSwitchSettingIndex] = '0';
      appdata.settings[58] = '0';
      appdata.appSettings.setComicSourceEnabled(rule34videoKey, true);
      ComicSource.sources = [rule34video];
      HttpOverrides.global = null;
      proxyHttpOverrides = null;
      final network = Rule34VideoNetwork();
      stage = 'latest';
      final first =
          _data(await network.getList(Rule34VideoNetwork.latestPath, 1), stage);
      expect(first, isNotEmpty);
      stage = 'page2';
      final second =
          _data(await network.getList(Rule34VideoNetwork.latestPath, 2), stage);
      expect(second, isNotEmpty);
      expect(
          second
              .map((v) => v.id)
              .toSet()
              .difference(first.map((v) => v.id).toSet()),
          isNotEmpty);
      stages.addAll(['latest', 'page2']);
      stage = 'categories';
      final categories = _data(await network.getCategories(1), stage);
      expect(categories, isNotEmpty);
      expect(_data(await network.getList(categories.first.path, 1), 'category'),
          isNotEmpty);
      stages.add('categories');
      stage = 'search';
      expect(_data(await network.search('animation', 1), stage), isNotEmpty);
      stages.add('search');
      stage = 'short-video';
      final candidates = [...first, ...second]
          .where((video) => _seconds(video.duration) <= 30)
          .toList()
        ..sort((a, b) => _seconds(a.duration).compareTo(_seconds(b.duration)));
      expect(candidates, isNotEmpty,
          reason: 'No <=30 second video in two bounded pages');
      final brief = candidates.first;
      final video = _data(await network.getVideo(brief.id), 'detail');
      expect(video.number, brief.id.split('/').first);
      expect(video.sources, isNotEmpty);
      final source = pickR34Source(video.sources, '480p')!;
      evidence['videoNumber'] = video.number;
      evidence['quality'] = source.label;
      stages.add('detail');
      stage = 'relay-range';
      relay = await R34StreamRelay.start(Uri.parse(source.url));
      final prefix = await _range(relay.uri, 'bytes=0-1023');
      expect(ascii.decode(prefix.bytes.sublist(4, 8)), 'ftyp');
      final tail = await _range(
          relay.uri, 'bytes=${prefix.size - 1024}-${prefix.size - 1}');
      expect(tail.size, prefix.size);
      evidence['bytes'] = prefix.size;
      stages.add('relay-range');
      stage = 'short-download';
      final file = File('${root.path}/video.mp4');
      downloader = FileDownloader(relay.uri.toString(), file.path, null,
          client: ProxyHttpOverrides(null).createHttpClient(null),
          maxConcurrent: 1,
          resumeKey: 'r34-live:${video.number}:${source.label}',
          headers: const {
            'User-Agent': webUA,
            'Referer': '${Rule34VideoNetwork.baseUrl}/'
          });
      var finished = false;
      await for (final progress
          in downloader.start().timeout(const Duration(seconds: 90))) {
        if (progress.totalBytes > _maxVideoBytes ||
            progress.downloadedBytes > _maxVideoBytes) {
          throw StateError('Download exceeds byte budget');
        }
        finished |= progress.isFinished;
      }
      expect(finished, isTrue);
      expect(await file.length(), prefix.size);
      expect(
          await file
              .openRead(0, 1024)
              .fold<List<int>>([], (a, b) => a..addAll(b)),
          prefix.bytes);
      evidence['sha256'] =
          (await sha256.bind(file.openRead()).first).toString();
      stages.add('short-download');
      evidence['passed'] = true;
    } catch (error) {
      evidence['failedStage'] = stage;
      evidence['errorType'] = error.runtimeType.toString();
      evidence['relayFailures'] = LogManager.logs
          .where((entry) => entry.title == 'Video')
          .map((entry) => entry.content)
          .where((message) =>
              RegExp(r'^Stream (?:relay failed|redirect rejected): [A-Za-z]+$')
                  .hasMatch(message))
          .take(8)
          .toList();
      rethrow;
    } finally {
      await downloader?.stop();
      await relay?.close();
      jar.dispose();
      SingleInstanceCookieJar.instance = oldJar;
      appdata = oldData;
      ComicSource.sources = oldSources;
      HttpOverrides.global = oldOverrides;
      proxyHttpOverrides = oldProxy;
      await root.delete(recursive: true);
      final report = File('build/r34-live-result.json');
      await report.parent.create(recursive: true);
      await report.writeAsString(jsonEncode(evidence));
      printOnFailure('R34 live: ${jsonEncode(evidence)}');
    }
  }, skip: !_enabled, timeout: const Timeout(Duration(minutes: 5)));
}

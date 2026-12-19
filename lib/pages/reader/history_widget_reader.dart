import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../comic_source/comic_source.dart';
import '../../foundation/data_maintenance.dart';
import '../../foundation/follow_updates/snapshot.dart';
import '../../foundation/follow_updates/source_loader.dart';
import '../../foundation/history.dart';
import '../../foundation/history_widget.dart';
import '../../foundation/source_ids.dart';
import '../../foundation/local_library/library.dart';
import '../../network/cookie_jar.dart';
import '../../network/eh_network/eh_main_network.dart';
import '../../network/eh_network/eh_models.dart';
import '../../network/hitomi_network/hitomi_main_network.dart';
import '../../network/hitomi_network/hitomi_models.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/nhentai_network/nhentai_main_network.dart';
import '../../network/res.dart';
import '../../network/rule34video/download.dart';
import '../../network/rule34video/models.dart';
import '../../network/rule34video/rule34video_network.dart';
import '../rule34video/video_page.dart';
import 'comic_reading_page.dart';

String _session(ComicSource source) {
  final domains = switch (source.key) {
    'ehentai' => ['https://e-hentai.org', 'https://exhentai.org'],
    'nhentai' => ['https://nhentai.net'],
    _ => <String>[],
  };
  const names = {
    'ipb_member_id',
    'ipb_pass_hash',
    'igneous',
    'sessionid',
    'access_token',
    'refresh_token',
    'api_key',
    'authorization',
  };
  final cookies = <String>[];
  for (final domain in domains) {
    for (final cookie in SingleInstanceCookieJar.instance
            ?.loadForRequest(Uri.parse(domain)) ??
        const []) {
      if (names.contains(cookie.name)) {
        cookies.add('$domain:${cookie.name}:${cookie.value}');
      }
    }
  }
  cookies.sort();
  return sha256
      .convert(utf8.encode(jsonEncode([
        source.data['account'],
        source.data['token'],
        cookies,
      ])))
      .toString();
}

class HistoryWidgetReadSession {
  HistoryWidgetReadSession._(
      this.identity, this.history, this._source, this._allowed, this._sources) {
    _fingerprint = _source == null ? null : _session(_source);
    _sourceEpoch = _source?.requestEpoch.value;
    _jm = identity.sourceKey == 'jm' ? JmNetwork() : null;
    _jmGeneration = _jm?.commentSessionGeneration;
    HistoryManager.readingChanges.addListener(_historyChanged);
  }

  final HistoryWidgetIdentity identity;
  final HistoryManager history;
  final ComicSource? _source;
  final bool Function() _allowed;
  final List<ComicSource> Function() _sources;
  late final String? _fingerprint;
  late final int? _sourceEpoch;
  late final JmNetwork? _jm;
  late final int? _jmGeneration;
  bool _closed = false;
  bool _deleted = false;
  late ReadingData data;
  R34Video? video;
  R34DownloadedVideo? downloadedVideo;
  Rule34VideoNetwork? videoNetwork;
  int? knownPages;

  History? _record() {
    if (!history.isOpen || !identical(HistoryManager.cache, history)) {
      return null;
    }
    final record = history.findSync(identity.target);
    return record?.type.value == identity.type ? record : null;
  }

  void _historyChanged() {
    if (_record() == null) _deleted = true;
  }

  bool get isCurrent {
    if (_closed || _deleted || !_allowed() || _record() == null) return false;
    if (_source == null) {
      return identity.type == -1 ||
          identity.videoId != null &&
              downloadedVideo != null &&
              !_sources().any((source) => source.key == rule34videoKey);
    }
    final matches = _sources()
        .where((source) =>
            source.key == identity.sourceKey ||
            (identity.type < -1 || identity.type > 5) &&
                sourceIdMatches(identity.type, source.key))
        .take(2)
        .toList();
    return matches.length == 1 &&
        identical(matches.single, _source) &&
        _source.requestEpoch.value == _sourceEpoch &&
        _session(_source) == _fingerprint &&
        (_jm == null ||
            identical(JmNetwork.cache, _jm) &&
                _jm.commentSessionGeneration == _jmGeneration);
  }

  ({int ep, int page})? position() {
    if (!isCurrent) return null;
    if (identity.videoId != null) return null;
    final current = _record()!;
    if (current.ep < 1 || current.page < 1) return null;
    if (data is LocalFolderReadingData) {
      final local = data as LocalFolderReadingData;
      final book = local.index.book(local.id);
      final root = book == null ? null : local.index.root(book.rootId);
      if (book == null ||
          root == null ||
          root.needsReattach ||
          jsonEncode(book.toJson()) != jsonEncode(local.book.toJson()) ||
          jsonEncode(root.location.toJson()) !=
              jsonEncode(local.root.location.toJson()) ||
          local.index.position(local.id) == null) {
        return null;
      }
      return local.resume();
    }
    if (data.hasEp) {
      if (data.eps == null || current.ep > data.eps!.length) return null;
    } else if (current.ep != 1) {
      return null;
    }
    if (knownPages != null && current.page > knownPages!) return null;
    return (ep: current.ep, page: current.page);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    HistoryManager.readingChanges.removeListener(_historyChanged);
  }
}

class HistoryWidgetReader {
  HistoryWidgetReader({
    Future<Res<FollowUpdateSnapshot>> Function(String, String)? loadChapters,
    Future<Res<Gallery>> Function(String)? loadEh,
    Future<Res<HitomiComic>> Function(String)? loadHitomi,
    Future<Res<NhentaiComic>> Function(String)? loadNhentai,
    List<ComicSource> Function()? sources,
    LocalLibrary? localLibrary,
    Future<R34DownloadedVideo?> Function(String)? loadDownloadedVideo,
    Rule34VideoNetwork Function(ComicSource)? videoNetwork,
  })  : _loadChapters = loadChapters ?? FollowUpdateSourceLoader().load,
        _loadEh = loadEh ?? ((target) => EhNetwork().getGalleryInfo(target)),
        _loadHitomi = loadHitomi ?? ((id) => HiNetwork().getComicInfo(id)),
        _loadNhentai =
            loadNhentai ?? ((id) => NhentaiNetwork().getComicInfo(id)),
        _sources = sources ?? (() => ComicSource.sources),
        _localLibrary = localLibrary,
        _loadDownloadedVideo = loadDownloadedVideo ?? findR34DownloadedVideo,
        _videoNetwork = videoNetwork ?? Rule34VideoNetwork.forSource;

  final Future<Res<FollowUpdateSnapshot>> Function(String, String)
      _loadChapters;
  final Future<Res<Gallery>> Function(String) _loadEh;
  final Future<Res<HitomiComic>> Function(String) _loadHitomi;
  final Future<Res<NhentaiComic>> Function(String) _loadNhentai;
  final List<ComicSource> Function() _sources;
  final LocalLibrary? _localLibrary;
  final Future<R34DownloadedVideo?> Function(String) _loadDownloadedVideo;
  final Rule34VideoNetwork Function(ComicSource) _videoNetwork;

  Future<Res<HistoryWidgetReadSession>> prepare(HistoryWidgetIdentity identity,
      {required bool Function() isCurrent}) async {
    HistoryWidgetReadSession? session;
    try {
      await DataMaintenance.waitForIdle();
      if (!isCurrent()) return const Res.error('续读请求已变化');
      final history = HistoryManager.cache;
      final record =
          history?.isOpen == true ? history!.findSync(identity.target) : null;
      if (record == null || record.type.value != identity.type) {
        return const Res.error('阅读记录已删除或来源不匹配');
      }
      final key = identity.sourceKey;
      final matches = _sources()
          .where((source) =>
              source.key == key ||
              (identity.type < -1 || identity.type > 5) &&
                  sourceIdMatches(identity.type, source.key))
          .take(2)
          .toList();
      final videoId = identity.videoId;
      if (videoId != null) {
        if (matches.length > 1 ||
            matches.isNotEmpty &&
                (matches.single.key != rule34videoKey ||
                    matches.single.intKey != identity.type)) {
          return const Res.error('来源已移除或身份不明确');
        }
        session = HistoryWidgetReadSession._(
            identity, history!, matches.firstOrNull, isCurrent, _sources);
        final local = await _loadDownloadedVideo(videoId);
        if (local != null && local.video.number != videoId.split('/').first) {
          throw const FormatException('Video identity mismatch');
        }
        session.downloadedVideo = local;
        if (!session.isCurrent) {
          session.close();
          return const Res.error('续读请求已变化');
        }
        R34Video? video = local?.video;
        if (matches.isNotEmpty) {
          final client = _videoNetwork(matches.single);
          session.videoNetwork = client;
          final response = await client.getVideo(videoId);
          if (!response.error) video = response.data;
        }
        if (video == null || video.number != videoId.split('/').first) {
          throw const FormatException('Video unavailable');
        }
        session.video = video;
        if (!session.isCurrent) {
          session.close();
          return const Res.error('续读请求已变化');
        }
        return Res(session);
      }
      if (identity.type != -1 &&
          (key == null ||
              matches.length != 1 ||
              matches.single.key != key ||
              (identity.type < -1 || identity.type > 5) &&
                  matches.single.intKey != identity.type)) {
        return const Res.error('来源已移除或身份不明确');
      }
      session = HistoryWidgetReadSession._(identity, history!,
          identity.type == -1 ? null : matches.single, isCurrent, _sources);
      switch (identity.type) {
        case -1:
          final library = _localLibrary ?? LocalLibrary.instance;
          final book = library.index.book(identity.target);
          final root = book == null ? null : library.index.root(book.rootId);
          if (book == null || root == null) {
            throw const FormatException('Local library unavailable');
          }
          session.data =
              LocalFolderReadingData(book, root, library.index, library.images);
        case 1:
          final gallery = _data(await _loadEh(identity.target));
          final pages = int.tryParse(gallery.maxPage);
          if (gallery.link != identity.target || pages == null || pages < 1) {
            throw const FormatException('Invalid gallery');
          }
          session.data = EhReadingData(gallery);
          session.knownPages = pages;
        case 3:
          final id = hitomiGalleryIdFromTarget(identity.target);
          if (id == null) throw const FormatException('Invalid gallery ID');
          final comic = _data(await _loadHitomi(id));
          if (comic.id != id || comic.files.isEmpty) {
            throw const FormatException('Invalid gallery');
          }
          // Keep the history target, including a legacy URL, authoritative for this session.
          session.data = HitomiReadingData(comic.title, id,
              List.unmodifiable(comic.files), canonicalHitomiTarget(id));
          session.knownPages = comic.files.length;
        case 5:
          final comic = _data(await _loadNhentai(identity.target));
          if (comic.id != identity.target ||
              comic.pages != null && comic.pages! < 1) {
            throw const FormatException('Invalid gallery');
          }
          session.data = NhentaiReadingData(comic.title, comic.id);
          session.knownPages = comic.pages;
        default:
          final snapshot = _data(await _loadChapters(key!, identity.target));
          if (snapshot.key != (source: key, id: identity.target)) {
            throw const FormatException('Comic identity mismatch');
          }
          final chapters = snapshot.chapters;
          if (chapters != null &&
              (chapters.isEmpty ||
                  chapters.indexed.any((e) => e.$2.readerEpisode != e.$1 + 1) ||
                  chapters.map((e) => e.id).toSet().length !=
                      chapters.length)) {
            throw const FormatException('Invalid chapters');
          }
          final eps = chapters == null
              ? null
              : Map<String, String>.unmodifiable(
                  {for (final chapter in chapters) chapter.id: chapter.title});
          session.data = switch (identity.type) {
            0 when eps?.isNotEmpty == true => PicacgReadingData.fromChapters(
                snapshot.title, identity.target, eps!),
            2 => JmReadingData(
                snapshot.title,
                identity.target,
                eps?.keys.toList() ?? [identity.target],
                eps?.values.toList() ?? [snapshot.title]),
            4 => HtReadingData(snapshot.title, identity.target, eps),
            0 => throw const FormatException('Missing chapters'),
            _ =>
              _custom(session._source!, identity.target, snapshot.title, eps),
          };
      }
      if (!session.isCurrent) {
        session.close();
        return const Res.error('续读请求、来源或阅读记录已变化');
      }
      return Res(session);
    } catch (error) {
      session?.close();
      return const Res.error('准备续读失败，请从历史记录重新打开');
    }
  }

  static T _data<T>(Res<T> result) {
    if (result.error) throw StateError('Reading source unavailable');
    return result.data;
  }

  static ReadingData _custom(
      ComicSource source, String id, String title, Map<String, String>? eps) {
    if (source.loadComicPages == null) {
      throw StateError('Reading not supported');
    }
    return CustomReadingData(id, title, source, eps);
  }
}

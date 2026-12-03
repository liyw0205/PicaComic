import '../../comic_source/comic_source.dart';
import '../../network/cache_network.dart';
import '../../network/htmanga_network/htmanga_main_network.dart';
import '../../network/htmanga_network/models.dart';
import '../../network/jm_network/jm_models.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/network_logging.dart';
import '../../network/picacg_network/methods.dart';
import '../../network/res.dart';
import 'snapshot.dart';

class FollowUpdateSourceLoader {
  FollowUpdateSourceLoader({
    PicacgNetwork? picacg,
    Future<Res<JmComicInfo>> Function(String)? loadJm,
    Future<Res<HtComicInfo>> Function(String)? loadHt,
    ComicSource? Function(String)? findSource,
  })  : _picacg = picacg,
        _loadJm = loadJm ?? ((id) => JmNetwork().getComicInfo(id)),
        _loadHt = loadHt ?? ((id) => HtmangaNetwork().getComicInfo(id)),
        _findSource = findSource ?? ComicSource.find;

  final PicacgNetwork? _picacg;
  final Future<Res<JmComicInfo>> Function(String) _loadJm;
  final Future<Res<HtComicInfo>> Function(String) _loadHt;
  final ComicSource? Function(String) _findSource;

  Future<Res<FollowUpdateSnapshot>> load(
      String sourceKey, String comicId) async {
    try {
      if (sourceKey.trim().isEmpty || comicId.trim().isEmpty) {
        throw const FormatException('Missing comic identity');
      }
      switch (sourceKey) {
        case 'picacg':
          return await _loadPicacg(comicId);
        case 'jm':
          final result = await _loadJm(comicId);
          if (result.error) return Res.fromErrorRes(result);
          final info = result.data;
          _checkIdentity(comicId, info.id);
          final chapters = info.series.values.toList();
          return Res(FollowUpdateSnapshot(
            sourceKey: sourceKey,
            comicId: comicId,
            title: info.name,
            cover: info.cover,
            chapters: chapters.isEmpty
                ? null
                : [
                    for (var i = 0; i < chapters.length; i++)
                      FollowUpdateChapter(
                        id: chapters[i],
                        title: info.epNames.elementAtOrNull(i) ?? '',
                        readerEpisode: i + 1,
                      ),
                  ],
            unavailableReason: chapters.isEmpty ? '来源未提供可核对的章节' : null,
          ));
        case 'htmanga':
          final result = await _loadHt(comicId);
          if (result.error) return Res.fromErrorRes(result);
          final info = result.data;
          _checkIdentity(comicId, info.id);
          return Res(FollowUpdateSnapshot(
            sourceKey: sourceKey,
            comicId: comicId,
            title: info.name,
            cover: info.cover,
            chapters: _chapters(info.chapters),
            unavailableReason:
                info.chapters?.isNotEmpty == true ? null : '来源未提供可核对的章节或更新时间',
          ));
        case 'ehentai':
        case 'hitomi':
        case 'nhentai':
          return Res(FollowUpdateSnapshot(
            sourceKey: sourceKey,
            comicId: comicId,
            title: '',
            cover: '',
            unavailableReason: '来源未提供可靠的章节变化或更新时间',
          ));
        default:
          return await _loadCustom(sourceKey, comicId);
      }
    } catch (error) {
      return Res.error(error is FormatException
          ? '来源返回的作品或章节数据不完整，暂时无法判断更新'
          : safeNetworkError(error));
    }
  }

  Future<Res<FollowUpdateSnapshot>> _loadPicacg(String comicId) async {
    final network = _picacg ?? PicacgNetwork();
    final result = await network.get('${network.apiUrl}/comics/$comicId',
        expiredTime: CacheExpiredTime.no);
    if (result.error) return Res.fromErrorRes(result);
    final info = result.data['data']['comic'] as Map;
    _checkIdentity(comicId, info['_id']);
    final resultChapters = await network.getEpisodes(comicId);
    if (resultChapters.error) return Res.fromErrorRes(resultChapters);
    final episodes = resultChapters.data;
    if (info['epsCount'] is! int || info['epsCount'] != episodes.length) {
      throw const FormatException('Comic chapter count changed during check');
    }
    final chapters = <FollowUpdateChapter>[];
    for (var i = 0; i < episodes.length; i++) {
      final episode = episodes[i];
      if (episode.id == null || episode.order != i + 1) {
        throw const FormatException(
            'Missing stable chapter ID or reader order');
      }
      chapters.add(FollowUpdateChapter(
        id: episode.id!,
        title: episode.title,
        readerEpisode: episode.order!,
      ));
    }
    final thumb = info['thumb'] as Map?;
    final updatedAt = parseFollowUpdateTime(info['updated_at'] as String?);
    return Res(FollowUpdateSnapshot(
      sourceKey: 'picacg',
      comicId: comicId,
      title: info['title'] as String,
      cover:
          thumb == null ? '' : '${thumb['fileServer']}/static/${thumb['path']}',
      chapters: chapters.isEmpty ? null : chapters,
      updatedAt: updatedAt,
      unavailableReason:
          chapters.isEmpty && updatedAt == null ? '来源未提供可核对的章节或更新时间' : null,
    ));
  }

  Future<Res<FollowUpdateSnapshot>> _loadCustom(
      String sourceKey, String comicId) async {
    final source = _findSource(sourceKey);
    if (source == null || source.loadComicInfo == null) {
      return const Res.error('来源不可用或不支持加载详情');
    }
    final result = await source.loadComicInfo!(comicId);
    if (result.error) return Res.fromErrorRes(result);
    final info = result.data;
    _checkIdentity(comicId, info.comicId);
    _checkIdentity(sourceKey, info.sourceKey);
    if (!info.chaptersComplete) {
      return const Res.error('来源未返回完整章节列表，请稍后重试');
    }
    final chapters = _chapters(info.chapters);
    final updatedAt = parseFollowUpdateTime(info.updatedAt);
    return Res(FollowUpdateSnapshot(
      sourceKey: sourceKey,
      comicId: comicId,
      title: info.title,
      cover: info.cover,
      chapters: chapters,
      updatedAt: updatedAt,
      unavailableReason:
          chapters == null && updatedAt == null ? '来源未提供可核对的章节或明确的更新时间' : null,
    ));
  }

  static void _checkIdentity(String expected, Object? actual) {
    if (expected != actual) {
      throw const FormatException('Comic detail identity mismatch');
    }
  }

  static List<FollowUpdateChapter>? _chapters(Map<String, String>? chapters) {
    if (chapters == null || chapters.isEmpty) return null;
    var episode = 0;
    return [
      for (final entry in chapters.entries)
        FollowUpdateChapter(
          id: entry.key,
          title: entry.value,
          readerEpisode: ++episode,
        ),
    ];
  }
}

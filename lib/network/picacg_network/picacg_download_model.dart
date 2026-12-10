import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/io_tools.dart';
import '../download.dart';
import 'methods.dart';

class DownloadedComic extends DownloadedItem {
  ComicItem comicItem;
  List<String> chapters;
  List<int> downloadedChapters;
  double? size;

  DownloadedComic(
      this.comicItem, this.chapters, this.size, this.downloadedChapters);

  @override
  Map<String, dynamic> toJson() => {
        "comicItem": comicItem.toJson(),
        "chapters": chapters,
        "size": size,
        "downloadedChapters": downloadedChapters
      };

  DownloadedComic.fromJson(Map<String, dynamic> json)
      : comicItem = ComicItem.fromJson(json["comicItem"]),
        chapters = List<String>.from(json["chapters"]),
        size = json["size"],
        downloadedChapters = [] {
    if (json["downloadedChapters"] == null) {
      //旧版本中的数据不包含这一项
      for (int i = 0; i < chapters.length; i++) {
        downloadedChapters.add(i);
      }
    } else {
      downloadedChapters = List<int>.from(json["downloadedChapters"]);
    }
  }

  @override
  DownloadType get type => DownloadType.picacg;

  @override
  List<int> get downloadedEps => downloadedChapters;

  @override
  List<String> get eps => chapters.getNoBlankList();

  @override
  String get name => comicItem.title;

  @override
  String get id => comicItem.id;

  @override
  String get subTitle => comicItem.author;

  @override
  double? get comicSize => size;

  @override
  set comicSize(double? value) => size = value;

  @override
  List<String> get tags => comicItem.tags;
}

/// Keeps downloaded positions tied to their known IDs, or to legacy labels
/// without inventing identities for existing files.
DownloadedComic refreshPicacgDownloadedChapters(
    DownloadedComic item, List<String> latestChapters,
    {List<String>? chapterIds}) {
  if (latestChapters.isEmpty) {
    throw StateError('漫画源没有返回章节信息');
  }
  // Blank titles are removed by `eps`, which would shift directory indexes.
  if (item.chapters.any((title) => title.trim().isEmpty) ||
      latestChapters.any((title) => title.trim().isEmpty)) {
    throw StateError('章节信息不完整，已保留旧下载章节');
  }

  final refreshedComic = ComicItem.fromJson(item.comicItem.toJson())
    ..eps = List<String>.of(latestChapters)
    ..chapterIds = chapterIds;
  final latestIds = refreshedComic.chapterIdsFor(latestChapters);
  if (chapterIds != null && latestIds == null) {
    throw StateError('章节身份不完整，已保留旧下载章节');
  }
  final storedIds = item.comicItem.chapterIdsFor(item.chapters);
  final seenIndexes = <int>{};
  for (final index in item.downloadedChapters) {
    if (index < 0 ||
        index >= item.chapters.length ||
        index >= latestChapters.length ||
        !seenIndexes.add(index) ||
        (storedIds != null
            ? latestIds == null || storedIds[index] != latestIds[index]
            : item.chapters[index] != latestChapters[index])) {
      throw StateError('章节顺序已变化，已保留旧下载章节');
    }
  }

  // A matching label is not proof that a legacy file belongs to a new ID.
  if (storedIds == null && item.downloadedChapters.isNotEmpty) {
    refreshedComic.chapterIds = null;
  }
  if (listEquals(item.chapters, latestChapters) &&
      listEquals(item.comicItem.chapterIds, refreshedComic.chapterIds)) {
    return item;
  }

  return DownloadedComic(
    refreshedComic,
    List<String>.of(latestChapters),
    item.size,
    List<int>.of(item.downloadedChapters),
  )
    ..time = item.time
    ..directory = item.directory;
}

///picacg的下载进程模型
class PicDownloadingItem extends DownloadingItem {
  PicDownloadingItem(this.comic, this._downloadEps, super.whenFinish,
      super.whenError, super.updateInfo, super.id,
      {super.type = DownloadType.picacg});

  ///漫画模型
  final ComicItem comic;

  ///章节名称
  var _eps = <String>[];

  ///要下载的章节序号
  final List<int> _downloadEps;

  ///获取各章节名称
  List<String> get eps => _eps;

  @override
  get cover => getImageUrl(comic.thumbUrl);

  @override
  String get title => comic.title;

  Future<DownloadedComic?> _previousDownload() async {
    final manager = DownloadManager();
    if (!manager.isExists(id)) return null;
    final previous = await manager.getComicOrNull(id);
    if (previous is! DownloadedComic || previous.id != id) {
      throw StateError('下载记录无效，已保留旧下载章节');
    }
    return previous;
  }

  @override
  Future<Map<int, List<String>>> getLinks() async {
    var res = <int, List<String>>{};
    final result = await network.getEpisodes(id);
    if (result.error) throw StateError(result.errorMessageWithoutNull);
    final episodes = result.data;
    final names = episodes.map((episode) => episode.title).toList();
    final ids = picacgChapterIds(episodes);
    final previousIds = comic.chapterIdsFor(comic.eps);
    final previousNames = comic.eps.isNotEmpty ? comic.eps : _eps;
    if (comic.chapterIds != null && previousIds == null) {
      throw StateError('章节身份不完整，请重新选择下载章节');
    }
    final selected = <int>{};
    for (final index in _downloadEps) {
      if (index < 0 ||
          index >= names.length ||
          !selected.add(index) ||
          (previousIds != null
              ? ids == null ||
                  index >= previousIds.length ||
                  previousIds[index] != ids[index]
              : previousNames.isNotEmpty &&
                  (index >= previousNames.length ||
                      previousNames[index] != names[index]))) {
        throw StateError('章节顺序已变化，请重新选择下载章节');
      }
    }
    if (selected.isEmpty || names.any((name) => name.trim().isEmpty)) {
      throw StateError('章节信息不完整，请重新选择下载章节');
    }
    final previous = await _previousDownload();
    if (previous != null) {
      refreshPicacgDownloadedChapters(previous, names, chapterIds: ids);
    }
    for (var i in _downloadEps) {
      final pages = ids == null
          ? await network.getComicContent(id, i + 1)
          : await network.getComicContentForChapter(id, ids[i], i + 1);
      if (pages.error) throw StateError(pages.errorMessageWithoutNull);
      res[i + 1] = pages.data;
    }
    _eps = names;
    comic.eps = List.unmodifiable(names);
    comic.chapterIds = ids;
    return res;
  }

  @override
  Stream<DownloadProgress> downloadImage(String link) {
    return ImageManager().getImage(getImageUrl(link));
  }

  @override
  Map<String, dynamic> toMap() => {
        "comic": comic.toJson(),
        "_eps": _eps,
        "_downloadEps": _downloadEps,
        ...super.toBaseMap()
      };

  PicDownloadingItem.fromMap(
      Map<String, dynamic> map,
      DownloadProgressCallback whenFinish,
      DownloadProgressCallback whenError,
      DownloadProgressCallbackAsync updateInfo,
      String id)
      : comic = ComicItem.fromJson(map["comic"]),
        _eps = List<String>.from(map["_eps"]),
        _downloadEps = List<int>.from(map["_downloadEps"]),
        super.fromMap(map, whenFinish, whenError, updateInfo);

  @override
  FutureOr<DownloadedItem> toDownloadedItem() async {
    final ids = comic.chapterIdsFor(eps);
    if (comic.id != id ||
        eps.isEmpty ||
        eps.any((name) => name.trim().isEmpty) ||
        comic.chapterIds != null && ids == null ||
        _downloadEps.isEmpty ||
        _downloadEps.toSet().length != _downloadEps.length ||
        _downloadEps.any((index) => index < 0 || index >= eps.length)) {
      throw StateError('下载章节信息无效，已保留旧下载记录');
    }
    final previous = await _previousDownload();
    final checked = previous == null
        ? null
        : refreshPicacgDownloadedChapters(previous, eps, chapterIds: ids);
    final savedComic = ComicItem.fromJson(comic.toJson())
      ..eps = List<String>.of(eps)
      ..chapterIds = checked == null ? ids : checked.comicItem.chapterIds;
    var downloaded =
        (_downloadEps + (previous?.downloadedEps ?? [])).toSet().toList();
    downloaded.sort();
    return DownloadedComic(
      savedComic,
      List<String>.of(eps),
      await getFolderSize(Directory(path)),
      downloaded,
    );
  }
}

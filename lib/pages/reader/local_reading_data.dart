part of pica_reader;

/// A reading session owns an immutable chapter/page snapshot across rescans.
class LocalFolderReadingData extends ReadingData {
  LocalFolderReadingData(this.book, this.root, this.index, this.images);
  final LocalLibraryBook book;
  final LocalLibraryRoot root;
  final LocalLibraryIndex index;
  final LocalLibraryImages images;

  @override
  String get title => book.title;
  @override
  String get id => book.id;
  @override
  String get downloadId => id;
  @override
  ComicType get type => ComicType.localFolder;
  @override
  String get sourceKey => 'local-folder';
  @override
  bool get hasEp => true;
  @override
  bool get downloaded => false;
  @override
  Map<String, String> get eps =>
      {for (final chapter in book.chapters) chapter.id: chapter.title};
  @override
  FavoriteType get favoriteType => FavoriteType.localFolder;

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async {
    if (root.needsReattach) return const Res.error('请先重新关联本地目录');
    final chapter = book.chapters.elementAtOrNull(ep - 1);
    if (chapter == null) return const Res.error('本地章节不存在，请重新扫描');
    return Res(chapter.pages.map((page) => page.id).toList());
  }

  @override
  Stream<DownloadProgress> loadImageNetwork(int ep, int page, String url) {
    final chapter = book.chapters.elementAtOrNull(ep - 1);
    final selected = chapter?.pages.elementAtOrNull(page);
    if (selected == null || selected.id != url) {
      return Stream.error(const FileSystemException('本地图片不存在，请重新扫描'));
    }
    return images.load(root, selected);
  }

  @override
  String buildImageKey(int ep, int page, String url) {
    final selected = book.chapters[ep - 1].pages[page];
    return LocalLibraryImages.key(root, selected);
  }

  ({int ep, int page})? resume() {
    final saved = index.position(book.id);
    if (saved == null) return (ep: 1, page: 1);
    for (final (ep, chapter) in book.chapters.indexed) {
      if (chapter.id != saved.chapter) continue;
      final page = chapter.pages.indexWhere((page) => page.id == saved.page);
      if (page >= 0) return (ep: ep + 1, page: page + 1);
    }
    return null;
  }
}

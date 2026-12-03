part of pica_reader;

SourceCommentsPage? createReaderChapterComments(ComicReadingPageLogic logic) {
  final data = logic.data;
  if (data is! CustomReadingData || logic.isDisposed) return null;
  final source = data.source;
  final order = logic.order;
  final chapterId = data.eps?.keys.elementAtOrNull(order - 1);
  if (source == null ||
      source.isBuiltIn ||
      source.chapterCommentsLoader == null ||
      !identical(ComicSource.find(source.key), source) ||
      chapterId == null ||
      chapterId.isEmpty) {
    return null;
  }
  final comicId = data.id;
  final generation = logic.preloadGeneration;
  return SourceCommentsPage.chapter(
    source: source,
    comicId: comicId,
    chapterId: chapterId,
    isCurrent: () =>
        !logic.isDisposed &&
        identical(StateController.findOrNull<ComicReadingPageLogic>(), logic) &&
        identical(logic.data, data) &&
        data.id == comicId &&
        logic.preloadGeneration == generation &&
        logic.order == order &&
        data.eps?.keys.elementAtOrNull(order - 1) == chapterId,
  );
}

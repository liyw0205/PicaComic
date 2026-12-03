enum LocalScanMode { book, collection }

class LocalDirectoryEntry {
  const LocalDirectoryEntry(this.reference, this.name,
      {required this.isDirectory});

  final String reference;
  final String name;
  final bool isDirectory;
}

abstract interface class LocalDirectoryAccess {
  Stream<LocalDirectoryEntry> list(String directory);
}

class LocalScanChapter {
  LocalScanChapter(
      this.reference, this.title, Iterable<LocalDirectoryEntry> pages)
      : pages = List.unmodifiable(pages);

  final String reference;
  final String title;
  final List<LocalDirectoryEntry> pages;
}

class LocalScanBook {
  LocalScanBook(this.reference, this.title, Iterable<LocalScanChapter> chapters)
      : chapters = List.unmodifiable(chapters);

  final String reference;
  final String title;
  final List<LocalScanChapter> chapters;

  int get pageCount =>
      chapters.fold(0, (count, chapter) => count + chapter.pages.length);

  LocalDirectoryEntry get cover {
    final direct = chapters.where((chapter) => chapter.reference == reference);
    for (final page in direct.expand((chapter) => chapter.pages)) {
      if (page.name.split('.').first.toLowerCase() == 'cover') return page;
    }
    return chapters.first.pages.first;
  }
}

class LocalScanCancelled implements Exception {
  const LocalScanCancelled();
}

class LocalScanLimit implements Exception {
  const LocalScanLimit(this.limit);
  final int limit;

  @override
  String toString() => 'Local directory scan exceeds $limit entries';
}

/// Scans references supplied by an access adapter; it never assumes URI paths.
class LocalLibraryScanner {
  LocalLibraryScanner(this.access, {this.maxEntries = 50000}) {
    if (maxEntries < 1) throw ArgumentError.value(maxEntries, 'maxEntries');
  }

  final LocalDirectoryAccess access;
  final int maxEntries;

  Future<List<LocalScanBook>> scan(LocalDirectoryEntry root,
      {required LocalScanMode mode, bool Function()? isCancelled}) async {
    if (!root.isDirectory) throw ArgumentError('Scan root must be a directory');
    var count = 0;
    void check() {
      if (isCancelled?.call() == true) throw const LocalScanCancelled();
    }

    Future<List<LocalDirectoryEntry>> children(
        LocalDirectoryEntry directory) async {
      check();
      final result = <LocalDirectoryEntry>[];
      final seen = <String>{};
      await for (final entry in access.list(directory.reference)) {
        check();
        if (++count > maxEntries) throw LocalScanLimit(maxEntries);
        if (entry.reference.isEmpty ||
            entry.reference == directory.reference ||
            entry.name.isEmpty ||
            entry.name == '.' ||
            entry.name == '..' ||
            entry.name.contains('/') ||
            entry.name.contains('\\') ||
            !seen.add(entry.reference)) {
          throw const FormatException('Invalid local directory entry');
        }
        if (!entry.name.startsWith('.')) result.add(entry);
      }
      check();
      result.sort((a, b) => compareLocalNames(a.name, b.name));
      return result;
    }

    List<LocalDirectoryEntry> images(List<LocalDirectoryEntry> entries) =>
        entries
            .where((entry) => !entry.isDirectory && _isImage(entry.name))
            .toList();

    Future<LocalScanBook?> book(
        LocalDirectoryEntry directory, List<LocalDirectoryEntry> entries,
        {required bool includeChapters}) async {
      final chapters = <LocalScanChapter>[];
      final direct = images(entries);
      if (direct.isNotEmpty) {
        chapters.add(LocalScanChapter(directory.reference, '正文', direct));
      }
      if (includeChapters) {
        for (final child in entries.where((entry) => entry.isDirectory)) {
          final pages = images(await children(child));
          if (pages.isNotEmpty) {
            chapters.add(LocalScanChapter(child.reference, child.name, pages));
          }
        }
      }
      check();
      return chapters.isEmpty
          ? null
          : LocalScanBook(directory.reference, directory.name, chapters);
    }

    final entries = await children(root);
    final result = <LocalScanBook>[];
    final main =
        await book(root, entries, includeChapters: mode == LocalScanMode.book);
    if (main != null) result.add(main);
    if (mode == LocalScanMode.collection) {
      for (final directory in entries.where((entry) => entry.isDirectory)) {
        final value = await book(directory, await children(directory),
            includeChapters: true);
        if (value != null) result.add(value);
      }
    }
    check();
    return List.unmodifiable(result);
  }
}

bool _isImage(String name) =>
    name.lastIndexOf('.') > 0 &&
    const {'jpg', 'jpeg', 'jpe', 'png', 'webp', 'gif', 'bmp'}
        .contains(name.split('.').last.toLowerCase());

/// Numeric runs compare by length and digits, including numbers larger than int.
int compareLocalNames(String a, String b) {
  final left = a.toLowerCase(), right = b.toLowerCase();
  var i = 0, j = 0;
  bool digit(int code) => code >= 48 && code <= 57;
  while (i < left.length && j < right.length) {
    if (digit(left.codeUnitAt(i)) && digit(right.codeUnitAt(j))) {
      final startI = i, startJ = j;
      while (i < left.length && digit(left.codeUnitAt(i))) {
        i++;
      }
      while (j < right.length && digit(right.codeUnitAt(j))) {
        j++;
      }
      var significantI = startI, significantJ = startJ;
      while (significantI < i - 1 && left.codeUnitAt(significantI) == 48) {
        significantI++;
      }
      while (significantJ < j - 1 && right.codeUnitAt(significantJ) == 48) {
        significantJ++;
      }
      final length = (i - significantI).compareTo(j - significantJ);
      if (length != 0) return length;
      final value = left
          .substring(significantI, i)
          .compareTo(right.substring(significantJ, j));
      if (value != 0) return value;
    } else {
      final value = left.codeUnitAt(i).compareTo(right.codeUnitAt(j));
      if (value != 0) return value;
      i++;
      j++;
    }
  }
  final length = (left.length - i).compareTo(right.length - j);
  return length != 0 ? length : a.compareTo(b);
}

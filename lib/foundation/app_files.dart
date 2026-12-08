import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as paths;

enum AppFileArea { data, cache, downloads }

enum AppFileKind { file, directory, link, unavailable, other }

enum AppFileOwner {
  settings,
  network,
  history,
  favorites,
  localLibrary,
  translations,
  translationTasks,
  comments,
  fonts,
  sources,
  logs,
  images,
  cache,
  downloads,
}

enum AppFilesFailure { unavailable, boundaryChanged }

class AppFilesException implements Exception {
  const AppFilesException(this.failure);
  final AppFilesFailure failure;

  @override
  String toString() => 'App files: ${failure.name}';
}

class AppFilesCancelled implements Exception {
  const AppFilesCancelled();
}

/// A trusted application provider supplies roots, never a discovered file URL.
class AppFileRoot {
  // A Directory URI's trailing slash can dereference a link during lstat.
  AppFileRoot(this.area, String rootPath) : path = paths.normalize(rootPath) {
    if (rootPath.isEmpty ||
        rootPath.contains('\u0000') ||
        !paths.isAbsolute(rootPath)) {
      throw ArgumentError('Expected an absolute application directory');
    }
  }

  final AppFileArea area;
  final String path;
}

class AppFileLocation {
  AppFileLocation(this.root, {Iterable<String> segments = const []})
      : segments = List<String>.unmodifiable(segments) {
    if (this.segments.length > maxDepth ||
        this.segments.any((name) => !_validName(name))) {
      throw ArgumentError('Invalid application directory components');
    }
    if (restricted) {
      throw const AppFilesException(AppFilesFailure.boundaryChanged);
    }
  }

  static const maxDepth = 32;
  final AppFileRoot root;
  final List<String> segments;

  String get path => segments.fold(root.path, _childPath);

  bool get restricted => _restricted(root.area, segments);

  AppFileLocation child(String name) =>
      AppFileLocation(root, segments: [...segments, name]);

  AppFileLocation? get parent => segments.isEmpty
      ? null
      : AppFileLocation(root, segments: segments.take(segments.length - 1));
}

class AppFileEntry {
  const AppFileEntry._({
    required this.name,
    required this.path,
    required this.kind,
    required this.owner,
    required this.canBrowse,
    this.sizeBytes,
    this.modified,
  });

  final String name;
  final String path;
  final AppFileKind kind;
  final AppFileOwner? owner;
  final bool canBrowse;
  final int? sizeBytes;
  final DateTime? modified;

  String get displayName => name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
}

class AppFilesPage {
  AppFilesPage({
    required Iterable<AppFileEntry> entries,
    required this.scannedEntries,
    required this.totalScannedEntries,
    required this.hasMore,
  }) : entries = List<AppFileEntry>.unmodifiable(entries);

  final List<AppFileEntry> entries;
  final int scannedEntries;
  final int totalScannedEntries;

  /// True can also mean a bounded search batch found no matching names.
  final bool hasMore;
}

/// One single-pass, non-recursive directory stream. It never opens file content.
class AppFilesSession {
  AppFilesSession(
    this.location, {
    String query = '',
    this.pageSize = 60,
    this.scanLimit = 512,
  }) : query = query.trim().toLowerCase() {
    if (pageSize < 1 || pageSize > 100 || scanLimit < 1 || scanLimit > 4096) {
      throw ArgumentError('Invalid application directory page budget');
    }
    if (utf8.encode(query).length > 512) {
      throw ArgumentError('Application directory query exceeds its limit');
    }
  }

  final AppFileLocation location;
  final String query;
  final int pageSize;
  final int scanLimit;
  StreamIterator<FileSystemEntity>? _iterator;
  String? _canonicalRoot;
  String? _directory;
  Future<void>? _closing;
  AppFilesException? _failure;
  bool _cancelled = false;
  bool _done = false;
  bool _reading = false;
  int _scanned = 0;

  bool get cancelled => _cancelled;

  void _checkCancelled() {
    if (_cancelled) throw const AppFilesCancelled();
  }

  Future<void> _checkBoundary() async {
    _checkCancelled();
    final rootType =
        await FileSystemEntity.type(location.root.path, followLinks: false);
    _checkCancelled();
    if (rootType != FileSystemEntityType.directory) {
      throw const AppFilesException(AppFilesFailure.unavailable);
    }
    final root = await Directory(location.root.path).resolveSymbolicLinks();
    _checkCancelled();
    if (_canonicalRoot != null && !_samePath(root, _canonicalRoot!)) {
      throw const AppFilesException(AppFilesFailure.boundaryChanged);
    }
    _canonicalRoot ??= root;
    var current = root;
    for (final name in location.segments) {
      current = _childPath(current, name);
      final type = await FileSystemEntity.type(current, followLinks: false);
      _checkCancelled();
      if (type != FileSystemEntityType.directory) {
        throw const AppFilesException(AppFilesFailure.boundaryChanged);
      }
      final resolved = await Directory(current).resolveSymbolicLinks();
      _checkCancelled();
      if (!_samePath(resolved, current)) {
        throw const AppFilesException(AppFilesFailure.boundaryChanged);
      }
    }
    _directory = current;
  }

  Future<AppFileEntry> _entry(String name) async {
    _checkCancelled();
    final path = _childPath(_directory!, name);
    final type = await FileSystemEntity.type(path, followLinks: false);
    _checkCancelled();
    var kind = _kind(type);
    FileStat? stat;
    if (type == FileSystemEntityType.file ||
        type == FileSystemEntityType.directory) {
      try {
        stat = await FileStat.stat(path);
        _checkCancelled();
        final currentType =
            await FileSystemEntity.type(path, followLinks: false);
        _checkCancelled();
        if (currentType != type || stat.type == FileSystemEntityType.notFound) {
          kind = _kind(currentType);
          stat = null;
        }
      } on FileSystemException {
        kind = AppFileKind.unavailable;
        stat = null;
      }
    }
    final parts = [...location.segments, name];
    final protected = _restricted(location.root.area, parts);
    return AppFileEntry._(
      name: name,
      path: path,
      kind: kind,
      owner: kind == AppFileKind.link || kind == AppFileKind.unavailable
          ? null
          : _owner(location.root.area, parts),
      canBrowse: kind == AppFileKind.directory &&
          !protected &&
          parts.length <= AppFileLocation.maxDepth,
      sizeBytes: kind == AppFileKind.file ? stat?.size : null,
      modified: stat?.modified,
    );
  }

  Future<AppFilesPage> nextPage() async {
    _checkCancelled();
    if (_reading) throw StateError('Directory page read already in progress');
    if (_failure != null) throw _failure!;
    _reading = true;
    final entries = <AppFileEntry>[];
    var scanned = 0;
    try {
      await _checkBoundary();
      _checkCancelled();
      if (!_done) {
        _iterator ??=
            StreamIterator(Directory(_directory!).list(followLinks: false));
        while (scanned < scanLimit && entries.length < pageSize) {
          _checkCancelled();
          final available = await _iterator!.moveNext();
          _checkCancelled();
          if (!available) {
            _done = true;
            await _close();
            break;
          }
          scanned++;
          _scanned++;
          final entity = _iterator!.current;
          if (!_samePath(entity.parent.path, _directory!)) {
            throw const AppFilesException(AppFilesFailure.boundaryChanged);
          }
          final name =
              entity.uri.pathSegments.where((part) => part.isNotEmpty).last;
          if (_validName(name) && name.toLowerCase().contains(query)) {
            entries.add(await _entry(name));
          }
          if (scanned % 32 == 0) {
            await Future<void>.delayed(Duration.zero);
            _checkCancelled();
          }
        }
        await _checkBoundary();
      }
      _checkCancelled();
      return AppFilesPage(
        entries: entries,
        scannedEntries: scanned,
        totalScannedEntries: _scanned,
        hasMore: !_done,
      );
    } on AppFilesCancelled {
      await _close();
      rethrow;
    } on AppFilesException catch (error) {
      _failure = error;
      await _close();
      rethrow;
    } on FileSystemException {
      _failure = const AppFilesException(AppFilesFailure.unavailable);
      await _close();
      throw _failure!;
    } finally {
      _reading = false;
    }
  }

  Future<void> cancel() {
    _cancelled = true;
    return _close();
  }

  Future<void> _close() => _closing ??= Future<void>.sync(() async {
        await _iterator?.cancel();
      });
}

enum AppFileUsageStop { complete, cancelled, entryLimit, timeLimit, excluded }

/// Logical file lengths, not allocated blocks or system free space.
class AppFileUsage {
  const AppFileUsage({
    required this.bytes,
    required this.files,
    required this.directories,
    required this.scanned,
    required this.excluded,
    required this.stop,
  });

  final int bytes, files, directories, scanned, excluded;
  final AppFileUsageStop stop;
}

/// Depth-first metadata scan; at most one stream per ancestor and one entry.
class AppFileUsageTask {
  AppFileUsageTask(this.location,
      {this.entryLimit = 20000,
      this.depthLimit = 32,
      this.timeLimit = const Duration(seconds: 30)}) {
    if (entryLimit < 1 ||
        entryLimit > 100000 ||
        depthLimit < 0 ||
        depthLimit > AppFileLocation.maxDepth ||
        timeLimit <= Duration.zero ||
        timeLimit > const Duration(minutes: 2)) {
      throw ArgumentError('Invalid application directory usage budget');
    }
  }

  final AppFileLocation location;
  final int entryLimit, depthLimit;
  final Duration timeLimit;
  final _frames = <AppFilesSession>[];
  bool _cancelled = false, _started = false;
  int _bytes = 0, _files = 0, _directories = 0, _scanned = 0, _excluded = 0;

  AppFileUsage _snapshot(AppFileUsageStop stop) => AppFileUsage(
      bytes: _bytes,
      files: _files,
      directories: _directories,
      scanned: _scanned,
      excluded: _excluded,
      stop: stop);

  Future<void> cancel() async {
    _cancelled = true;
    for (final frame in List<AppFilesSession>.of(_frames)) {
      await frame.cancel();
    }
  }

  Future<AppFileUsage> run({void Function(AppFileUsage)? onProgress}) async {
    if (_started) throw StateError('Directory usage task already started');
    _started = true;
    if (_cancelled) return _snapshot(AppFileUsageStop.cancelled);
    final clock = Stopwatch()..start();
    final guard = AppFilesSession(location, pageSize: 1, scanLimit: 1);
    _frames.add(guard);
    var stop = AppFileUsageStop.complete;
    try {
      await guard._checkBoundary();
      while (_frames.isNotEmpty) {
        if (_cancelled) throw const AppFilesCancelled();
        if (_scanned >= entryLimit) {
          stop = AppFileUsageStop.entryLimit;
          break;
        }
        if (clock.elapsed >= timeLimit) {
          stop = AppFileUsageStop.timeLimit;
          break;
        }
        final frame = _frames.last;
        final page = await frame.nextPage();
        if (_cancelled) throw const AppFilesCancelled();
        _scanned += page.scannedEntries;
        _excluded += page.scannedEntries - page.entries.length;
        for (final entry in page.entries) {
          if (entry.kind == AppFileKind.file && entry.sizeBytes != null) {
            _files++;
            _bytes += entry.sizeBytes!;
          } else if (entry.kind == AppFileKind.directory) {
            _directories++;
            if (entry.canBrowse &&
                frame.location.segments.length - location.segments.length <
                    depthLimit) {
              _frames.add(AppFilesSession(frame.location.child(entry.name),
                  pageSize: 1, scanLimit: 1));
            } else {
              _excluded++;
            }
          } else {
            _excluded++;
          }
        }
        if (!page.hasMore) {
          if (!identical(frame, guard)) await frame.cancel();
          _frames.remove(frame);
        }
        if (_scanned % 64 == 0) {
          await guard._checkBoundary();
          onProgress?.call(_snapshot(AppFileUsageStop.excluded));
          await Future<void>.delayed(Duration.zero);
        }
      }
      // Keep the initial canonical identity even between sibling streams.
      if (!_cancelled) await guard._checkBoundary();
      if (_cancelled) throw const AppFilesCancelled();
      if (stop == AppFileUsageStop.complete && _excluded > 0) {
        stop = AppFileUsageStop.excluded;
      }
    } on AppFilesCancelled {
      stop = AppFileUsageStop.cancelled;
    } on FileSystemException {
      throw const AppFilesException(AppFilesFailure.unavailable);
    } finally {
      for (final frame in List<AppFilesSession>.of(_frames)) {
        await frame.cancel();
      }
      _frames.clear();
      await guard.cancel();
      clock.stop();
    }
    return _snapshot(stop);
  }
}

String _childPath(String parent, String name) =>
    Directory(parent).uri.resolveUri(Uri(pathSegments: [name])).toFilePath();

bool _samePath(String a, String b) {
  String normalized(String path) =>
      Directory(path).absolute.uri.normalizePath().toString();
  final first = normalized(a);
  final second = normalized(b);
  return Platform.isWindows
      ? first.toLowerCase() == second.toLowerCase()
      : first == second;
}

bool _validName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains('\\') &&
    !name.contains('\u0000') &&
    utf8.encode(name).length <= 255;

bool _restricted(AppFileArea area, List<String> parts) =>
    area == AppFileArea.data &&
    parts.isNotEmpty &&
    const {'data-restore', 'local-library-pending'}
        .contains(parts.first.toLowerCase());

AppFileKind _kind(FileSystemEntityType type) => switch (type) {
      FileSystemEntityType.file => AppFileKind.file,
      FileSystemEntityType.directory => AppFileKind.directory,
      FileSystemEntityType.link => AppFileKind.link,
      FileSystemEntityType.notFound => AppFileKind.unavailable,
      _ => AppFileKind.other,
    };

AppFileOwner? _owner(AppFileArea area, List<String> parts) {
  if (area == AppFileArea.cache) return AppFileOwner.cache;
  if (area == AppFileArea.downloads) return AppFileOwner.downloads;
  final first = parts.first;
  bool database(String name) =>
      first == name || first.startsWith('$name-') || first.startsWith('$name.');
  if (database('history.db')) return AppFileOwner.history;
  if (database('local_favorite.db')) return AppFileOwner.favorites;
  if (database('local_library.db')) return AppFileOwner.localLibrary;
  if (database('page_translation.db')) return AppFileOwner.translations;
  if (database('chapter_translation.db')) return AppFileOwner.translationTasks;
  if (database('comment_snapshots.db')) return AppFileOwner.comments;
  if (database('cache.db')) return AppFileOwner.cache;
  if (first == 'settings' || first.startsWith('settings.')) {
    return AppFileOwner.settings;
  }
  if (first == 'rule.json') return AppFileOwner.network;
  if (first == 'log.txt' || first.startsWith('log.txt.')) {
    return AppFileOwner.logs;
  }
  return switch (first) {
    'fonts' => AppFileOwner.fonts,
    'translation_models' => AppFileOwner.translations,
    'images' || 'favoritesCover' => AppFileOwner.images,
    'comic_source'
        when parts.length == 1 ||
            (parts.length == 2 && parts.last.endsWith('.js')) =>
      AppFileOwner.sources,
    'download' => AppFileOwner.downloads,
    _ => null,
  };
}

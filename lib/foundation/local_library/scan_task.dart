import 'index.dart';
import 'location.dart';
import 'scan.dart';

/// Preview first; only an explicit commit may replace the persisted index.
class LocalLibraryScanTask {
  LocalLibraryScanTask({
    required this.index,
    required this.location,
    required this.access,
    required this.mode,
    this.closeAccess,
    this.reattachRootId,
  });

  final LocalLibraryIndex index;
  final LocalLibraryLocation location;
  final LocalDirectoryAccess access;
  final LocalScanMode mode;
  final Future<void> Function()? closeAccess;
  final String? reattachRootId;
  LocalLibraryScanScope? _scope;
  List<LocalScanBook>? _preview;
  bool _cancelled = false;
  bool _started = false;
  Future<void>? _closing;

  bool get cancelled => _cancelled;
  bool get current =>
      !_cancelled && (_scope == null || index.isCurrent(_scope!));

  Future<List<LocalScanBook>> scan() async {
    if (_started) throw StateError('Directory scan has already started');
    _started = true;
    late List<LocalScanBook> books;
    try {
      if (_cancelled) throw const LocalScanCancelled();
      _scope =
          await index.beginScan(location, mode, reattachRootId: reattachRootId);
      if (!current) throw const LocalScanCancelled();
      books = await LocalLibraryScanner(access)
          .scan(location.root, mode: mode, isCancelled: () => !current);
      if (!current) throw const LocalScanCancelled();
    } finally {
      await _close();
    }
    if (!current) throw const LocalScanCancelled();
    _preview = books;
    return books;
  }

  Future<bool> commit() {
    if (_scope == null || _preview == null) {
      throw StateError('Directory scan has not completed');
    }
    return index.applyScan(_scope!, _preview!, isCurrent: () => !_cancelled);
  }

  Future<void> cancel() {
    _cancelled = true;
    return _close();
  }

  Future<void> _close() => _closing ??= Future<void>.sync(() async {
        await closeAccess?.call();
      });
}

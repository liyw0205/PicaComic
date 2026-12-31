import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/ui_mode.dart';
import 'package:pica_comic/network/download.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/tools/translations.dart';

import 'components.dart';
import 'select_download_eps.dart';

Future<void> showChapterDownloadPanel(
    BuildContext context, ChapterDownloadPanel panel) async {
  if (UiMode.m1(context)) {
    await showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => FractionallySizedBox(
            heightFactor: MediaQuery.sizeOf(context).height < 400 ? 1 : 9 / 16,
            child: panel));
  } else {
    await Navigator.of(context).push<void>(
        SideBarRoute<void>(null, panel, width: 500, useSurfaceTintColor: true));
  }
}

class ChapterDownloadPanel extends StatefulWidget {
  const ChapterDownloadPanel({
    super.key,
    required this.chapters,
    required this.scope,
    required this.downloadId,
    required this.loadDownloaded,
    required this.enqueue,
    required this.isCurrent,
  });

  final List<String> chapters;
  final ChapterReadScope? scope;
  final String downloadId;
  final Future<List<int>> Function() loadDownloaded;
  final bool Function(List<int>) enqueue;
  final bool Function() isCurrent;

  @override
  State<ChapterDownloadPanel> createState() => _ChapterDownloadPanelState();
}

enum _DownloadSelectionFailure { changed, empty, queued }

class _ChapterDownloadPanelState extends State<ChapterDownloadPanel> {
  final _manager = DownloadManager();
  final _store = LocalFavoritesManager.cache;
  late final _chapters = List<String>.unmodifiable(widget.chapters);
  late final _scope = widget.scope;
  late final _downloadId = widget.downloadId;
  late final _path = _manager.path;
  bool Function()? _owner;
  List<int>? _downloaded, _read;
  ModalRoute<void>? _route;
  bool _loading = false, _saving = false, _started = false;
  String? _error;

  bool get _current =>
      mounted &&
      _route?.isActive != false &&
      widget.isCurrent() &&
      identical(DownloadManager.cache, _manager) &&
      _manager.path == _path &&
      widget.downloadId == _downloadId &&
      listEquals(_chapters, widget.chapters) &&
      (_scope == null ? widget.scope == null : _scope.matches(widget.scope)) &&
      (_owner == null ||
          (identical(LocalFavoritesManager.cache, _store) && _owner!()));

  bool get _queued =>
      _manager.downloading.any((item) => item.id == _downloadId);

  @override
  void initState() {
    super.initState();
    if (_store?.chapterReadStatesAvailable == true) {
      _owner = _store!.captureChapterReadOwner();
    }
    _store?.chapterReadStatesVersion.addListener(_readChanged);
    _manager.addListener(_downloadsChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
    if (!_started) {
      _started = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _store?.chapterReadStatesVersion.removeListener(_readChanged);
    _manager.removeListener(_downloadsChanged);
    super.dispose();
  }

  List<int>? _readIndexes() {
    if (_scope == null ||
        _scope.length != _chapters.length ||
        _owner == null ||
        !_owner!() ||
        !identical(LocalFavoritesManager.cache, _store)) {
      return null;
    }
    return [
      for (final entry in _store!.chapterReadOverrides(_scope).entries)
        if (entry.value) entry.key,
    ];
  }

  void _readChanged() {
    if (!mounted) return;
    try {
      setState(() => _read = _readIndexes());
    } catch (error, stack) {
      _report(error, stack);
      setState(() => _read = null);
    }
  }

  void _downloadsChanged() {
    if (mounted && !_loading && !_saving) unawaited(_load());
  }

  List<int> _validDownloaded(List<int> indexes) => [
        for (final index in indexes.toSet())
          if (index >= 0 && index < _chapters.length) index,
      ];

  Future<List<int>> _loadDownloaded() =>
      widget.loadDownloaded().timeout(const Duration(seconds: 10));

  void _report(Object error, StackTrace stack) {
    LogManager.addLog(LogLevel.error, 'Download',
        'Failed to prepare chapter selection: ${safeNetworkError(error)}\n$stack');
  }

  String _message(Object error) => switch (error) {
        _DownloadSelectionFailure.changed => '章节或存储状态已变化，请重新打开'.tl,
        _DownloadSelectionFailure.empty => '没有可下载的所选章节'.tl,
        _DownloadSelectionFailure.queued => '下载中'.tl,
        _ => '无法读取下载状态，请重试'.tl,
      };

  Future<void> _load() async {
    if (_loading || _saving) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await DataMaintenance.run(() async {
        if (!_current) throw _DownloadSelectionFailure.changed;
        final downloaded = await _loadDownloaded();
        if (!_current) throw _DownloadSelectionFailure.changed;
        setState(() {
          _downloaded = _validDownloaded(downloaded);
          _read = _readIndexes();
        });
      }, operationName: 'load-download-chapter-selection');
    } catch (error, stack) {
      _report(error, stack);
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit(List<int> indexes, {bool unread = false}) async {
    if (_saving || _loading) return;
    final selected = List<int>.of(indexes);
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // Recheck after the maintenance wait and after local I/O, then enqueue
      // synchronously. Only the read has a timeout; late work cannot enqueue.
      await DataMaintenance.run(() async {
        if (!_current) throw _DownloadSelectionFailure.changed;
        if (_queued) throw _DownloadSelectionFailure.queued;
        final downloaded = await _loadDownloaded();
        if (!_current) throw _DownloadSelectionFailure.changed;
        final read = _readIndexes();
        if (unread && read == null) throw _DownloadSelectionFailure.changed;
        final unavailable = _validDownloaded(downloaded).toSet();
        if (unread) unavailable.addAll(read!);
        final available = selected
            .toSet()
            .where((index) =>
                index >= 0 &&
                index < _chapters.length &&
                !unavailable.contains(index))
            .toList()
          ..sort();
        setState(() {
          _downloaded = _validDownloaded(downloaded);
          _read = read;
        });
        if (available.isEmpty) throw _DownloadSelectionFailure.empty;
        if (_queued || !widget.enqueue(List.of(available))) {
          throw _DownloadSelectionFailure.queued;
        }
      }, operationName: 'enqueue-selected-chapters');
    } catch (error, stack) {
      _report(error, stack);
      if (mounted) setState(() => _error = _message(error));
      return;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    if (route.isCurrent) {
      navigator.pop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
    showToast(message: '已加入下载队列'.tl);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_saving,
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            IconButton(
                tooltip: '重新读取'.tl,
                onPressed:
                    _loading || _saving ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh)),
            IconButton(
                tooltip: '关闭'.tl,
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close)),
          ]),
          SizedBox(
              height: 4,
              child:
                  _loading || _saving ? const LinearProgressIndicator() : null),
          if (_error != null)
            Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
          Expanded(
              child: _downloaded == null
                  ? const Center(child: CircularProgressIndicator())
                  : AbsorbPointer(
                      absorbing: _loading || _saving,
                      child: SelectDownloadChapter(
                          _chapters,
                          (indexes) => unawaited(_submit(indexes)),
                          _downloaded!,
                          readEps: _read,
                          finishUnreadSelect: (indexes) =>
                              unawaited(_submit(indexes, unread: true))))),
        ]),
      );
}

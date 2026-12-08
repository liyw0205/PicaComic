import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../comic_source/comic_source.dart';
import '../network/rule34video/models.dart';
import '../tools/atomic_file.dart';
import 'history.dart';

String? _builtinSourceKey(int type) => type == rule34videoKey.hashCode
    ? rule34videoKey
    : switch (type) {
        -1 => 'local-folder',
        0 => 'picacg',
        1 => 'ehentai',
        2 => 'jm',
        3 => 'hitomi',
        4 => 'htmanga',
        5 => 'nhentai',
        _ => null,
      };

class HistoryWidgetIdentity {
  HistoryWidgetIdentity({
    required this.type,
    required this.target,
    required this.sourceKey,
  }) {
    if (target.isEmpty ||
        utf8.encode(target).length > 2048 ||
        target.runes.any((value) => value < 32) ||
        (sourceKey != null &&
            (sourceKey!.isEmpty || utf8.encode(sourceKey!).length > 128))) {
      throw const FormatException('Invalid widget identity');
    }
    final builtin = _builtinSourceKey(type);
    if (builtin != null && sourceKey != builtin) {
      throw const FormatException('Widget source does not match history type');
    }
    if (sourceKey == rule34videoKey &&
        (type != rule34videoKey.hashCode ||
            r34HistoryVideoId(target) == null)) {
      throw const FormatException('Invalid widget video identity');
    }
  }

  factory HistoryWidgetIdentity.fromMap(Map<String, dynamic> map) {
    if (map['type'] is! int ||
        map['target'] is! String ||
        (map['sourceKey'] != null && map['sourceKey'] is! String)) {
      throw const FormatException('Invalid widget identity');
    }
    return HistoryWidgetIdentity(
      type: map['type'] as int,
      target: map['target'] as String,
      sourceKey: map['sourceKey'] as String?,
    );
  }

  final int type;
  final String target;
  final String? sourceKey;

  String? get videoId =>
      sourceKey == rule34videoKey ? r34HistoryVideoId(target) : null;

  String get key => jsonEncode([type, sourceKey, target]);

  Map<String, dynamic> toMap() =>
      {'type': type, 'target': target, 'sourceKey': sourceKey};

  @override
  bool operator ==(Object other) =>
      other is HistoryWidgetIdentity &&
      type == other.type &&
      target == other.target &&
      sourceKey == other.sourceKey;

  @override
  int get hashCode => Object.hash(type, target, sourceKey);
}

class HistoryWidgetEntry {
  HistoryWidgetEntry({
    required this.identity,
    required this.title,
    required this.sourceName,
    required this.lastReadAt,
    required this.episode,
    required this.page,
    this.thumbnail,
  }) {
    if (title.runes.length > 256 ||
        sourceName.runes.length > 64 ||
        episode < 0 ||
        page < 0 ||
        (thumbnail != null &&
            !RegExp(r'^[a-f0-9]{64}\.png$').hasMatch(thumbnail!))) {
      throw const FormatException('Invalid widget entry');
    }
  }

  factory HistoryWidgetEntry.fromHistory(History history) {
    final builtinKey = _builtinSourceKey(history.type.value);
    final matches = builtinKey == null
        ? ComicSource.sources
            .where((source) => source.intKey == history.type.value)
            .take(2)
            .toList()
        : const <ComicSource>[];
    final source = matches.length == 1 ? matches.single : null;
    return HistoryWidgetEntry(
      identity: HistoryWidgetIdentity(
        type: history.type.value,
        target: history.target,
        sourceKey: builtinKey ?? source?.key,
      ),
      title: String.fromCharCodes(history.title.runes.take(256)),
      sourceName: String.fromCharCodes(
          (builtinKey != null ? history.type.name : source?.name ?? 'Unknown')
              .runes
              .take(64)),
      lastReadAt: history.time,
      episode: history.ep < 0 ? 0 : history.ep,
      page: history.page < 0 ? 0 : history.page,
    );
  }

  factory HistoryWidgetEntry.fromMap(Map<String, dynamic> map) {
    if (map['identity'] is! Map<String, dynamic> ||
        map['title'] is! String ||
        map['sourceName'] is! String ||
        map['episode'] is! int ||
        map['page'] is! int ||
        (map['thumbnail'] != null && map['thumbnail'] is! String)) {
      throw const FormatException('Invalid widget entry');
    }
    return HistoryWidgetEntry(
      identity: HistoryWidgetIdentity.fromMap(
          map['identity'] as Map<String, dynamic>),
      title: map['title'] as String,
      sourceName: map['sourceName'] as String,
      lastReadAt: _decodeTime(map['lastReadAt']),
      episode: map['episode'] as int,
      page: map['page'] as int,
      thumbnail: map['thumbnail'] as String?,
    );
  }

  final HistoryWidgetIdentity identity;
  final String title;
  final String sourceName;
  final DateTime lastReadAt;
  final int episode;
  final int page;
  final String? thumbnail;

  Map<String, dynamic> toMap() => {
        'identity': identity.toMap(),
        'title': title,
        'sourceName': sourceName,
        'lastReadAt': lastReadAt.millisecondsSinceEpoch,
        'episode': episode,
        'page': page,
        'thumbnail': thumbnail,
      };
}

DateTime _decodeTime(Object? value) {
  if (value is! int || value < -8640000000000000 || value > 8640000000000000) {
    throw const FormatException('Invalid widget time');
  }
  return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
}

class HistoryWidgetSnapshot {
  HistoryWidgetSnapshot({
    required this.updatedAt,
    required Iterable<HistoryWidgetEntry> entries,
  }) : entries = List.unmodifiable(entries.take(maxEntries + 1)) {
    if (this.entries.length > maxEntries ||
        this.entries.map((entry) => entry.identity).toSet().length !=
            this.entries.length) {
      throw const FormatException('Invalid widget entry count or identity');
    }
  }

  static const maxEntries = 6;
  static const maxJsonBytes = 64 * 1024;
  final DateTime updatedAt;
  final List<HistoryWidgetEntry> entries;

  String encode() {
    final encoded = jsonEncode({
      'version': 1,
      'updatedAt': updatedAt.millisecondsSinceEpoch,
      'entries': entries.map((entry) => entry.toMap()).toList(),
    });
    if (utf8.encode(encoded).length > maxJsonBytes) {
      throw const FormatException('Widget snapshot exceeds size limit');
    }
    return encoded;
  }

  static HistoryWidgetSnapshot decode(String encoded) {
    if (utf8.encode(encoded).length > maxJsonBytes) {
      throw const FormatException('Widget snapshot exceeds size limit');
    }
    final map = jsonDecode(encoded);
    if (map is! Map<String, dynamic> ||
        map['version'] is! int ||
        map['version'] != 1 ||
        map['entries'] is! List ||
        (map['entries'] as List).length > maxEntries) {
      throw const FormatException('Invalid widget snapshot');
    }
    return HistoryWidgetSnapshot(
      updatedAt: _decodeTime(map['updatedAt']),
      entries: (map['entries'] as List).map((value) {
        if (value is! Map<String, dynamic>) {
          throw const FormatException('Invalid widget entry');
        }
        return HistoryWidgetEntry.fromMap(value);
      }),
    );
  }
}

HistoryWidgetSnapshot projectReadingHistoryWidget(
  HistoryManager history, {
  DateTime? now,
}) {
  if (!history.isOpen) throw StateError('History database is unavailable');
  return HistoryWidgetSnapshot(
    updatedAt: now ?? DateTime.now(),
    entries: history
        .getPage(limit: HistoryWidgetSnapshot.maxEntries, browsing: false)
        .map(HistoryWidgetEntry.fromHistory),
  );
}

class HistoryWidgetStore {
  HistoryWidgetStore(
    this.directory, {
    Future<void> Function(File, String)? writeText,
    Future<void> Function(bool wroteSnapshot)? afterRefresh,
  })  : _writeText = writeText ?? writeTextFileAtomically,
        _afterRefresh = afterRefresh;

  final Directory directory;
  final Future<void> Function(File, String) _writeText;
  final Future<void> Function(bool wroteSnapshot)? _afterRefresh;
  Completer<void>? _idle;
  _WidgetRefresh? _pending;
  int _generation = 0;
  bool _closed = false;
  File get _file => File('${directory.path}/snapshot.json');

  Future<bool> refresh(Future<HistoryWidgetSnapshot> Function() build) {
    if (_closed) return Future.error(StateError('Widget store is closed'));
    final request = _WidgetRefresh(++_generation, build);
    _pending?.result.complete(false);
    _pending = request;
    if (_idle == null) {
      final idle = _idle = Completer<void>();
      unawaited(_drain(idle));
    }
    return request.result.future;
  }

  Future<void> _drain(Completer<void> idle) async {
    try {
      while (_pending != null) {
        final request = _pending!;
        _pending = null;
        bool current() => !_closed && request.generation == _generation;
        var written = false;
        Object? failure;
        StackTrace? failureStack;
        try {
          final snapshot = await request.build();
          if (current()) {
            await _writeText(_file, snapshot.encode());
            written = true;
          }
        } catch (error, stack) {
          failure = error;
          failureStack = stack;
        }
        try {
          // Cleanup and native publication cannot overlap the next build.
          await _afterRefresh?.call(written);
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
        }
        if (failure != null) {
          request.result.completeError(failure, failureStack);
        } else {
          request.result.complete(written && current());
        }
      }
    } finally {
      _idle = null;
      idle.complete();
    }
  }

  void invalidate() {
    _generation++;
    _pending?.result.complete(false);
    _pending = null;
  }

  Future<void> close() {
    _closed = true;
    invalidate();
    return _idle?.future ?? Future.value();
  }

  Future<HistoryWidgetSnapshot?> read() async {
    final type = await FileSystemEntity.type(_file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw const FormatException('Invalid widget snapshot file');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk
        in _file.openRead(0, HistoryWidgetSnapshot.maxJsonBytes + 1)) {
      if (bytes.length + chunk.length > HistoryWidgetSnapshot.maxJsonBytes) {
        throw const FormatException('Widget snapshot exceeds size limit');
      }
      bytes.add(chunk);
    }
    return HistoryWidgetSnapshot.decode(utf8.decode(bytes.takeBytes()));
  }
}

class _WidgetRefresh {
  _WidgetRefresh(this.generation, this.build);
  final int generation;
  final Future<HistoryWidgetSnapshot> Function() build;
  final result = Completer<bool>();
}

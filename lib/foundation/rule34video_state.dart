import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/tools/atomic_file.dart';

class R34WatchState {
  const R34WatchState({
    required this.id,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.quality = '',
    this.speed = 1,
  });

  final String id;
  final Duration position;
  final Duration duration;
  final String quality;
  final double speed;

  /// A finished video must restart, rather than immediately completing again
  /// and advancing a series. Partially watched videos resume without a prompt.
  Duration get resumePosition =>
      duration > Duration.zero && position >= duration
          ? Duration.zero
          : position;

  static const speeds = VideoPlayerPreferences.speeds;

  Map<String, dynamic> toJson() => {
        'id': id,
        'position': position.inMilliseconds,
        'duration': duration.inMilliseconds,
        'quality': quality,
        'speed': speed,
      };

  factory R34WatchState.fromJson(Object? value,
      {bool Function(String) validateId = isR34VideoId}) {
    if (value is! Map ||
        value['id'] is! String ||
        (value['id'] as String).length > 512 ||
        !validateId(value['id'] as String) ||
        value['position'] is! int ||
        value['duration'] is! int ||
        value['quality'] is! String ||
        (value['quality'] as String).length > 32 ||
        !speeds.contains(value['speed'])) {
      throw const FormatException('Invalid video watch state');
    }
    final position = value['position'] as int;
    final duration = value['duration'] as int;
    if (position < 0 || duration < 0 || position > duration) {
      throw const FormatException('Invalid video watch position');
    }
    return R34WatchState(
        id: value['id'] as String,
        position: Duration(milliseconds: position),
        duration: Duration(milliseconds: duration),
        quality: value['quality'] as String,
        speed: (value['speed'] as num).toDouble());
  }
}

/// Small, atomic playback preferences independent of enabled source instances.
/// The original history database remains the owner of browsing/watched entries.
class R34WatchStore {
  R34WatchStore(this.path,
      {this.limit = 500,
      this.validateId = isR34VideoId,
      String Function(String)? identity})
      : _identity = identity ?? _r34Identity {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
  }

  final String path;
  final int limit;
  final bool Function(String) validateId;
  final String Function(String) _identity;
  static String _r34Identity(String id) => id.split('/').first;
  final _entries = <String, R34WatchState>{};
  final _owners = <String, Object>{};
  Future<void>? _loading;
  Future<void> _tail = Future<void>.value();
  static R34WatchStore? _instance;

  static R34WatchStore get instance {
    final path = '${App.dataPath}/rule34video_playback.json';
    if (_instance?.path != path) _instance = R34WatchStore(path);
    return _instance!;
  }

  String _number(String id) {
    if (id.length > 512 || !validateId(id)) {
      throw const FormatException('Invalid video ID');
    }
    return _identity(id);
  }

  Future<void> _load() => _loading ??= _read().catchError((Object error) {
        _loading = null;
        throw error;
      });

  Future<void> _read() async {
    final file = File(path);
    if (!await file.exists()) return;
    try {
      if (await file.length() > 1024 * 1024) {
        throw const FormatException('Video watch state exceeds size limit');
      }
      final json = jsonDecode(await file.readAsString());
      if (json is! Map || json['version'] != 1 || json['items'] is! List) {
        throw const FormatException('Invalid video watch state file');
      }
      for (final item
          in (json['items'] as List).take(limit).toList().reversed) {
        final entry = R34WatchState.fromJson(item, validateId: validateId);
        _entries[_number(entry.id)] = entry;
      }
    } on FormatException {
      await file
          .rename('$path.corrupt.${DateTime.now().microsecondsSinceEpoch}');
      _entries.clear();
    }
  }

  Future<R34WatchState?> read(String id) async {
    final key = _number(id);
    await _load();
    await _tail;
    return _entries[key];
  }

  Object claim(String id) {
    final owner = Object();
    _owners[_number(id)] = owner;
    return owner;
  }

  bool owns(String id, Object owner) => identical(_owners[_number(id)], owner);

  void release(String id, Object owner) {
    if (owns(id, owner)) _owners.remove(_number(id));
  }

  Future<void> save(R34WatchState state, Object owner) async {
    R34WatchState.fromJson(state.toJson(), validateId: validateId);
    await _load();
    final operation = _tail.then((_) async {
      if (!owns(state.id, owner)) return;
      final entries = Map<String, R34WatchState>.of(_entries);
      final key = _number(state.id);
      entries.remove(key);
      entries[key] = state;
      while (entries.length > limit) {
        entries.remove(entries.keys.first);
      }
      await writeTextFileAtomically(
          File(path),
          jsonEncode({
            'version': 1,
            'items': entries.values
                .toList()
                .reversed
                .map((e) => e.toJson())
                .toList(),
          }));
      _entries
        ..clear()
        ..addAll(entries);
    });
    _tail = operation.then<void>((_) {}, onError: (_, __) {});
    await operation;
  }
}

import 'dart:async';

import 'package:pica_comic/foundation/log.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Only explicit choices are stored here, not automatic fallbacks or gestures.
class VideoPlayerPreferences {
  VideoPlayerPreferences._(this._store);
  static const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  final SharedPreferences? _store;
  static Future<VideoPlayerPreferences> load() async {
    try {
      return VideoPlayerPreferences._(await SharedPreferences.getInstance());
    } catch (error) {
      Log.warning(
          'Video', 'Player preferences unavailable: ${error.runtimeType}');
      return VideoPlayerPreferences._(null);
    }
  }

  double? get speed {
    final raw = _store?.get('videoPlayer.speed');
    return raw is num && speeds.contains(raw) ? raw.toDouble() : null;
  }

  String? qualityFor(String source) {
    final raw = _store?.get('videoPlayer.quality.$source');
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  late bool muted = _store?.get('videoPlayer.muted') == true;
  late double audibleVolume = switch (_store?.get('videoPlayer.volume')) {
    num v when v > 0 && v <= 1 => v.toDouble(),
    _ => 1.0,
  };
  double get volume => muted ? 0 : audibleVolume;

  void saveSpeed(double value) =>
      _save(_store?.setDouble('videoPlayer.speed', value));
  void saveQuality(String source, String label) =>
      _save(_store?.setString('videoPlayer.quality.$source', label));

  void saveVolume(double value) {
    if (value > 0 && value != audibleVolume) {
      audibleVolume = value;
      _save(_store?.setDouble('videoPlayer.volume', value));
    }
    if (muted != (value == 0)) {
      muted = value == 0;
      _save(_store?.setBool('videoPlayer.muted', muted));
    }
  }

  void _save(Future<bool>? write) {
    unawaited(write?.catchError((Object error) {
      Log.warning(
          'Video', 'Player preference write failed: ${error.runtimeType}');
      return false;
    }));
  }
}

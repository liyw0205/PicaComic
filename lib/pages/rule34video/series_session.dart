import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'playback.dart';
import 'viewing_session.dart';

typedef VideoEpisodePlaybackBuilder = R34Playback Function(
    PlayableVideo video, R34WatchState? saved);

/// Keeps one player route open while switching real, source-ordered episodes.
/// Each episode retains its own watch-state owner and native player lifetime.
class R34SeriesSession extends ChangeNotifier {
  R34SeriesSession({
    required this.video,
    required this.playback,
    required this.episodes,
    required this.network,
    required this.store,
    required this.history,
    required this.buildPlayback,
    this.canAutoplay,
  }) : _viewing = R34ViewingSession(video, store, history);

  PlayableVideo video;
  R34Playback playback;
  final List<VideoEpisode> episodes;
  final VideoPlaybackSource network;
  final R34WatchStore store;
  final HistoryManager history;
  final VideoEpisodePlaybackBuilder buildPlayback;
  final bool Function()? canAutoplay;
  R34ViewingSession _viewing;
  CancelToken? _request;
  bool _switching = false;
  bool _closed = false;
  Future<void>? _closing;
  Future<void>? _pending;

  void observe(R34Playback engine) => _viewing.observe(engine);

  Future<void> saveForSwitch() async {
    await playback.setPlaying(false);
    _viewing.observe(playback);
    await _viewing.flush(finalSave: true);
  }

  Future<void> select(VideoEpisode episode) {
    if (_closed || _switching || episode.id == video.id) {
      return Future<void>.value();
    }
    if (!episodes.any((item) => item.id == episode.id) ||
        !network.acceptsVideoId(episode.id)) {
      return Future<void>.error(ArgumentError('Invalid series episode'));
    }
    _switching = true;
    return _pending = _select(episode).whenComplete(() {
      _switching = false;
      _pending = null;
    });
  }

  Future<void> _select(VideoEpisode episode) async {
    final previous = playback;
    final resumeOnFailure = previous.wantsPlaying;
    final token = _request = CancelToken();
    R34Playback? replacement;
    var retiringViewing = false;
    try {
      await previous.setPlaying(false);
      _viewing.observe(previous);
      await _viewing.flush(finalSave: true);
      if (_closed) return;
      final result = await network
          .getVideo(episode.id, cancelToken: token)
          .timeout(previous.timeout, onTimeout: () {
        token.cancel();
        throw TimeoutException('Series episode request timed out');
      });
      if (_closed || token.isCancelled) return;
      if (result.error ||
          !network.isAvailable ||
          result.data.sourceKey != video.sourceKey ||
          network.playbackIdentity(result.data.id) !=
              network.playbackIdentity(episode.id)) {
        throw StateError('Series episode unavailable');
      }
      final saved = await store.read(result.data.id);
      if (_closed || token.isCancelled) return;
      replacement = buildPlayback(result.data, saved);
      if (replacement.id != result.data.id) {
        throw StateError('Series playback identity mismatch');
      }
      retiringViewing = true;
      await _viewing.close();
      if (_closed) return;
      video = result.data;
      playback = replacement;
      replacement = null;
      _viewing = R34ViewingSession(video, store, history);
      await previous.close();
      previous.dispose();
      if (!_closed) notifyListeners();
    } catch (_) {
      if (!_closed && identical(playback, previous)) {
        if (retiringViewing) {
          // close releases its watch owner even if the final write fails.
          // Reclaim the old episode before allowing playback to continue.
          _viewing = R34ViewingSession(video, store, history);
          _viewing.observe(previous);
        }
        if (resumeOnFailure && (canAutoplay?.call() ?? true)) {
          await previous.setPlaying(true);
        }
      }
      rethrow;
    } finally {
      replacement?.dispose();
      if (identical(_request, token)) _request = null;
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _request?.cancel();
    try {
      await _pending;
    } catch (_) {
      // The switch caller receives the error; teardown still saves/releases.
    }
    _viewing.observe(playback);
    try {
      await _viewing.close();
    } finally {
      await playback.close();
      playback.dispose();
    }
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}

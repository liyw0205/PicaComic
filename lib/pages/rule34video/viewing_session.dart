import 'dart:async';

import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/rule34video_state.dart';
import 'package:pica_comic/network/video/playback_source.dart';

import 'playback.dart';

class R34ViewingSession {
  R34ViewingSession(this.video, this.store, this.history,
      {this.interval = const Duration(seconds: 5)})
      : _owner = store.claim(video.id);

  final PlayableVideo video;
  final R34WatchStore store;
  final HistoryManager history;
  final Duration interval;
  final Object _owner;
  R34WatchState? _pending;
  Timer? _timer;
  Future<void> _tail = Future<void>.value();
  bool _played = false;
  bool _recorded = false;
  bool _closed = false;
  bool _wasPlaying = false;

  void observe(R34Playback playback) {
    if (_closed || playback.id != video.id || !store.owns(video.id, _owner)) {
      return;
    }
    final firstPlayback = !_played && playback.hasPlayed;
    _played |= playback.hasPlayed;
    if (!playback.loading && playback.value.isInitialized) {
      _pending = R34WatchState(
          id: video.id,
          position: playback.value.position,
          duration: playback.value.duration,
          quality: playback.quality,
          speed: playback.speed);
    }
    final stopped = _wasPlaying && !playback.value.isPlaying;
    _wasPlaying = playback.value.isPlaying;
    if (stopped || firstPlayback) {
      _timer?.cancel();
      _timer = null;
      _flushDetached();
    } else {
      _timer ??= Timer(interval, () {
        _timer = null;
        _flushDetached();
      });
    }
  }

  void _flushDetached() => unawaited(flush().catchError((Object error) {
        Log.warning('Video', 'Watch state save failed: ${error.runtimeType}');
      }));

  Future<void> flush({bool finalSave = false}) {
    final snapshot = _pending;
    final played = _played;
    final operation = _tail.then((_) async {
      if (!store.owns(video.id, _owner)) return;
      if (played && (!_recorded || finalSave) && store.owns(video.id, _owner)) {
        await history
            .addHistory(History.fromModel(model: video, ep: 0, page: 0));
        _recorded = true;
      }
      if (snapshot != null) await store.save(snapshot, _owner);
    });
    _tail = operation.then<void>((_) {}, onError: (_, __) {});
    return operation;
  }

  Future<void> close() async {
    if (_closed) return _tail;
    _closed = true;
    _timer?.cancel();
    _timer = null;
    try {
      await flush(finalSave: true);
    } finally {
      store.release(video.id, _owner);
    }
  }
}

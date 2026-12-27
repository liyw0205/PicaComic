import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/rule34video/download.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/network/rule34video/stream_relay.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as vp;

typedef R34RelayFactory = Future<R34StreamRelay> Function(Uri);

/// Owns the official native engine without its controller's failed-create
/// disposal wait. Every late native ID is still released by its own handle.
class R34Playback extends ValueNotifier<VideoPlayerValue> {
  R34Playback({
    required this.id,
    this.localFile,
    this.localQuality = '',
    this.allowNetwork = true,
    String initialQuality = '',
    Duration initialPosition = Duration.zero,
    double initialSpeed = 1,
    VideoPlaybackSource? network,
    PlayableVideo? initialVideo,
    vp.VideoPlayerPlatform? platform,
    R34RelayFactory? relayFactory,
    this.directStream = false,
    this.streamHeaders = const {},
    this.timeout = const Duration(seconds: 30),
  })  : _quality = initialQuality,
        _speed = speeds.contains(initialSpeed) ? initialSpeed : 1,
        _network = network ?? Rule34VideoNetwork(),
        _initialVideo = initialVideo,
        _platform = platform ?? vp.VideoPlayerPlatform.instance,
        _relayFactory = relayFactory,
        super(VideoPlayerValue(
            duration: Duration.zero,
            position:
                initialPosition.isNegative ? Duration.zero : initialPosition)) {
    if (!_network.acceptsVideoId(id) || timeout <= Duration.zero) {
      throw ArgumentError('Invalid playback identity or timeout');
    }
    _network.availabilityChanges?.addListener(_sourceChanged);
  }

  static const speeds = VideoPlayerPreferences.speeds;
  static final _initializedPlatforms = Expando<Future<void>>();
  final String id;
  final String? localFile;
  final String localQuality;
  final bool allowNetwork;
  final Duration timeout;

  /// Play the stream URL as-is instead of relaying a single file through the
  /// local proxy. HLS playlists request relative segment URLs, which a
  /// single-file relay cannot serve.
  final bool directStream;

  /// Headers sent by the native player when [directStream] is enabled.
  final Map<String, String> streamHeaders;

  final VideoPlaybackSource _network;
  PlayableVideo? _initialVideo;
  final vp.VideoPlayerPlatform _platform;
  final R34RelayFactory? _relayFactory;
  PlayableVideo? video;
  CloudflareException? challenge;
  bool loading = false;
  bool isLocal = false;
  bool hasPlayed = false;
  String _quality;
  double _speed;
  double _volume = 1;
  bool _wantsPlaying = true;
  bool _closed = false;
  bool _notifierDisposed = false;
  int _generation = 0;
  CancelToken? _requests;
  _PlayerHandle? _handle;
  Future<void>? _closing;

  String get quality => _quality;
  double get speed => _speed;
  double get volume => _volume;
  bool get wantsPlaying => _wantsPlaying;
  bool get canLoadRemoteImages =>
      !isLocal && allowNetwork && _network.isAvailable;

  bool _current(int run) => !_closed && run == _generation;

  void _sourceChanged() {
    if (_closed || isLocal || _network.isAvailable) return;
    ++_generation;
    _requests?.cancel();
    loading = false;
    value = value.copyWith(
        isPlaying: false,
        isBuffering: false,
        errorDescription: Rule34VideoNetwork.unavailableMessage);
    unawaited(_handle?.close() ?? Future<void>.value());
  }

  Future<void> _ensurePlatform() {
    return _initializedPlatforms[_platform] ??=
        _platform.init().catchError((Object error, StackTrace stack) {
      _initializedPlatforms[_platform] = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  void restorePreferences(VideoPlayerPreferences preferences, String source) {
    _speed = preferences.speed ?? _speed;
    _quality = preferences.qualityFor(source) ?? _quality;
    _volume = preferences.volume;
  }

  Future<void> load({String? quality, bool? autoplay}) async {
    if (_closed) return;
    final run = ++_generation;
    if (quality != null) _quality = quality;
    if (autoplay != null) _wantsPlaying = autoplay;
    final position = value.position;
    _requests?.cancel();
    final requests = CancelToken();
    _requests = requests;
    challenge = null;
    final old = _handle;
    _handle = null;
    loading = true;
    value = value.copyWith(
        isInitialized: false,
        isPlaying: false,
        isCompleted: false,
        isBuffering: false,
        errorDescription: null);
    _PlayerHandle? handle;
    R34StreamRelay? relay;
    try {
      await old?.close();
      if (!_current(run)) return;
      await _ensurePlatform().timeout(timeout);
      if (!_current(run)) return;
      final file = localFile == null ? null : File(localFile!);
      final local = file != null &&
          await file.exists().timeout(timeout) &&
          await file.length().timeout(timeout) > 0;
      if (!_current(run)) return;
      final vp.DataSource dataSource;
      if (local) {
        isLocal = true;
        _quality = localQuality;
        dataSource = vp.DataSource(
            sourceType: vp.DataSourceType.file,
            uri: Uri.file(file.absolute.path).toString());
      } else {
        isLocal = false;
        if (!allowNetwork) throw StateError('Local video unavailable');
        if (!_network.isAvailable) {
          throw StateError(Rule34VideoNetwork.unavailableMessage);
        }
        final initial = _initialVideo;
        _initialVideo = null;
        final fresh = initial != null && quality == null
            ? Res<PlayableVideo>(initial)
            : await _network
                .getVideo(id, cancelToken: requests)
                .timeout(timeout);
        if (!_current(run)) return;
        if (fresh.error) {
          final verification =
              CloudflareException.fromString(fresh.errorMessage ?? '');
          final uri = Uri.tryParse(verification?.url ?? '');
          if (uri?.hasAuthority == true &&
              uri!.userInfo.isEmpty &&
              uri.origin == Uri.parse(_network.referer).origin) {
            challenge = verification;
          }
          throw StateError('Video unavailable');
        }
        if (_network.playbackIdentity(fresh.data.id) !=
            _network.playbackIdentity(id)) {
          throw StateError('Video unavailable');
        }
        video = fresh.data;
        final source = pickR34Source(video!.sources,
            _quality.isEmpty ? defaultR34Quality(video!.sources) : _quality);
        if (source == null) throw const FormatException('Missing stream');
        _quality = source.label;
        final target = Uri.parse(source.url);
        if (directStream) {
          if (!{'http', 'https'}.contains(target.scheme) ||
              target.host.isEmpty ||
              target.userInfo.isNotEmpty) {
            throw const FormatException('Invalid stream URL');
          }
          dataSource = vp.DataSource(
              sourceType: vp.DataSourceType.network,
              uri: target.toString(),
              httpHeaders: streamHeaders);
        } else {
          // Keep ownership of a relay even if opening it completes after
          // timeout.
          relay = await (_relayFactory?.call(target) ??
                  R34StreamRelay.start(target,
                      referer: _network.referer,
                      // Mobile's process-wide temp directory is not guaranteed
                      // writable. Keep media under the app's OS-managed cache.
                      cacheParentDirectory:
                          App.isMobile ? Directory(App.cachePath) : null))
              .then((opened) async {
            if (!_current(run) || requests.isCancelled) await opened.close();
            return opened;
          }).timeout(timeout);
          if (!_current(run)) return;
          if (!_network.isAvailable) {
            throw StateError(Rule34VideoNetwork.unavailableMessage);
          }
          dataSource = vp.DataSource(
              sourceType: vp.DataSourceType.network, uri: relay.uri.toString());
        }
      }
      handle = _PlayerHandle(_platform, relay, timeout);
      relay = null;
      _handle = handle;
      handle.onEvent = (event) => _event(run, event);
      handle.onError = (error) => _fail(run, error);
      await handle.open(dataSource, _volume).timeout(timeout);
      if (!_current(run)) return;
      loading = false;
      if (value.hasError) throw StateError('Video initialization failed');
      final resume = position >= value.duration ? Duration.zero : position;
      await seekTo(resume);
      await setSpeed(_speed);
      await setVolume(_volume);
      await setPlaying(_wantsPlaying);
      if (!_current(run)) return;
      handle.startPolling(() => value.isPlaying, (position) {
        if (!_current(run) ||
            !value.isInitialized ||
            value.hasError ||
            !value.isPlaying ||
            value.isCompleted) {
          return;
        }
        if (position > resume && value.isPlaying) hasPlayed = true;
        value = value.copyWith(position: _clamp(position));
      });
    } catch (error) {
      requests.cancel();
      await handle?.close();
      await relay?.close();
      if (_current(run)) {
        _handle = null;
        _fail(run, error);
      }
    } finally {
      if (!_current(run)) {
        await handle?.close();
        await relay?.close();
      }
      if (identical(_requests, requests)) _requests = null;
    }
  }

  Duration _clamp(Duration position) => position < Duration.zero
      ? Duration.zero
      : position > value.duration
          ? value.duration
          : position;

  void _event(int run, vp.VideoEvent event) {
    if (!_current(run) || value.hasError) return;
    switch (event.eventType) {
      case vp.VideoEventType.initialized:
        if (event.duration == null || event.duration! <= Duration.zero) {
          _fail(run, StateError('Invalid video duration'));
          return;
        }
        value = value.copyWith(
            isInitialized: true,
            duration: event.duration ?? Duration.zero,
            size: event.size ?? Size.zero,
            rotationCorrection: event.rotationCorrection ?? 0);
      case vp.VideoEventType.completed:
        _wantsPlaying = false;
        value = value.copyWith(
            isPlaying: false,
            isCompleted: true,
            isBuffering: false,
            position: value.duration);
      case vp.VideoEventType.bufferingUpdate:
        value = value.copyWith(buffered: event.buffered ?? const []);
      case vp.VideoEventType.bufferingStart:
        value = value.copyWith(isBuffering: true);
      case vp.VideoEventType.bufferingEnd:
        value = value.copyWith(isBuffering: false);
      case vp.VideoEventType.isPlayingStateUpdate:
        value = value.copyWith(isPlaying: event.isPlaying ?? false);
      case vp.VideoEventType.unknown:
        break;
    }
  }

  void _fail(int run, Object error) {
    if (!_current(run) || value.hasError) return;
    Log.warning('Video', 'Playback failed: ${error.runtimeType}');
    loading = false;
    value = value.copyWith(
        isPlaying: false,
        isBuffering: false,
        errorDescription: 'Playback failed');
    unawaited(_handle?.close() ?? Future<void>.value());
  }

  Future<void> setPlaying(bool playing) async {
    _wantsPlaying = playing;
    final handle = _handle;
    final run = _generation;
    if (_closed ||
        loading ||
        !value.isInitialized ||
        value.hasError ||
        handle == null) {
      return;
    }
    await handle.command((id) async {
      if (playing && value.isCompleted) {
        await _platform.seekTo(id, Duration.zero);
      }
      if (!_current(run) || handle.closed || value.hasError) return;
      await (playing ? _platform.play(id) : _platform.pause(id));
      if (_current(run) && !handle.closed && !value.hasError) {
        value = value.copyWith(
            isPlaying: playing,
            isCompleted: playing ? false : value.isCompleted,
            position:
                playing && value.isCompleted ? Duration.zero : value.position);
      }
    });
  }

  Future<void> seekTo(Duration position) async {
    final run = _generation;
    final handle = _handle;
    if (_closed ||
        loading ||
        !value.isInitialized ||
        value.hasError ||
        handle == null) {
      return;
    }
    final target = _clamp(position);
    await handle.command((id) async {
      await _platform.seekTo(id, target);
      if (_current(run) && !handle.closed && !value.hasError) {
        value = value.copyWith(position: target, isCompleted: false);
      }
    });
  }

  Future<void> setSpeed(double speed, {bool temporary = false}) async {
    if (!speeds.contains(speed)) throw ArgumentError.value(speed, 'speed');
    if (!temporary) _speed = speed;
    final run = _generation;
    final handle = _handle;
    if (_closed ||
        loading ||
        !value.isInitialized ||
        value.hasError ||
        handle == null) {
      return;
    }
    await handle.command((id) async {
      await _platform.setPlaybackSpeed(id, speed);
      if (_current(run) && !handle.closed && !value.hasError) {
        value = value.copyWith(playbackSpeed: speed);
      }
    });
  }

  Future<void> setVolume(double volume) async {
    if (!volume.isFinite) throw ArgumentError.value(volume, 'volume');
    _volume = volume.clamp(0, 1).toDouble();
    final run = _generation;
    final handle = _handle;
    if (_closed ||
        loading ||
        !value.isInitialized ||
        value.hasError ||
        handle == null) {
      return;
    }
    await handle.command((id) async {
      await _platform.setVolume(id, _volume);
      if (_current(run) && !handle.closed && !value.hasError) {
        value = value.copyWith(volume: _volume);
      }
    });
  }

  Widget buildVideo() {
    final id = _handle?.playerId;
    if (_closed || !value.isInitialized || id == null) return const SizedBox();
    final view =
        _platform.buildViewWithOptions(vp.VideoViewOptions(playerId: id));
    return value.rotationCorrection == 0
        ? view
        : RotatedBox(quarterTurns: value.rotationCorrection ~/ 90, child: view);
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _network.availabilityChanges?.removeListener(_sourceChanged);
    ++_generation;
    _requests?.cancel();
    final handle = _handle;
    _handle = null;
    await handle?.close();
  }

  @override
  void dispose() {
    if (_notifierDisposed) return;
    _notifierDisposed = true;
    unawaited(close());
    super.dispose();
  }
}

class _PlayerHandle {
  _PlayerHandle(this.platform, this.relay, this.timeout);
  final vp.VideoPlayerPlatform platform;
  final R34StreamRelay? relay;
  final Duration timeout;
  final _ready = Completer<void>();
  int? playerId;
  bool _closed = false;
  bool _polling = false;
  int _revision = 0;
  Timer? _timer;
  StreamSubscription<vp.VideoEvent>? _events;
  Future<void> _commands = Future<void>.value();
  Future<void>? _closing;
  void Function(vp.VideoEvent)? onEvent;
  void Function(Object)? onError;

  bool get closed => _closed;

  Future<void> open(vp.DataSource source, double volume) async {
    final id = await platform.createWithOptions(vp.VideoCreationOptions(
        dataSource: source,
        viewType: vp.VideoViewType.textureView,
        videoPlayerOptions:
            vp.VideoPlayerOptions(allowBackgroundPlayback: false)));
    if (id == null || id < 0) throw StateError('Native player unavailable');
    if (_closed) {
      await _disposeNative(id);
      return;
    }
    playerId = id;
    _events = platform.videoEventsFor(id).listen((event) {
      if (_closed) return;
      if (event.eventType == vp.VideoEventType.initialized) {
        if (_ready.isCompleted) return;
        onEvent?.call(event);
        if (!_ready.isCompleted) _ready.complete();
      } else {
        onEvent?.call(event);
      }
    }, onError: (Object error) {
      if (_closed) return;
      onError?.call(error);
      if (!_ready.isCompleted) _ready.complete();
    }, onDone: () {
      if (!_closed) {
        onError?.call(StateError('Video events closed'));
        if (!_ready.isCompleted) _ready.complete();
      }
    });
    await platform.setPreventsDisplaySleepDuringVideoPlayback(id, true);
    if (_closed) return;
    await platform.setLooping(id, false);
    if (_closed) return;
    await platform.setVolume(id, volume);
    if (_closed) return;
    await _ready.future;
  }

  Future<void> command(Future<void> Function(int) action) {
    ++_revision;
    return _commands = _commands.then((_) async {
      if (_closed || playerId == null) return;
      await action(playerId!).timeout(timeout);
    }).catchError((Object error) {
      if (!_closed) onError?.call(error);
    });
  }

  void startPolling(bool Function() playing, void Function(Duration) update) {
    if (_closed) return;
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (_closed || _polling || playerId == null || !playing()) return;
      _polling = true;
      final revision = _revision;
      unawaited(
          platform.getPosition(playerId!).timeout(timeout).then((position) {
        if (!_closed && revision == _revision) update(position);
      }).catchError((Object error) {
        if (!_closed) onError?.call(error);
      }).whenComplete(() => _polling = false));
    });
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _disposeNative(int id) async {
    try {
      await platform.dispose(id).timeout(timeout);
    } catch (error) {
      Log.warning('Video', 'Player release failed: ${error.runtimeType}');
    }
  }

  Future<void> _close() async {
    _closed = true;
    _timer?.cancel();
    if (!_ready.isCompleted) _ready.complete();
    try {
      await _events?.cancel().timeout(timeout);
    } catch (error) {
      Log.warning(
          'Video', 'Player events release failed: ${error.runtimeType}');
    }
    final id = playerId;
    playerId = null;
    // Close the relay first, even if the platform's disposal call stalls.
    await relay?.close();
    if (id != null) await _disposeNative(id);
  }
}

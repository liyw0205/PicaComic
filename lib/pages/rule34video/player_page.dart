import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/image_loader/cached_image.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/missav/subtitle.dart';
import 'package:pica_comic/network/missav/subtitle_cache.dart';
import 'package:pica_comic/network/missav/subtitle_source.dart';
import 'package:pica_comic/network/missav/subtitle_sites.dart';
import 'package:pica_comic/network/missav/subtitle_sites_ui.dart';
import 'package:pica_comic/network/missav/subtitle_translation.dart';
import 'package:pica_comic/network/video/playback_source.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'playback.dart';

class R34PlayerPage extends StatefulWidget {
  const R34PlayerPage(
      {required this.video,
      required this.playback,
      this.onProgress,
      this.onSaveForSwitch,
      this.exitResult,
      this.externalOpener,
      this.episodes = const [],
      this.onEpisodeSelected,
      super.key});

  final PlayableVideo video;
  final R34Playback playback;
  final ValueChanged<R34Playback>? onProgress;
  final Future<void> Function()? onSaveForSwitch;
  final Future<bool>? exitResult;
  final Future<bool> Function()? externalOpener;
  final List<VideoEpisode> episodes;
  final Future<void> Function(VideoEpisode)? onEpisodeSelected;

  @override
  State<R34PlayerPage> createState() => R34PlayerPageState();
}

class R34PlayerPageState extends State<R34PlayerPage>
    with WidgetsBindingObserver {
  static R34PlayerPageState? active;
  TransitionRoute<dynamic>? route;
  String get videoId => widget.video.id;
  String get sourceKey => widget.video.sourceKey;
  Future<bool> get exited => widget.exitResult ?? Future<bool>.value(false);

  Future<bool> saveForSwitch() async {
    if (_departed || widget.onSaveForSwitch == null) return false;
    try {
      await widget.onSaveForSwitch!();
      return !_departed;
    } catch (error) {
      Log.warning('Video', 'Watch state save failed: ${error.runtimeType}');
      return false;
    }
  }

  R34Playback get _playback => widget.playback;
  bool _fullscreen = false;
  bool _changedSystemUi = false;
  bool _pausedForLifecycle = false;
  AppLifecycleState? _lifecycle;
  bool _openingExternal = false;
  bool _departed = false;
  Duration? _preview;
  final _transform = TransformationController();
  bool _controlsVisible = true;
  bool _holdingSpeed = false;
  Duration? _holdSpeedBase;
  bool _holdSpeedMoved = false;
  double _holdSpeedWidth = 1;
  Duration? _longPressSeekBase;
  bool _longPressSeekMoved = false;
  VideoPlayerPreferences? _preferences;
  Timer? _hideControls;
  Timer? _fullscreenUiRetry;
  int _seekGeneration = 0;
  bool _selectingEpisode = false;
  bool _episodeResumeIntent = false;
  bool _handledCompletion = false;
  final _episodesAnchor = GlobalKey();
  Future<void> _systemUi = Future<void>.value();
  MissAvSubtitle? _subtitle;
  MissAvSubtitleCache? _subtitleCache;
  final MissAvSubtitleSource _subtitleSource = MissAvSubtitleSource();
  final SubtitleSiteSearchService _subtitleSites = SubtitleSiteSearchService();
  bool _subtitleAutoAttempted = false;
  bool _subtitleFetching = false;
  bool _subtitleTranslated = false;
  bool _subtitleTranslating = false;
  bool _subtitleTranslationFailed = false;
  String? _subtitleLanguage;
  List<MissAvSubtitleCue>? _subtitleOriginal;
  String? _subtitleTranslationDigest;
  String? _subtitleTranslationTarget;
  CancelToken? _subtitleRequests;
  Future<void> _subtitleSave = Future<void>.value();
  int _subtitleJob = 0;

  @override
  void initState() {
    super.initState();
    active = this;
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = WidgetsBinding.instance.lifecycleState;
    _playback.addListener(_changed);
    _scheduleControlsHide();
    _subtitleCache = MissAvSubtitleCache.forAppData();
    unawaited(_restoreCachedSubtitle());
    _loadPlayback();
  }

  bool get _foreground =>
      _lifecycle == null || _lifecycle == AppLifecycleState.resumed;

  Future<void> _loadPlayback() async {
    final playback = _playback;
    final preferences = await VideoPlayerPreferences.load();
    if (!mounted || _departed || !identical(playback, _playback)) return;
    _preferences = preferences;
    playback.restorePreferences(preferences, sourceKey);
    final wantsPlaying = _playback.wantsPlaying;
    _pausedForLifecycle |= !_foreground && wantsPlaying;
    setState(() {});
    unawaited(_playback.load(autoplay: _foreground && wantsPlaying));
  }

  void _changed() {
    if (!mounted || _departed) return;
    widget.onProgress?.call(_playback);
    setState(() {});
    if (!_playback.value.isCompleted && !_selectingEpisode) {
      _handledCompletion = false;
    }
    if (_playback.value.isCompleted && !_handledCompletion) {
      _handledCompletion = true;
      final next = _adjacentEpisode(1);
      if (next != null) unawaited(_selectEpisode(next));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.of(context);
    route = current is TransitionRoute<dynamic> ? current : null;
  }

  @override
  void didUpdateWidget(covariant R34PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.id != widget.video.id) {
      _transform.value = Matrix4.identity();
      _cancelSubtitleWork();
      _subtitle = null;
      _subtitleOriginal = null;
      _subtitleLanguage = null;
      _subtitleTranslated = false;
      _subtitleTranslationFailed = false;
      _subtitleTranslationDigest = null;
      _subtitleTranslationTarget = null;
      _subtitleAutoAttempted = false;
      unawaited(_restoreCachedSubtitle());
    }
    if (!identical(oldWidget.playback, widget.playback)) {
      oldWidget.playback.removeListener(_changed);
      oldWidget.playback.dispose();
      _preview = null;
      _holdingSpeed = false;
      _preferences = null;
      _handledCompletion = false;
      ++_seekGeneration;
      _playback.addListener(_changed);
      _loadPlayback();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_departed) return;
    _lifecycle = state;
    if (state == AppLifecycleState.resumed) {
      if (_selectingEpisode) return;
      if (_pausedForLifecycle && ModalRoute.of(context)?.isActive != false) {
        _pausedForLifecycle = false;
        unawaited(_playback.setPlaying(true));
      }
    } else {
      _pausedForLifecycle |= _playback.wantsPlaying || _episodeResumeIntent;
      unawaited(_playback.setPlaying(false));
    }
  }

  Future<void> _setSystemUi(bool fullscreen) {
    if (!{TargetPlatform.android, TargetPlatform.iOS}
        .contains(defaultTargetPlatform)) {
      return Future<void>.value();
    }
    _changedSystemUi = true;
    return _systemUi = _systemUi.then((_) async {
      _fullscreenUiRetry?.cancel();
      await SystemChrome.setPreferredOrientations(fullscreen
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(
          fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
          overlays: fullscreen ? const [] : SystemUiOverlay.values);
      if (fullscreen) _scheduleFullscreenUiRetry();
    }).catchError((Object error) {
      Log.warning('Video', 'Player orientation failed: ${error.runtimeType}');
    });
  }

  void _scheduleFullscreenUiRetry() {
    _fullscreenUiRetry?.cancel();
    _fullscreenUiRetry = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || !_fullscreen) return;
      _systemUi = _systemUi.then((_) async {
        if (mounted && _fullscreen) {
          await SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.immersiveSticky,
              overlays: const []);
        }
      }).catchError((Object _) {});
    });
  }

  @override
  void didChangeMetrics() {
    if (_fullscreen) _scheduleFullscreenUiRetry();
  }

  void _toggleFullscreen() {
    setState(() {
      _fullscreen = !_fullscreen;
      _transform.value = Matrix4.identity();
      _controlsVisible = true;
    });
    _showControls();
    unawaited(_setSystemUi(_fullscreen));
  }

  bool get _enabled =>
      _playback.value.isInitialized &&
      !_playback.value.hasError &&
      !_playback.loading &&
      !_selectingEpisode;

  void _scheduleControlsHide() {
    _hideControls?.cancel();
    _hideControls = Timer(const Duration(seconds: 15), () {
      if (mounted && !_departed && _preview == null && !_holdingSpeed) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (mounted) setState(() => _controlsVisible = true);
    _scheduleControlsHide();
  }

  void _togglePlaying() {
    if (!_enabled) return;
    _showControls();
    if (_playback.value.isCompleted) _handledCompletion = false;
    unawaited(_playback.setPlaying(!_playback.wantsPlaying));
  }

  // Keep the existing double-tap seek gestures; only the bottom buttons are
  // repurposed for previous/next episode navigation.
  void _seekBy(int seconds) {
    if (!_enabled) return;
    _showControls();
    final target =
        (_preview ?? _playback.value.position) + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : target > _playback.value.duration
            ? _playback.value.duration
            : target;
    setState(() => _preview = clamped);
    unawaited(_commitSeek(clamped));
  }

  int get _episodeIndex =>
      widget.episodes.indexWhere((episode) => episode.id == widget.video.id);

  VideoEpisode? _adjacentEpisode(int offset) {
    if (widget.onEpisodeSelected == null || _episodeIndex < 0) return null;
    final index = _episodeIndex + offset;
    return index >= 0 && index < widget.episodes.length
        ? widget.episodes[index]
        : null;
  }

  Future<void> _selectEpisode(VideoEpisode episode) async {
    if (_departed ||
        _selectingEpisode ||
        episode.id == widget.video.id ||
        widget.onEpisodeSelected == null) {
      return;
    }
    _showControls();
    _episodeResumeIntent = _playback.wantsPlaying;
    setState(() => _selectingEpisode = true);
    try {
      await widget.onEpisodeSelected!(episode);
    } catch (error) {
      Log.warning('Video', 'Episode switch failed: ${error.runtimeType}');
      if (mounted && !_departed) showToast(message: '选集切换失败，请重试'.tl);
    } finally {
      if (mounted && !_departed) {
        _episodeResumeIntent = false;
        setState(() => _selectingEpisode = false);
        if (_foreground && _pausedForLifecycle) {
          _pausedForLifecycle = false;
          unawaited(_playback.setPlaying(true));
        }
      }
    }
  }

  Future<void> _showEpisodes() async {
    _hideControls?.cancel();
    final wasPlaying = _playback.wantsPlaying;
    // Pause while the half-screen picker is open for comfortable browsing.
    if (wasPlaying && _playback.value.isPlaying) {
      unawaited(_playback.setPlaying(false));
    }
    final isLandscape = _fullscreen ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final chosen = await showModalBottomSheet<VideoEpisode>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      isScrollControlled: isLandscape,
      builder: (sheetContext) {
        final colors = Theme.of(context).colorScheme;
        if (isLandscape) {
          return _buildLandscapeEpisodeSheet(sheetContext);
        }
        final height = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return Material(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: height,
            child: Column(children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
                child: Row(children: [
                  Expanded(
                    child: Text('选集（共 ${widget.episodes.length} 集）',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    key: const Key('r34-episodes-close'),
                    tooltip: '关闭'.tl,
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ]),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  child: Column(
                    children: [
                      for (var index = 0;
                          index < widget.episodes.length;
                          index++) ...[
                        if (index > 0) const SizedBox(height: 10),
                        _EpisodeCard(
                          key: Key('r34-episode-${widget.episodes[index].id}'),
                          episode: widget.episodes[index],
                          index: index,
                          isCurrent: index == _episodeIndex,
                          onTap: index == _episodeIndex
                              ? null
                              : () => Navigator.of(sheetContext)
                                  .pop(widget.episodes[index]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ]),
          ),
        );
      },
    );
    if (!mounted || _departed) return;
    if (wasPlaying) unawaited(_playback.setPlaying(true));
    _showControls();
    if (chosen != null) await _selectEpisode(chosen);
  }

  Widget _buildLandscapeEpisodeSheet(BuildContext sheetContext) {
    final height =
        (MediaQuery.sizeOf(sheetContext).height * 0.74).clamp(180.0, 380.0);
    return Theme(
      data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(),
          scaffoldBackgroundColor: Colors.black),
      child: Material(
        key: const Key('r34-episodes-landscape-panel'),
        color: const Color(0xFF171717),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: height,
          child: SafeArea(
            top: false,
            child: Column(children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: Text('选集（共 ${widget.episodes.length} 集）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    key: const Key('r34-episodes-close'),
                    tooltip: '关闭'.tl,
                    color: Colors.white,
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ]),
              ),
              Expanded(
                child: GridView.builder(
                  scrollDirection: Axis.horizontal,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisExtent: 290,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: widget.episodes.length,
                  itemBuilder: (_, index) => _EpisodeCard(
                    key: Key('r34-episode-${widget.episodes[index].id}'),
                    episode: widget.episodes[index],
                    index: index,
                    isCurrent: index == _episodeIndex,
                    onTap: index == _episodeIndex
                        ? null
                        : () => Navigator.of(sheetContext)
                            .pop(widget.episodes[index]),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  void _toggleMute() {
    final prefs = _preferences!;
    prefs.saveVolume(_playback.volume == 0 ? prefs.audibleVolume : 0);
    unawaited(_playback.setVolume(prefs.volume));
    _showControls();
  }

  /// Clean three-dot menu with grouped bottom-sheet pickers instead of a
  /// long flat list of speeds and qualities.
  Widget _moreMenu() => PopupMenuButton<String>(
      key: const Key('r34-more'),
      enabled: _preferences != null,
      tooltip: '更多'.tl,
      icon: const Icon(Icons.more_vert),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: (option) {
        if (option == 'speed') {
          unawaited(_pickSpeed());
        } else if (option == 'quality') {
          unawaited(_pickQuality());
        } else if (option == 'subtitle') {
          unawaited(_showSubtitleOptions());
        } else if (option == 'mute') {
          _toggleMute();
        } else if (option == 'external') {
          unawaited(_openExternal());
        } else if (option == 'reload') {
          unawaited(_playback.load());
        }
      },
      itemBuilder: (_) {
        final sources = (_playback.video ?? widget.video).sources;
        return [
          PopupMenuItem<String>(
              value: 'speed',
              child: _menuRow(Icons.speed, '倍速'.tl,
                  trailing: '${_playback.speed}x')),
          if (!_playback.isLocal && sources.isNotEmpty)
            PopupMenuItem<String>(
                value: 'quality',
                child: _menuRow(Icons.high_quality_outlined, '视频清晰度'.tl,
                    trailing: _playback.quality)),
          PopupMenuItem<String>(
              value: 'subtitle',
              child: _menuRow(Icons.closed_caption_outlined, '字幕'.tl,
                  trailing: _subtitle?.name ?? '未加载'.tl)),
          PopupMenuItem<String>(
              value: 'mute',
              child: _menuRow(
                  _playback.volume == 0
                      ? Icons.volume_up_outlined
                      : Icons.volume_off_outlined,
                  (_playback.volume == 0 ? '取消静音' : '静音').tl)),
          const PopupMenuDivider(height: 8),
          PopupMenuItem<String>(
              value: 'reload', child: _menuRow(Icons.refresh, '重载'.tl)),
          PopupMenuItem<String>(
              key: const Key('r34-external-open'),
              value: 'external',
              enabled: !_openingExternal,
              child: _menuRow(Icons.open_in_new, '外部打开'.tl)),
        ];
      });

  Widget _menuRow(IconData icon, String label, {String? trailing}) => Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 14),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
          if (trailing != null && trailing.isNotEmpty)
            Text(trailing,
                style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.primary)),
        ],
      );

  String get _subtitleCacheKey =>
      '${widget.video.sourceKey}:${widget.video.id}';

  void _cancelSubtitleWork() {
    _subtitleJob++;
    _subtitleRequests?.cancel('subtitle changed');
    _subtitleRequests = null;
    _subtitleTranslating = false;
  }

  void _applySubtitle(MissAvSubtitle subtitle, {String? language}) {
    _cancelSubtitleWork();
    _subtitle = subtitle;
    _subtitleLanguage = language;
    _subtitleOriginal = List<MissAvSubtitleCue>.of(subtitle.cues);
    _subtitleTranslated = false;
    _subtitleTranslationFailed = false;
    _subtitleTranslationDigest = null;
    _subtitleTranslationTarget = null;
    setState(() {});
    _persistSubtitle();
    unawaited(_startSubtitleTranslation());
  }

  void _deleteSubtitleCache() {
    final cache = _subtitleCache;
    if (cache == null) return;
    final key = _subtitleCacheKey;
    _subtitleSave = _subtitleSave.then((_) async {
      try {
        await cache.delete(key);
      } catch (_) {}
    });
  }

  void _persistSubtitle() {
    final cache = _subtitleCache;
    final subtitle = _subtitle;
    final original = _subtitleOriginal;
    if (cache == null || subtitle == null || original == null) return;
    final record = MissAvSubtitleCacheRecord(
      name: subtitle.name,
      language: _subtitleLanguage,
      original: original,
      translated: _subtitleTranslated ? subtitle.cues : null,
      translationDigest:
          _subtitleTranslated ? _subtitleTranslationDigest : null,
      translationTarget:
          _subtitleTranslated ? _subtitleTranslationTarget : null,
      updatedAt: DateTime.now(),
    );
    final key = _subtitleCacheKey;
    _subtitleSave = _subtitleSave.then((_) async {
      try {
        await cache.save(key, record);
      } catch (_) {
        // Caching is best-effort; playback still has the subtitle in memory.
      }
    });
  }

  void _restoreSubtitleRecord(
      MissAvSubtitleCacheRecord record, TranslationConfig? config) {
    _cancelSubtitleWork();
    var cues = record.original;
    var translated = false;
    String? digest;
    String? target;
    if (config != null && config.valid && record.translated != null) {
      final currentDigest = subtitleTranslationDigest(config);
      if (record.matchesTranslation(currentDigest, config.target)) {
        cues = record.translated!;
        translated = true;
        digest = currentDigest;
        target = config.target;
      }
    }
    _subtitle = MissAvSubtitle(record.name, List.unmodifiable(cues));
    _subtitleLanguage = record.language;
    _subtitleOriginal = record.original;
    _subtitleTranslated = translated;
    _subtitleTranslationFailed = false;
    _subtitleTranslationDigest = digest;
    _subtitleTranslationTarget = target;
    if (mounted && !_departed) setState(() {});
  }

  Future<void> _restoreCachedSubtitle() async {
    if (_subtitleAutoAttempted || _departed) return;
    _subtitleAutoAttempted = true;
    final cache = _subtitleCache;
    if (cache == null) return;
    final key = _subtitleCacheKey;
    final job = _subtitleJob;
    TranslationConfig? config;
    try {
      config = await TranslationConfig.load();
    } catch (_) {
      config = null;
    }
    if (!mounted ||
        _departed ||
        key != _subtitleCacheKey ||
        job != _subtitleJob) {
      return;
    }
    MissAvSubtitleCacheRecord? record;
    try {
      record = await cache.load(key);
    } catch (_) {
      record = null;
    }
    if (!mounted ||
        _departed ||
        key != _subtitleCacheKey ||
        job != _subtitleJob ||
        _subtitle != null) {
      return;
    }
    if (record != null) {
      _restoreSubtitleRecord(record, config);
      unawaited(_startSubtitleTranslation(config: config));
      return;
    }
    final code = _onlineSubtitleCode();
    if (code == null) return;
    final token = CancelToken();
    _subtitleRequests = token;
    final fetched = await _subtitleSource.fetchFromGetav(code,
        target: config?.target, cancelToken: token);
    if (!mounted ||
        _departed ||
        key != _subtitleCacheKey ||
        job != _subtitleJob ||
        _subtitle != null ||
        token.isCancelled) {
      return;
    }
    if (fetched != null) {
      _applySubtitle(fetched.subtitle, language: fetched.language);
      return;
    }
    if (!SubtitleSiteSettings.fromAppData().anySiteEnabled) return;
    final siteFetched = await _subtitleSites.fetchBest(code,
        title: widget.video.title, target: config?.target, cancelToken: token);
    if (!mounted ||
        _departed ||
        key != _subtitleCacheKey ||
        job != _subtitleJob ||
        _subtitle != null ||
        token.isCancelled) {
      return;
    }
    if (siteFetched != null) {
      _applySubtitle(siteFetched.subtitle, language: siteFetched.language);
    }
  }

  String? _onlineSubtitleCode() {
    final id = widget.video.id.split('/').last.trim();
    if (RegExp(r'^(?=.*[A-Za-z])(?=.*\d)[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)+$')
        .hasMatch(id)) {
      return id;
    }
    final title = widget.video.title;
    final match = RegExp(r'(FC2[-_ ]?PPV[-_ ]?\d+|[A-Za-z]{2,10}[-_]\d{2,6})',
            caseSensitive: false)
        .firstMatch(title);
    if (match == null) return null;
    return match.group(0)!.replaceAll(RegExp(r'[ _]'), '-');
  }

  Future<void> _loadOnlineSubtitle() async {
    if (_subtitleFetching || _departed) return;
    final code = _onlineSubtitleCode();
    if (code == null) {
      showToast(message: '当前视频没有可用的番号查询在线字幕'.tl);
      return;
    }
    _cancelSubtitleWork();
    final job = _subtitleJob;
    final runKey = _subtitleCacheKey;
    TranslationConfig? config;
    try {
      config = await TranslationConfig.load();
    } catch (_) {
      config = null;
    }
    if (!mounted || _departed) return;
    setState(() => _subtitleFetching = true);
    final token = CancelToken();
    _subtitleRequests = token;
    try {
      var fetched = await _subtitleSource.fetchFromGetav(code,
          target: config?.target, cancelToken: token);
      if (fetched == null &&
          SubtitleSiteSettings.fromAppData().anySiteEnabled &&
          !token.isCancelled) {
        fetched = await _subtitleSites.fetchBest(code,
            title: widget.video.title,
            target: config?.target,
            cancelToken: token);
      }
      if (!mounted ||
          _departed ||
          _subtitleCacheKey != runKey ||
          job != _subtitleJob) {
        return;
      }
      if (fetched == null) {
        showToast(message: '未找到在线字幕'.tl);
        return;
      }
      _applySubtitle(fetched.subtitle, language: fetched.language);
    } finally {
      if (mounted && !_departed) {
        setState(() => _subtitleFetching = false);
      }
    }
  }

  Future<void> _pickFromSubtitleSites() async {
    if (_departed) return;
    final runKey = _subtitleCacheKey;
    final job = _subtitleJob;
    String? target;
    try {
      target = (await TranslationConfig.load())?.target;
    } catch (_) {}
    if (!mounted || _departed) return;
    final fetched = await showSubtitleSitePicker(context,
        code: _onlineSubtitleCode() ?? widget.video.id,
        title: widget.video.title,
        target: target);
    if (!mounted ||
        _departed ||
        _subtitleCacheKey != runKey ||
        job != _subtitleJob ||
        fetched == null) {
      return;
    }
    _applySubtitle(fetched.subtitle, language: fetched.language);
  }

  Future<void> _startSubtitleTranslation({TranslationConfig? config}) async {
    if (_subtitle == null ||
        _subtitleOriginal == null ||
        _subtitleTranslated ||
        _subtitleTranslating ||
        _subtitleCache == null ||
        _departed) {
      return;
    }
    final job = ++_subtitleJob;
    _subtitleRequests?.cancel('subtitle translation replaced');
    final token = CancelToken();
    _subtitleRequests = token;
    final subtitle = _subtitle!;
    final original = _subtitleOriginal!;
    final language = _subtitleLanguage;
    TranslationConfig? resolved = config;
    if (resolved == null) {
      try {
        resolved = await TranslationConfig.load();
      } catch (_) {
        resolved = null;
      }
    }
    if (!mounted || _departed || job != _subtitleJob || token.isCancelled) {
      return;
    }
    if (resolved == null || !resolved.valid) return;
    if (subtitleLanguageMatchesTarget(
        language, subtitle.name, resolved.target)) {
      return;
    }
    final digest = subtitleTranslationDigest(resolved);
    setState(() {
      _subtitleTranslating = true;
      _subtitleTranslationFailed = false;
    });
    try {
      final cues = await translateMissAvSubtitle(
          cues: original, config: resolved, cancelToken: token);
      if (!mounted || _departed || job != _subtitleJob || token.isCancelled) {
        return;
      }
      setState(() {
        _subtitle = MissAvSubtitle(subtitle.name, List.unmodifiable(cues));
        _subtitleTranslated = true;
        _subtitleTranslating = false;
        _subtitleTranslationDigest = digest;
        _subtitleTranslationTarget = resolved!.target;
      });
      _persistSubtitle();
      Log.info('Video', 'Subtitle translated: ${original.length} cues');
    } on TranslationError {
      if (!mounted || _departed || job != _subtitleJob || token.isCancelled) {
        return;
      }
      setState(() {
        _subtitleTranslating = false;
        _subtitleTranslationFailed = true;
      });
      Log.warning('Video', 'Subtitle translation failed');
    } catch (_) {
      if (!mounted || _departed || job != _subtitleJob || token.isCancelled) {
        return;
      }
      setState(() {
        _subtitleTranslating = false;
        _subtitleTranslationFailed = true;
      });
      Log.warning('Video', 'Subtitle translation failed');
    }
  }

  Future<void> _pickSubtitle() async {
    if (_departed) return;
    try {
      final file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(
            label: 'SRT / WebVTT / ASS',
            extensions: ['srt', 'vtt', 'ass', 'ssa'],
            uniformTypeIdentifiers: ['public.text'])
      ]);
      if (file == null || !mounted || _departed) return;
      if (await file.length() > MissAvSubtitle.maxBytes) {
        if (mounted) showToast(message: '字幕文件超过 2 MiB'.tl);
        return;
      }
      final subtitle =
          MissAvSubtitle.parse(await file.readAsBytes(), file.name);
      if (!mounted || _departed) return;
      _applySubtitle(subtitle);
    } on FormatException catch (error) {
      if (mounted) showToast(message: error.message);
    } catch (_) {
      if (mounted) showToast(message: '字幕读取失败'.tl);
    }
  }

  Future<void> _showSubtitleOptions() async {
    if (_departed || !mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      builder: (sheetContext) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.folder_open),
            title: Text('加载本地字幕'.tl),
            onTap: () => Navigator.of(sheetContext).pop('load'),
          ),
          if (_onlineSubtitleCode() != null)
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              enabled: !_subtitleFetching,
              title: Text(_subtitleFetching ? '正在加载在线字幕…'.tl : '加载在线字幕'.tl),
              onTap: () => Navigator.of(sheetContext).pop('online'),
            ),
          ListTile(
            leading: const Icon(Icons.manage_search_outlined),
            enabled: !_subtitleFetching,
            title: Text('从字幕站选择字幕'.tl),
            onTap: () => Navigator.of(sheetContext).pop('sites'),
          ),
          if (_subtitle != null)
            ListTile(
              leading: const Icon(Icons.translate),
              enabled: !_subtitleTranslating && !_subtitleTranslated,
              title: Text(_subtitleTranslating
                  ? '正在 AI 翻译字幕…'.tl
                  : _subtitleTranslated
                      ? '字幕已由 AI 翻译'.tl
                      : _subtitleTranslationFailed
                          ? 'AI 翻译失败，重试'.tl
                          : 'AI 翻译字幕'.tl),
              onTap: () => Navigator.of(sheetContext).pop('translate'),
            ),
          if (_subtitle != null)
            ListTile(
              leading: const Icon(Icons.closed_caption_disabled),
              title: Text('移除字幕'.tl),
              onTap: () => Navigator.of(sheetContext).pop('clear'),
            ),
        ]),
      ),
    );
    if (!mounted || _departed) return;
    switch (action) {
      case 'load':
        await _pickSubtitle();
        break;
      case 'online':
        unawaited(_loadOnlineSubtitle());
        break;
      case 'sites':
        unawaited(_pickFromSubtitleSites());
        break;
      case 'translate':
        unawaited(_startSubtitleTranslation());
        break;
      case 'clear':
        _cancelSubtitleWork();
        _subtitle = null;
        _subtitleOriginal = null;
        _subtitleLanguage = null;
        _subtitleTranslated = false;
        _subtitleTranslationFailed = false;
        _subtitleTranslationDigest = null;
        _subtitleTranslationTarget = null;
        _deleteSubtitleCache();
        if (mounted) setState(() {});
        break;
    }
  }

  String? get _activeSubtitleText {
    final subtitle = _subtitle;
    if (subtitle == null) return null;
    final position = _playback.value.position.inMilliseconds;
    final active = subtitle.cues
        .where((cue) => cue.startMs <= position && position < cue.endMs)
        .toList();
    if (active.isEmpty) return null;
    return active
        .skip(active.length > 3 ? active.length - 3 : 0)
        .map((cue) => cue.text)
        .join('\n');
  }

  /// The visible picture rectangle inside [constraints], matching how the
  /// video is laid out: fullscreen scales to cover (cropping), embedded keeps
  /// the aspect ratio inside the frame (letterboxing).
  Rect _pictureRect(Size size, double aspectRatio) {
    if (!aspectRatio.isFinite || aspectRatio <= 0) return Offset.zero & size;
    final viewportAspect = size.width / size.height;
    if (_fullscreen) {
      // Cover: the shorter side overflows outside the viewport.
      if (viewportAspect > aspectRatio) {
        final height = size.width / aspectRatio;
        return Rect.fromLTWH(0, (size.height - height) / 2, size.width, height);
      }
      final width = size.height * aspectRatio;
      return Rect.fromLTWH((size.width - width) / 2, 0, width, size.height);
    }
    // Contain: bars may appear above and below the picture.
    if (viewportAspect > aspectRatio) {
      final width = size.height * aspectRatio;
      return Rect.fromLTWH((size.width - width) / 2, 0, width, size.height);
    }
    final height = size.width / aspectRatio;
    return Rect.fromLTWH(0, (size.height - height) / 2, size.width, height);
  }

  /// Places subtitles a little above the bottom edge of the *visible picture*,
  /// not the bottom of the player container. Fullscreen keeps clear of the
  /// transport bar that slides over the picture.
  Widget? _visibleSubtitleOverlay(Size size, double aspectRatio) {
    if (!_enabled || _subtitle == null) return null;
    final text = _activeSubtitleText;
    if (text == null) return null;
    final picture = _pictureRect(size, aspectRatio);
    // Fullscreen shows the transport bar over the picture; lift subtitles
    // above it. Embedded never hides them.
    final inset = _fullscreen ? (_controlsVisible ? 96.0 : 40.0) : 40.0;
    final usableHeight =
        (picture.bottom - picture.top - inset).clamp(24.0, size.height);
    return Positioned(
        left: 16,
        right: 16,
        top: picture.top + (picture.height - usableHeight),
        height: usableHeight,
        child: IgnorePointer(
            child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(4)),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            child: Text(text,
                                textAlign: TextAlign.center,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 24,
                                    height: 1.2,
                                    shadows: [
                                      Shadow(color: Colors.black, blurRadius: 4)
                                    ]))))))));
  }

  Future<void> _pickSpeed() async {
    final selected = await _showOptionSheet<double>(
      title: '倍速'.tl,
      options: R34Playback.speeds,
      labelOf: (s) => '${s}x',
      current: _playback.speed,
    );
    if (!mounted || selected == null) return;
    _preferences?.saveSpeed(selected);
    unawaited(_playback.setSpeed(selected));
  }

  Future<void> _pickQuality() async {
    final sources = (_playback.video ?? widget.video).sources;
    if (sources.isEmpty) return;
    final selected = await _showOptionSheet<String>(
      title: '视频清晰度'.tl,
      options: [for (final s in sources) s.label],
      labelOf: (s) => s,
      current: _playback.quality,
      keyPrefix: 'r34-quality-',
    );
    if (!mounted || selected == null || _playback.isLocal) return;
    _preferences?.saveQuality(sourceKey, selected);
    if (selected != _playback.quality) {
      unawaited(_playback.load(quality: selected));
    }
  }

  Future<T?> _showOptionSheet<T>({
    required String title,
    required List<T> options,
    required String Function(T) labelOf,
    required T current,
    String? keyPrefix,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final option in options)
                  ChoiceChip(
                    key: keyPrefix != null
                        ? Key('$keyPrefix${labelOf(option)}')
                        : Key(
                            'r34-speed-${labelOf(option).replaceAll('x', '')}'),
                    label: Text(labelOf(option)),
                    selected: option == current,
                    onSelected: (_) => Navigator.of(sheetContext).pop(option),
                  ),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  void _holdSpeed(bool holding) {
    if (holding) {
      if (!_holdingSpeed && _enabled) {
        _hideControls?.cancel();
        setState(() {
          _holdingSpeed = true;
          _holdSpeedBase = _clampSeek(_playback.value.position);
          _holdSpeedMoved = false;
          _preview = null;
        });
        unawaited(_playback.setSpeed(2, temporary: true));
      }
    } else if (!holding && _holdingSpeed) {
      setState(() => _holdingSpeed = false);
      unawaited(_playback.setSpeed(_playback.speed));
      _showControls();
    }
  }

  Duration _clampSeek(Duration target) {
    final duration = _playback.value.duration;
    if (target < Duration.zero) return Duration.zero;
    if (duration > Duration.zero && target > duration) return duration;
    return target;
  }

  Duration _fractionToDuration(double fraction, Duration duration) {
    final total = duration.inMilliseconds;
    if (total <= 0) return Duration.zero;
    final ms = (total * fraction.clamp(0.0, 1.0)).round();
    return Duration(milliseconds: ms.clamp(0, total));
  }

  void _seekToFraction(double fraction, Duration duration) {
    if (!_enabled) return;
    final target = _fractionToDuration(fraction, duration);
    _showControls();
    setState(() => _preview = target);
    unawaited(_commitSeek(target));
  }

  void _beginProgressDrag(double fraction, Duration duration) {
    if (!_enabled) return;
    _hideControls?.cancel();
    ++_seekGeneration;
    setState(() => _preview = _fractionToDuration(fraction, duration));
  }

  void _updateProgressDrag(double fraction, Duration duration) {
    if (!_enabled) return;
    final target = _fractionToDuration(fraction, duration);
    if (_preview != target) setState(() => _preview = target);
  }

  void _endProgressDrag() {
    final target = _preview;
    _showControls();
    if (target != null) unawaited(_commitSeek(target));
  }

  void _cancelProgressDrag() {
    if (mounted) setState(() => _preview = null);
  }

  void _beginLongPressSeek() {
    if (!_enabled) return;
    _hideControls?.cancel();
    _longPressSeekBase = _clampSeek(_preview ?? _playback.value.position);
    _longPressSeekMoved = false;
  }

  void _updateLongPressSeek(double dx, Duration duration, double width) {
    final base = _longPressSeekBase;
    if (base == null || width <= 0 || duration <= Duration.zero) return;
    final deltaMs = (dx / width * duration.inMilliseconds).round();
    final target =
        _clampSeek(Duration(milliseconds: base.inMilliseconds + deltaMs));
    final moved = target != base;
    if (_preview != target) {
      setState(() {
        _preview = target;
        _longPressSeekMoved = moved;
      });
    } else {
      _longPressSeekMoved = moved;
    }
  }

  void _endLongPressSeek() {
    final target = _longPressSeekMoved ? _preview : null;
    _longPressSeekBase = null;
    _longPressSeekMoved = false;
    _showControls();
    if (target != null) {
      unawaited(_commitSeek(target));
    } else if (mounted) {
      setState(() => _preview = null);
    }
  }

  void _cancelLongPressSeek() {
    _longPressSeekBase = null;
    _longPressSeekMoved = false;
    if (mounted) setState(() => _preview = null);
  }

  void _updateHoldSpeedSeek(double dx) {
    if (!_holdingSpeed) return;
    final base = _holdSpeedBase;
    final duration = _playback.value.duration;
    final width = _holdSpeedWidth;
    if (base == null || width <= 0 || duration <= Duration.zero) return;
    final deltaMs = (dx / width * duration.inMilliseconds).round();
    final target =
        _clampSeek(Duration(milliseconds: base.inMilliseconds + deltaMs));
    final moved = target != base;
    if (_preview != target) {
      setState(() {
        _preview = target;
        _holdSpeedMoved = moved;
      });
    } else {
      _holdSpeedMoved = moved;
    }
  }

  void _finishHoldSpeed({bool cancel = false}) {
    if (_holdSpeedBase == null && !_holdingSpeed) return;
    final target = !cancel && _holdSpeedMoved ? _preview : null;
    _holdSpeedBase = null;
    _holdSpeedMoved = false;
    _holdSpeed(false);
    if (target != null) {
      unawaited(_commitSeek(target));
    } else if (mounted) {
      setState(() => _preview = null);
    }
  }

  Widget _holdSpeedIndicator() {
    final preview = _preview;
    final text = _holdSpeedMoved && preview != null
        ? '2.0x · ${_time(preview)}'
        : '2.0x';
    return Positioned(
        top: 64,
        left: 0,
        right: 0,
        child: Center(
            child: Text(text, style: const TextStyle(color: Colors.white))));
  }

  Widget _gestures(Widget child) => LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
          key: const Key('r34-video-gestures'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_controlsVisible) {
              _hideControls?.cancel();
              setState(() => _controlsVisible = false);
            } else {
              _showControls();
            }
          },
          onDoubleTapDown: (details) {
            final point = details.localPosition;
            final zone = point.dx / constraints.maxWidth;
            final seekZoneWidth = _fullscreen ? 1 / 5 : 1 / 3;
            if (zone < seekZoneWidth) {
              _seekBy(-10);
            } else if (zone > 1 - seekZoneWidth) {
              _seekBy(10);
            } else {
              final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
              final next = Matrix4.identity();
              if (!zoomed) {
                next
                  ..translateByDouble(-constraints.maxWidth * 0.25,
                      -constraints.maxHeight * 0.25, 0, 1)
                  ..scaleByDouble(2.0, 2.0, 1, 1);
              }
              setState(() => _transform.value = next);
            }
          },
          onDoubleTap: () {},
          onLongPressStart: (details) {
            final zone = details.localPosition.dx / constraints.maxWidth;
            if (zone < 1 / 3 || zone > 2 / 3) {
              _holdSpeedWidth = constraints.maxWidth;
              _holdSpeed(true);
            }
          },
          onLongPressMoveUpdate: (details) =>
              _updateHoldSpeedSeek(details.offsetFromOrigin.dx),
          onLongPressEnd: (_) => _finishHoldSpeed(),
          onLongPressCancel: () => _finishHoldSpeed(cancel: true),
          child: InteractiveViewer(
              transformationController: _transform,
              minScale: 1,
              maxScale: 5.0,
              scaleEnabled: true,
              panEnabled: _transform.value.getMaxScaleOnAxis() > 1,
              onInteractionUpdate: (_) {
                if (_transform.value.getMaxScaleOnAxis() > 1 && mounted) {
                  setState(() {});
                }
              },
              onInteractionEnd: (_) {
                if (mounted) setState(() {});
              },
              child: child)));

  Future<void> _commitSeek(Duration position) async {
    final run = ++_seekGeneration;
    await _playback.seekTo(position);
    if (mounted && !_departed && run == _seekGeneration) {
      setState(() => _preview = null);
    }
  }

  Future<void> _openExternal() async {
    if (_openingExternal) return;
    setState(() => _openingExternal = true);
    await _playback.setPlaying(false);
    if (!mounted || _departed) return;
    var opened = false;
    try {
      if (widget.externalOpener != null) {
        opened = await widget.externalOpener!();
      } else {
        final local = _playback.localFile;
        if (local != null && await File(local).exists()) {
          if (!mounted || _departed) return;
          if (Platform.isAndroid || Platform.isIOS) {
            final box = context.findRenderObject();
            final origin = box is RenderBox && box.hasSize
                ? box.localToGlobal(Offset.zero) & box.size
                : null;
            final result = await Share.shareXFiles(
                [XFile(local, mimeType: 'video/mp4')],
                text: widget.video.title, sharePositionOrigin: origin);
            opened = result.status != ShareResultStatus.unavailable;
          } else {
            opened = await launchUrl(Uri.file(local),
                mode: LaunchMode.externalApplication);
          }
        } else {
          opened = await launchUrl(Uri.parse(widget.video.publicUrl),
              mode: LaunchMode.externalApplication);
        }
      }
    } catch (error) {
      Log.warning('Video', 'External playback failed: ${error.runtimeType}');
    } finally {
      if (mounted && !_departed) {
        setState(() => _openingExternal = false);
        if (!opened) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('链接打开失败'.tl)));
        }
      }
    }
  }

  @override
  void dispose() {
    _departed = true;
    _cancelSubtitleWork();
    _hideControls?.cancel();
    _fullscreenUiRetry?.cancel();
    _transform.dispose();
    if (identical(active, this)) active = null;
    WidgetsBinding.instance.removeObserver(this);
    _playback.removeListener(_changed);
    widget.onProgress?.call(_playback);
    _playback.dispose();
    if (_changedSystemUi) unawaited(_setSystemUi(false));
    super.dispose();
  }

  Widget _image(String url) => AnimatedImage(
      image: CachedImageProvider(url, headers: widget.video.imageHeaders),
      fit: BoxFit.contain);

  Widget _scene() {
    final value = _playback.value;
    return LayoutBuilder(builder: (context, constraints) {
      final timeline = (_playback.video ?? widget.video).timeline;
      final preview = _preview == null ? null : timeline?.at(_preview!);
      final viewportAspect = constraints.maxWidth / constraints.maxHeight;
      final coverWidth = viewportAspect > value.aspectRatio
          ? constraints.maxWidth
          : constraints.maxHeight * value.aspectRatio;
      final coverHeight = coverWidth / value.aspectRatio;
      return Stack(fit: StackFit.expand, children: [
        if (value.isInitialized && !value.hasError)
          _gestures(_fullscreen
              ? ClipRect(
                  child: SizedBox.expand(
                      child: OverflowBox(
                          minWidth: coverWidth,
                          maxWidth: coverWidth,
                          minHeight: coverHeight,
                          maxHeight: coverHeight,
                          child: _playback.buildVideo())))
              : Center(
                  child: AspectRatio(
                      aspectRatio: value.aspectRatio,
                      child: _playback.buildVideo())))
        else if (_playback.canLoadRemoteImages &&
            widget.video.poster.isNotEmpty)
          _image(widget.video.poster),
        if (value.hasError)
          Center(
              child: SingleChildScrollView(
                  child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(
                  _playback.challenge == null
                      ? '视频播放失败'.tl
                      : '需要进行Cloudflare验证'.tl,
                  textAlign: TextAlign.center),
              const SizedBox(height: 8),
              TextButton.icon(
                  key: const Key('r34-player-retry'),
                  onPressed: () {
                    final challenge = _playback.challenge;
                    if (challenge == null) {
                      unawaited(_playback.load());
                    } else {
                      unawaited(passCloudflare(challenge, () {
                        if (mounted && !_departed) unawaited(_playback.load());
                      }));
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: Text(_playback.challenge == null ? '重试'.tl : '继续'.tl)),
            ]),
          ))),
        if (_selectingEpisode ||
            _playback.loading ||
            (value.isBuffering && !value.hasError))
          const Center(child: CircularProgressIndicator()),
        if (_visibleSubtitleOverlay(constraints.biggest, value.aspectRatio)
            case final overlay?)
          overlay,
        if (_playback.canLoadRemoteImages &&
            preview != null &&
            constraints.maxHeight >= 100)
          Positioned(
              bottom: 112,
              left: (constraints.maxWidth - 160) / 2,
              child: SizedBox(
                  width: 160,
                  height: 90,
                  child:
                      ColoredBox(color: Colors.black, child: _image(preview)))),
      ]);
    });
  }

  /// Flush-right episode drawer handle attached to the video's right edge in
  /// both fullscreen and embedded modes. It stays visible beside the video
  /// while controls are hidden so switching episodes is always one tap away.
  Widget _episodesEdgeButton() {
    if (widget.episodes.length <= 1 || widget.onEpisodeSelected == null) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding:
            EdgeInsets.only(right: 0, top: 96, bottom: _fullscreen ? 96 : 128),
        child: Material(
          color: Colors.black.withValues(alpha: 0.42),
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.horizontal(left: Radius.circular(12))),
          clipBehavior: Clip.antiAlias,
          child: Tooltip(
            message: '选集'.tl,
            child: InkWell(
              key: _episodesAnchor,
              onTap:
                  _selectingEpisode ? null : () => unawaited(_showEpisodes()),
              child: const SizedBox(
                width: 34,
                height: 72,
                child: Icon(Icons.chevron_left, color: Colors.white, size: 28),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSeekBar(bool enabled, Duration duration) {
    final value = _playback.value;
    final total = duration.inMilliseconds
        .toDouble()
        .clamp(1.0, double.infinity)
        .toDouble();
    final current = (_preview ?? value.position)
        .inMilliseconds
        .toDouble()
        .clamp(0.0, total)
        .toDouble();
    final slider = Slider(
        key: const Key('r34-seek'),
        min: 0,
        max: total,
        value: current,
        onChangeStart: enabled
            ? (position) => setState(() {
                  _hideControls?.cancel();
                  ++_seekGeneration;
                  _preview = Duration(milliseconds: position.round());
                })
            : null,
        onChanged: enabled
            ? (position) => setState(
                () => _preview = Duration(milliseconds: position.round()))
            : null,
        onChangeEnd: enabled
            ? (position) {
                _showControls();
                unawaited(
                    _commitSeek(Duration(milliseconds: position.round())));
              }
            : null);
    if (!enabled) return slider;
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      if (width <= 0) return slider;
      return Stack(alignment: Alignment.center, children: [
        IgnorePointer(child: slider),
        Positioned.fill(
            child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) =>
              _seekToFraction(details.localPosition.dx / width, duration),
          onHorizontalDragStart: (details) =>
              _beginProgressDrag(details.localPosition.dx / width, duration),
          onHorizontalDragUpdate: (details) =>
              _updateProgressDrag(details.localPosition.dx / width, duration),
          onHorizontalDragEnd: (_) => _endProgressDrag(),
          onHorizontalDragCancel: _cancelProgressDrag,
          onLongPressStart: (_) => _beginLongPressSeek(),
          onLongPressMoveUpdate: (details) => _updateLongPressSeek(
              details.offsetFromOrigin.dx, duration, width),
          onLongPressEnd: (_) => _endLongPressSeek(),
          onLongPressCancel: _cancelLongPressSeek,
        )),
      ]);
    });
  }

  Widget _controls() {
    final value = _playback.value;
    final enabled = value.isInitialized &&
        !value.hasError &&
        !_playback.loading &&
        !_selectingEpisode;
    final previous = _adjacentEpisode(-1);
    final next = _adjacentEpisode(1);
    return Material(
        color: Colors.black.withValues(alpha: 0.72),
        child: SafeArea(
            top: false,
            bottom: _fullscreen,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Text(_time(_preview ?? value.position),
                        style: const TextStyle(fontSize: 12)),
                    Expanded(child: _buildSeekBar(enabled, value.duration)),
                    Text(_time(value.duration),
                        style: const TextStyle(fontSize: 12)),
                  ]),
                  const SizedBox(height: 6),
                  Builder(builder: (context) {
                    final width = MediaQuery.sizeOf(context).width;
                    final tight = width < 380 &&
                        (previous != null ||
                            next != null ||
                            (!_fullscreen && width < 332));
                    final constraints = BoxConstraints(
                        minWidth: tight ? 32 : 40, minHeight: 40);
                    final buttonStyle = IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: Size(tight ? 32 : 40, 40),
                      padding: EdgeInsets.zero,
                    );
                    return Row(children: [
                      IconButton(
                          key: const Key('r34-previous-episode'),
                          style: buttonStyle,
                          constraints: constraints,
                          tooltip: '上一集'.tl,
                          icon: const Icon(Icons.skip_previous),
                          onPressed: !_selectingEpisode && previous != null
                              ? () => unawaited(_selectEpisode(previous))
                              : null),
                      IconButton(
                          key: const Key('r34-play-pause'),
                          style: buttonStyle,
                          constraints: constraints,
                          tooltip: (_playback.wantsPlaying ? '暂停' : '播放').tl,
                          icon: value.isBuffering ||
                                  _playback.loading ||
                                  _selectingEpisode
                              ? const SizedBox.square(
                                  key: Key('r34-bottom-loading'),
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white))
                              : Icon(_playback.wantsPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow),
                          onPressed: enabled ? _togglePlaying : null),
                      IconButton(
                          key: const Key('r34-next-episode'),
                          style: buttonStyle,
                          constraints: constraints,
                          tooltip: '下一集'.tl,
                          icon: const Icon(Icons.skip_next),
                          onPressed: !_selectingEpisode && next != null
                              ? () => unawaited(_selectEpisode(next))
                              : null),
                      Expanded(
                          child: Align(
                              alignment: Alignment.centerRight,
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                        key: const Key('r34-volume'),
                                        style: buttonStyle,
                                        constraints: constraints,
                                        tooltip: (_playback.volume == 0
                                                ? '取消静音'
                                                : '静音')
                                            .tl,
                                        icon: Icon(_playback.volume == 0
                                            ? Icons.volume_off
                                            : Icons.volume_up),
                                        onPressed:
                                            enabled ? _toggleMute : null),
                                    Flexible(
                                        child: SizedBox(
                                            width: _fullscreen
                                                ? 100
                                                : (tight ? 66 : 108),
                                            child: Slider(
                                                key: const Key(
                                                    'r34-volume-slider'),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 4,
                                                        vertical: 12),
                                                value: _playback.volume,
                                                onChangeEnd:
                                                    _preferences?.saveVolume,
                                                onChanged: enabled
                                                    ? (volume) {
                                                        _showControls();
                                                        unawaited(_playback
                                                            .setVolume(volume));
                                                      }
                                                    : null))),
                                    if (!_fullscreen) const SizedBox(width: 8),
                                    IconButton(
                                        key: const Key('r34-fullscreen'),
                                        style: buttonStyle,
                                        constraints: constraints,
                                        tooltip:
                                            (_fullscreen ? '退出全屏' : '全屏').tl,
                                        icon: Icon(_fullscreen
                                            ? Icons.fullscreen_exit
                                            : Icons.fullscreen),
                                        onPressed: _toggleFullscreen),
                                  ]))),
                    ]);
                  }),
                ]))));
  }

  Widget _centerPlayPause() => Positioned.fill(
      child: Align(
          alignment: Alignment.center,
          child: Semantics(
              button: true,
              label: (_playback.wantsPlaying ? '暂停' : '播放').tl,
              child: Material(
                  color: Colors.black.withValues(alpha: 0.62),
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                      key: const Key('r34-center-play-pause'),
                      onTap: _togglePlaying,
                      onDoubleTap: _togglePlaying,
                      customBorder: const CircleBorder(),
                      child: SizedBox.square(
                          dimension: 76,
                          child: Icon(
                              _playback.wantsPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow,
                              color: Colors.white,
                              size: 38)))))));

  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(),
          textTheme: Theme.of(context)
              .textTheme
              .apply(bodyColor: Colors.white, displayColor: Colors.white),
          iconTheme: const IconThemeData(color: Colors.white),
          scaffoldBackgroundColor: Colors.black),
      child: PopScope(
          canPop: !_fullscreen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              _departed = true;
              unawaited(_playback.close());
            } else if (_fullscreen) {
              _toggleFullscreen();
            }
          },
          child: Scaffold(
            extendBody: _fullscreen,
            resizeToAvoidBottomInset: false,
            appBar: _fullscreen
                ? null
                : AppBar(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                    surfaceTintColor: Colors.transparent,
                    title: Text(widget.video.title,
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(
                                color: Colors.black,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                height: 1.3),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    actions: [_moreMenu()]),
            body: _fullscreen
                ? Stack(fit: StackFit.expand, children: [
                    _scene(),
                    _episodesEdgeButton(),
                    if (_holdingSpeed) _holdSpeedIndicator(),
                    if (_controlsVisible)
                      Positioned(
                          left: 0, right: 0, bottom: 0, child: _controls()),
                    if ((_controlsVisible || !_playback.wantsPlaying) &&
                        _enabled &&
                        !_playback.value.isBuffering &&
                        !_selectingEpisode)
                      _centerPlayPause(),
                    if (_controlsVisible)
                      Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: SafeArea(
                              bottom: false,
                              child: Row(children: [
                                IconButton(
                                    tooltip: '退出全屏'.tl,
                                    onPressed: _toggleFullscreen,
                                    icon: const Icon(Icons.arrow_back)),
                                Expanded(
                                    child: Text(widget.video.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w500,
                                            height: 1.3))),
                                _moreMenu(),
                              ]))),
                  ])
                : Stack(fit: StackFit.expand, children: [
                    _scene(),
                    _episodesEdgeButton(),
                    if (_holdingSpeed) _holdSpeedIndicator(),
                    if ((_controlsVisible || !_playback.wantsPlaying) &&
                        _enabled &&
                        !_playback.value.isBuffering &&
                        !_selectingEpisode)
                      _centerPlayPause(),
                    if (_controlsVisible)
                      Positioned(
                          left: 0, right: 0, bottom: 0, child: _controls()),
                  ]),
          )));

  static String _time(Duration value) {
    final seconds = value.inSeconds.clamp(0, 2147483647);
    final minutes = (seconds ~/ 60 % 60).toString().padLeft(2, '0');
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    return seconds >= 3600
        ? '${seconds ~/ 3600}:$minutes:$remainder'
        : '$minutes:$remainder';
  }
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.episode,
    required this.index,
    required this.isCurrent,
    required this.onTap,
    super.key,
  });

  final VideoEpisode episode;
  final int index;
  final bool isCurrent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasCover = (episode.cover ?? '').isNotEmpty;
    return Material(
      color: isCurrent
          ? colors.primaryContainer.withOpacity(0.35)
          : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 132,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (hasCover)
                      VideoCover(
                          image: CachedImageProvider(episode.cover!),
                          shrinkToFit: false)
                    else
                      ColoredBox(
                        color: colors.surfaceContainerHighest,
                        child: Icon(Icons.play_circle_outline,
                            color: colors.outline, size: 32),
                      ),
                    if (isCurrent)
                      Container(
                        color: Colors.black38,
                        alignment: Alignment.center,
                        child: const Icon(Icons.play_circle_filled,
                            color: Colors.white, size: 32),
                      ),
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text('${index + 1}',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: ClipRect(
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          episode.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              height: 1.3,
                              fontWeight:
                                  isCurrent ? FontWeight.w600 : FontWeight.w500,
                              color: isCurrent
                                  ? colors.primary
                                  : colors.onSurface),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isCurrent
                              ? '正在播放'
                              : (episode.subtitle?.isNotEmpty == true
                                  ? episode.subtitle!
                                  : 'EP ${index + 1}'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5, color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

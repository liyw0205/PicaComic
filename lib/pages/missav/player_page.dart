import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/video_player_preferences.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/missav/browser_scripts.dart';
import 'package:pica_comic/network/missav/missav_network.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/parser.dart';
import 'package:pica_comic/network/missav/playback_store.dart';
import 'package:pica_comic/network/missav/subtitle.dart';
import 'package:pica_comic/network/missav/subtitle_cache.dart';
import 'package:pica_comic/network/missav/subtitle_source.dart';
import 'package:pica_comic/network/missav/subtitle_sites.dart';
import 'package:pica_comic/network/missav/subtitle_sites_ui.dart';
import 'package:pica_comic/network/missav/subtitle_translation.dart';
import 'package:pica_comic/pages/webview.dart';
import 'package:pica_comic/tools/keep_screen_on.dart';

// The source exposes series categories, not an ordered episode playlist.
// Keep episode controls honest without changing the shared browser gestures.
const _missAvPlayerUi = r'''(() => {
  const gate=window.__picaMissAvDocumentState?.();
  if(!gate || gate.pending || gate.foreign || gate.challenge || gate.error || gate.widget)return false;
  const state=window.__picaMissAvPlayer;
  const video=state?.video;
  const host=video?.closest('.plyr');
  if(!state || !host || state.uiBlocked)return false;
  const bar=host.querySelector('.plyr__controls');
  if(bar){
    for(const [offset,name,label,path]of [
      ['-10','previous','上一集','M6 5h2v14H6z M18 5v14L8 12z'],
      ['10','next','下一集','M16 5h2v14h-2z M6 5v14l10-7z']]){
      const old=bar.querySelector(`[data-pica-seek="${offset}"],[data-plyr="${offset==='-10'?'rewind':'fast-forward'}"]`);
      if(!old || old.getAttribute('data-pica-episode')===name)continue;
      // Replace the element, rather than retaining its old seek listeners.
      const button=document.createElement('button');
      button.type='button';button.className='plyr__control';button.disabled=true;
      button.setAttribute('data-pica-episode',name);
      // Keep bootstrap's presence check from recreating transport buttons.
      button.setAttribute('data-plyr',offset==='-10'?'rewind':'fast-forward');
      button.setAttribute('aria-label',label);button.title=label;
      button.setAttribute('aria-disabled','true');
      button.innerHTML=`<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="${path}"/></svg>`;
      for(const [key,value]of Object.entries({width:'30px','min-width':'30px',
        flex:'0 0 30px',margin:'0',opacity:'.4'}))button.style.setProperty(key,value,'important');
      old.replaceWith(button);
    }
    const volume=bar.querySelector('.plyr__volume');
    if(volume)for(const [key,value]of Object.entries({width:'120px','max-width':'120px',
      'min-width':'96px',flex:'0 1 120px','margin-left':'4px'}))volume.style.setProperty(key,value,'important');
  }
  if(state.pageUiHost!==host){
    state.pageUiHost=host;state.buffering=video.readyState<3;
    for(const event of ['waiting','stalled','loadstart'])video.addEventListener(event,()=>{
      state.buffering=true;state.renderControls?.();
    });
    for(const event of ['playing','canplay','canplaythrough','seeked'])video.addEventListener(event,()=>{
      state.buffering=video.readyState<3;state.renderControls?.();
    });
    video.addEventListener('emptied',()=>{state.buffering=true;state.renderControls?.();});
    for(const event of ['play','pause'])video.addEventListener(event,()=>state.renderControls?.());
  }
  if(!document.getElementById('pica-missav-spin-style')){
    const style=document.createElement('style');style.id='pica-missav-spin-style';
    style.textContent='@keyframes picaMissAvSpin{to{transform:rotate(360deg)}}'+
      '.plyr.pica-missav-buffering .plyr__controls [data-plyr="play"] svg{visibility:hidden!important}'+
      '.plyr.pica-missav-buffering .plyr__controls [data-plyr="play"]::after{content:"";display:inline-block;width:16px;height:16px;border:2px solid currentColor;border-right-color:transparent;border-radius:50%;animation:picaMissAvSpin .8s linear infinite}';
    document.head.appendChild(style);
  }
  if(state.pageUiRender!==state.renderControls){
    const render=state.renderControls;
    state.renderControls=state.pageUiRender=()=>{
      render?.();
      const loading=state.buffering || video.readyState<3;
      host.classList.toggle('pica-missav-buffering',loading);
      let spinner=host.querySelector(':scope > .pica-missav-buffer-spinner');
      if(loading && !spinner){
        spinner=document.createElement('div');spinner.className='pica-missav-buffer-spinner';
        spinner.style.cssText='position:absolute;inset:0;display:flex;align-items:center;justify-content:center;pointer-events:none;z-index:60;';
        spinner.innerHTML='<span style="width:34px;height:34px;border:3px solid rgba(255,255,255,.4);border-top-color:#fff;border-radius:50%;animation:picaMissAvSpin .8s linear infinite"></span>';
        host.appendChild(spinner);
      }else if(!loading && spinner){spinner.remove();}
      for(const overlay of host.querySelectorAll('.plyr__control--overlaid')){
        overlay.style.removeProperty('display');
        const icon=overlay.querySelector('svg,.plyr__icon');
        if(icon)icon.style.visibility=loading?'hidden':'';
      }
      // Plyr's loading/playing classes are network state, not pause intent.
      host.classList.toggle('plyr--paused',video.paused);
      host.classList.toggle('plyr--playing',!video.paused);
      for(const button of host.querySelectorAll('.plyr__controls [data-plyr="play"]')){
        button.setAttribute('aria-label',video.paused?'播放':'暂停');
        button.setAttribute('aria-pressed',String(!video.paused));
      }
    };
  }
  state.renderControls();return true;
})()''';

class MissAvPlayerPage extends StatefulWidget {
  const MissAvPlayerPage(
      {required this.video, required this.network, super.key});
  final MissAvVideo video;
  final MissAvNetwork network;
  @override
  State<MissAvPlayerPage> createState() => _MissAvPlayerPageState();
}

class _MissAvPlayerPageState extends State<MissAvPlayerPage>
    with WidgetsBindingObserver {
  late MissAvNetwork _network = widget.network;
  MissAvPlaybackStore? _playback;
  VideoPlayerPreferences? _shared;
  final _playbackObserver = MissAvPlaybackObserver();
  MissAvPlaybackPreferences _preferences = const MissAvPlaybackPreferences();
  InAppWebViewController? _controller;
  Timer? _poll, _subtitlePoll;
  DateTime _started = DateTime.now();
  bool _reading = false,
      _ready = false,
      _hasMedia = false,
      _playingLogged = false,
      _fullscreen = false,
      _active = true,
      _playbackInitialized = false,
      _resumeResolved = false,
      _qualityApplied = false;
  List<int> _qualities = const [];
  MissAvSubtitle? _subtitle;
  bool _subtitleReading = false;
  int _subtitleOffsetMs = 0, _subtitleFontSize = 24, _subtitleTimeMs = 0;
  MissAvSubtitleCache? _subtitleCache;
  final MissAvSubtitleSource _subtitleSource = MissAvSubtitleSource();
  final SubtitleSiteSearchService _subtitleSites = SubtitleSiteSearchService();
  bool _subtitleAutoAttempted = false;
  bool _subtitleFetching = false;
  bool _subtitleTranslating = false;
  bool _subtitleTranslated = false;
  bool _subtitleTranslationFailed = false;
  String? _subtitleLanguage;
  List<MissAvSubtitleCue>? _subtitleOriginal;
  String? _subtitleTranslationDigest;
  String? _subtitleTranslationTarget;
  CancelToken? _subtitleRequests;
  Future<void> _subtitleSave = Future<void>.value();
  int _subtitleJob = 0;
  DateTime _lastCheckpoint = DateTime.fromMillisecondsSinceEpoch(0);
  final Object _screenLease = Object();
  static Object? _screenLeaseOwner;
  static Future<void> _screenUpdates = Future<void>.value();
  Future<void> _systemUi = Future<void>.value();
  String? _error;
  int _generation = 0, _webviewKey = 0;
  String? _browserUserAgent;
  bool _browserPrepared = false;
  bool _historyRecorded = false, _historySaving = false;

  /// Mirrors the site player's own controls visibility so the subtitle overlay
  /// can step aside while the progress bar and transport buttons are on screen.
  bool _siteControlsVisible = false;
  Map? _pictureSnapshot;
  MissAvDocumentGate _documentGate = MissAvDocumentGate();
  bool _current(int run) =>
      mounted && run == _generation && _network.available && _active;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _network.source?.requestEpoch.addListener(_sourceChanged);
    MissAvNetwork.sessionChanges.addListener(_sessionChanged);
    _subtitleCache = MissAvSubtitleCache.forAppData();
    final source = _network.source;
    if (source != null) {
      _playback = MissAvPlaybackStore(source);
      unawaited(_playback!.migratePlayedHistory().catchError((Object _) {}));
      _preferences = _playback!.readPreferences();
      _subtitleOffsetMs = _preferences.subtitleOffsetMs;
      _subtitleFontSize = _preferences.subtitleFontSize;
    }
    if (!_network.available) _error = '漫画源已关闭或已变更';
    if (_network.available) unawaited(_prepareBrowser());
  }

  Future<void> _prepareBrowser() async {
    final run = _generation;
    final shared = _shared ?? await VideoPlayerPreferences.load();
    if (!mounted || run != _generation || !_network.available) return;
    setState(() {
      _shared = shared;
      _preferences = _preferences.copyWith(speed: shared.speed);
    });
    final userAgent = await _network.browserUserAgent();
    if (!mounted || run != _generation || !_network.available) return;
    setState(() {
      _browserUserAgent = userAgent;
      _browserPrepared = true;
    });
  }

  void _sourceChanged() {
    if (_network.available) return;
    ++_generation;
    _poll?.cancel();
    _releaseScreenLease();
    unawaited(_saveAndPause());
    if (mounted) setState(() => _error = '漫画源已关闭或已变更');
  }

  void _sessionChanged() {
    if (!mounted || !_network.canRenewSession) return;
    _releaseScreenLease();
    unawaited(_saveAndPause());
    ++_generation;
    _poll?.cancel();
    setState(() {
      _network = _network.renewedSession();
      _browserPrepared = false;
      _controller = null;
      _error = '站点会话已重置，请重载播放器';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _playbackObserver.reset();
    _active = state == AppLifecycleState.resumed;
    if (!_active) {
      _releaseScreenLease();
      unawaited(_saveAndPause());
    }
    // Returning to the app never silently resumes media.
  }

  void _acquireScreenLease() {
    if (_screenLeaseOwner == _screenLease) return;
    _screenLeaseOwner = _screenLease;
    _screenUpdates = _screenUpdates.then((_) async {
      if (_screenLeaseOwner == _screenLease) await setKeepScreenOn();
    }).catchError((Object _) {});
  }

  void _releaseScreenLease() {
    if (_screenLeaseOwner != _screenLease) return;
    _screenLeaseOwner = null;
    _screenUpdates = _screenUpdates.then((_) async {
      if (_screenLeaseOwner == null) await cancelKeepScreenOn();
    }).catchError((Object _) {});
  }

  Future<void> _pause(InAppWebViewController controller) async {
    try {
      await controller
          .evaluateJavascript(source: missAvPausePlayback)
          .timeout(const Duration(seconds: 2));
    } catch (_) {/* The platform view may already have been destroyed. */}
  }

  Future<Object?> _playerCommand(String command, [Object? value]) async {
    if (command == 'seek' || command == 'seekTo') _playbackObserver.reset();
    final controller = _controller;
    if (controller == null) return false;
    try {
      return await controller
          .evaluateJavascript(
              source:
                  '($missAvPlayerControl)(${jsonEncode(command)},${jsonEncode(value)})')
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return false;
    }
  }

  Future<void> _applyPreferences() async {
    final run = _generation;
    await _playerCommand('speed', _preferences.speed);
    if (!_current(run)) return;
    if (_qualities.isNotEmpty) {
      _qualityApplied = await _playerCommand(
              'quality',
              _qualities.contains(_preferences.quality)
                  ? _preferences.quality
                  : 0) ==
          true;
    }
  }

  void _toggleMute() {
    final shared = _shared!;
    setState(() => shared.saveVolume(shared.muted ? shared.audibleVolume : 0));
    unawaited(_playerCommand('audio', {
      'muted': shared.muted,
      'volume': shared.audibleVolume,
    }));
  }

  void _setSpeed(double speed) {
    final store = _playback;
    if (store == null || !MissAvPlaybackStore.speeds.contains(speed)) return;
    final preferences = _preferences.copyWith(speed: speed);
    _shared?.saveSpeed(speed);
    setState(() => _preferences = preferences);
    unawaited(_playerCommand('speed', speed));
    unawaited(store.savePreferences(preferences).catchError((Object _) {}));
  }

  void _setQuality(int quality) {
    final store = _playback;
    if (store == null) return;
    final preferences = _preferences.copyWith(quality: quality);
    setState(() => _preferences = preferences);
    _qualityApplied = false;
    if (_qualities.isNotEmpty) {
      final run = _generation;
      unawaited(_playerCommand('quality', quality).then((result) {
        if (_current(run)) _qualityApplied = result == true;
      }));
    }
    unawaited(store.savePreferences(preferences).catchError((Object _) {}));
  }

  void _selectPlaybackOption(String value) {
    final separator = value.indexOf(':');
    if (separator < 0) return;
    final option = value.substring(0, separator);
    final setting = int.tryParse(value.substring(separator + 1));
    if (option == 'speed') {
      final speed = double.tryParse(value.substring(separator + 1));
      if (speed != null) _setSpeed(speed);
    } else if (option == 'quality' && setting != null) {
      _setQuality(setting);
    } else if (option == 'orientation') {
      final orientation = value.substring(separator + 1);
      if (!MissAvPlaybackStore.orientations.contains(orientation)) return;
      final preferences =
          _preferences.copyWith(fullscreenOrientation: orientation);
      setState(() => _preferences = preferences);
      unawaited(
          _playback?.savePreferences(preferences).catchError((Object _) {}));
      if (_fullscreen) _updateSystemUi(true);
    }
  }

  Future<void> _pickSubtitle() async {
    final run = _generation;
    try {
      final file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(
            label: 'SRT / WebVTT / ASS',
            extensions: ['srt', 'vtt', 'ass', 'ssa'],
            uniformTypeIdentifiers: ['public.text'])
      ]);
      if (file == null ||
          !mounted ||
          run != _generation ||
          !_network.available) {
        return;
      }
      if (await file.length() > MissAvSubtitle.maxBytes) {
        if (mounted) showToast(message: '字幕文件超过 2 MiB');
        return;
      }
      final subtitle =
          MissAvSubtitle.parse(await file.readAsBytes(), file.name);
      if (!mounted || run != _generation || !_network.available) return;
      _applySubtitleTrack(subtitle);
    } on FormatException catch (error) {
      if (mounted) showToast(message: error.message);
    } catch (_) {
      if (mounted) showToast(message: '字幕读取失败');
    }
  }

  void _selectSubtitleOption(String option) {
    switch (option) {
      case 'load':
        unawaited(_pickSubtitle());
        break;
      case 'online':
        unawaited(_loadOnlineSubtitleManually());
        break;
      case 'sites':
        unawaited(_pickFromSubtitleSites());
        break;
      case 'translate':
        unawaited(_startSubtitleTranslation());
        break;
      case 'clear':
        _cancelSubtitleWork();
        _subtitlePoll?.cancel();
        _subtitleOriginal = null;
        _subtitleLanguage = null;
        _subtitleTranslated = false;
        _subtitleTranslationFailed = false;
        _subtitleTranslationDigest = null;
        _subtitleTranslationTarget = null;
        _deleteSubtitleCache();
        setState(() => _subtitle = null);
        break;
      case 'offset_back':
        _setSubtitlePreferences(
            offset: (_subtitleOffsetMs - 500).clamp(-60000, 60000).toInt());
        break;
      case 'offset_forward':
        _setSubtitlePreferences(
            offset: (_subtitleOffsetMs + 500).clamp(-60000, 60000).toInt());
        break;
      case 'font_down':
        _setSubtitlePreferences(
            fontSize: (_subtitleFontSize - 2).clamp(12, 64).toInt());
        break;
      case 'font_up':
        _setSubtitlePreferences(
            fontSize: (_subtitleFontSize + 2).clamp(12, 64).toInt());
        break;
    }
  }

  void _setSubtitlePreferences({int? offset, int? fontSize}) {
    final store = _playback;
    if (store == null) return;
    final preferences = _preferences.copyWith(
        subtitleOffsetMs: offset, subtitleFontSize: fontSize);
    setState(() {
      _preferences = preferences;
      _subtitleOffsetMs = preferences.subtitleOffsetMs;
      _subtitleFontSize = preferences.subtitleFontSize;
    });
    unawaited(store.savePreferences(preferences).catchError((Object _) {}));
  }

  String? get _activeSubtitleText {
    final subtitle = _subtitle;
    if (subtitle == null) return null;
    final position = _subtitleTimeMs - _subtitleOffsetMs;
    final active = subtitle.cues
        .where((cue) => cue.startMs <= position && position < cue.endMs)
        .toList();
    if (active.isEmpty) return null;
    return active
        .skip(active.length > 3 ? active.length - 3 : 0)
        .map((cue) => cue.text)
        .join('\n');
  }

  Future<void> _readSubtitleTime() async {
    if (_subtitleReading ||
        _subtitle == null ||
        !_ready ||
        _error != null ||
        !_current(_generation)) return;
    final controller = _controller;
    if (controller == null) return;
    final run = _generation;
    _subtitleReading = true;
    try {
      // Read the local video clock, without bootstrapping or making requests.
      final state = decodeMissAvSnapshot(await controller
          .evaluateJavascript(source: missAvReadPlaybackState)
          .timeout(const Duration(seconds: 1)));
      if (_current(run)) _setSubtitleTime(state?['currentTime']);
    } catch (_) {
      // The normal player probe remains the fallback during navigation.
    } finally {
      if (run == _generation) _subtitleReading = false;
    }
  }

  void _setSubtitleTime(Object? currentTime) {
    if (currentTime is! num || !currentTime.isFinite) return;
    final position = (currentTime.toDouble() * 1000)
        .round()
        .clamp(0, 7 * 24 * 60 * 60 * 1000)
        .toInt();
    if (position == _subtitleTimeMs) return;
    final previous = _activeSubtitleText;
    _subtitleTimeMs = position;
    if (_activeSubtitleText != previous) setState(() {});
  }

  String get _subtitleCacheKey => 'missav:${widget.video.brief.id}';

  void _startSubtitlePoll() {
    _subtitlePoll?.cancel();
    _subtitlePoll = Timer.periodic(const Duration(milliseconds: 250),
        (_) => unawaited(_readSubtitleTime()));
  }

  void _cancelSubtitleWork() {
    _subtitleJob++;
    _subtitleRequests?.cancel('subtitle changed');
    _subtitleRequests = null;
    _subtitleTranslating = false;
  }

  void _applySubtitleTrack(MissAvSubtitle subtitle, {String? language}) {
    _cancelSubtitleWork();
    _subtitle = subtitle;
    _subtitleLanguage = language;
    _subtitleOriginal = List<MissAvSubtitleCue>.of(subtitle.cues);
    _subtitleTranslated = false;
    _subtitleTranslationFailed = false;
    _subtitleTranslationDigest = null;
    _subtitleTranslationTarget = null;
    _startSubtitlePoll();
    if (mounted) setState(() {});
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
      translationDigest: _subtitleTranslated ? _subtitleTranslationDigest : null,
      translationTarget: _subtitleTranslated ? _subtitleTranslationTarget : null,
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

  void _restoreCachedSubtitle(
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
    _startSubtitlePoll();
    if (mounted) setState(() {});
  }

  Future<void> _startSubtitleTranslation({TranslationConfig? config}) async {
    if (_subtitle == null ||
        _subtitleOriginal == null ||
        _subtitleTranslated ||
        _subtitleTranslating ||
        _subtitleCache == null) {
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
    if (!mounted ||
        job != _subtitleJob ||
        token.isCancelled ||
        !_current(_generation)) {
      return;
    }
    if (resolved == null || !resolved.valid) return;
    if (subtitleLanguageMatchesTarget(language, subtitle.name, resolved.target)) {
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
      if (!mounted ||
          job != _subtitleJob ||
          token.isCancelled ||
          !_current(_generation)) {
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
      Log.info('MissAV', 'Subtitle translated: ${original.length} cues');
    } on TranslationError {
      if (!mounted || job != _subtitleJob || token.isCancelled) return;
      setState(() {
        _subtitleTranslating = false;
        _subtitleTranslationFailed = true;
      });
      Log.warning('MissAV', 'Subtitle translation failed');
    } catch (_) {
      if (!mounted || job != _subtitleJob || token.isCancelled) return;
      setState(() {
        _subtitleTranslating = false;
        _subtitleTranslationFailed = true;
      });
      Log.warning('MissAV', 'Subtitle translation failed');
    }
  }

  Future<void> _autoLoadSubtitle() async {
    if (_subtitleAutoAttempted || !_ready || !_current(_generation)) return;
    _subtitleAutoAttempted = true;
    final cache = _subtitleCache;
    if (cache == null) return;
    final run = _generation;
    final job = _subtitleJob;
    TranslationConfig? config;
    try {
      config = await TranslationConfig.load();
    } catch (_) {
      config = null;
    }
    if (!mounted ||
        run != _generation ||
        job != _subtitleJob ||
        _subtitle != null) {
      return;
    }
    MissAvSubtitleCacheRecord? record;
    try {
      record = await cache.load(_subtitleCacheKey);
    } catch (_) {
      record = null;
    }
    if (!mounted ||
        run != _generation ||
        job != _subtitleJob ||
        !_current(run) ||
        _subtitle != null) {
      return;
    }
    if (record != null) {
      _restoreCachedSubtitle(record, config);
      unawaited(_startSubtitleTranslation(config: config));
      return;
    }
    final fetched = await _fetchOnlineSubtitle(config?.target, run);
    if (!mounted ||
        run != _generation ||
        job != _subtitleJob ||
        _subtitle != null) {
      return;
    }
    if (fetched != null) {
      _applySubtitleTrack(fetched.subtitle, language: fetched.language);
    }
  }

  Future<MissAvSubtitleFetchResult?> _fetchOnlineSubtitle(
      String? target, int run) async {
    final controller = _controller;
    if (controller != null) {
      try {
        final trackState = decodeMissAvSnapshot(await controller
            .evaluateJavascript(source: missAvPlayerSubtitleTracks)
            .timeout(const Duration(seconds: 3)));
        final tracks = trackState?['tracks'];
        if (tracks is List) {
          final choice = pickMissAvSubtitleTrack(tracks, target: target);
          if (choice != null) {
            final raw = decodeMissAvSnapshot(await controller
                .evaluateJavascript(source: missAvReadSubtitleTrack(choice.index,
                    fromEngine: choice.fromEngine))
                .timeout(const Duration(seconds: 8)));
            if (raw != null && _current(run)) {
              final rawCues = raw['cues'];
              if (rawCues is List) {
                final rawLabel = raw['label'];
                final rawLanguage = raw['language'];
                final label = rawLabel is String && rawLabel.trim().isNotEmpty
                    ? rawLabel.trim()
                    : choice.label;
                final language =
                    rawLanguage is String && rawLanguage.trim().isNotEmpty
                        ? rawLanguage
                        : choice.language;
                final subtitle = MissAvSubtitle.fromSeconds(
                    label.isEmpty ? '在线字幕' : label, rawCues);
                if (subtitle != null) {
                  return MissAvSubtitleFetchResult(subtitle, language);
                }
              }
            }
          }
        }
      } catch (_) {
        // Fall through to the getav fallback.
      }
    }
    if (!_current(run)) return null;
    final token = CancelToken();
    _subtitleRequests = token;
    try {
      final getav = await _subtitleSource.fetchFromGetav(widget.video.brief.id,
          target: target, cancelToken: token);
      if (getav != null || token.isCancelled || !_current(run)) return getav;
    } catch (_) {
      if (token.isCancelled || !_current(run)) return null;
    }
    // Site-owned subtitles (HLS / getav) did not yield a subtitle; fall back to
    // enabled third-party subtitle sites. Non-target languages are translated
    // afterwards by _startSubtitleTranslation using the existing AI config.
    if (!SubtitleSiteSettings.fromAppData().anySiteEnabled) return null;
    try {
      return await _subtitleSites.fetchBest(
          missAvSubtitleCode(widget.video.brief.id),
          title: widget.video.brief.title,
          target: target,
          cancelToken: token);
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadOnlineSubtitleManually() async {
    if (_subtitleFetching) return;
    _cancelSubtitleWork();
    final run = _generation;
    TranslationConfig? config;
    try {
      config = await TranslationConfig.load();
    } catch (_) {
      config = null;
    }
    if (!mounted || run != _generation) return;
    final job = _subtitleJob;
    setState(() => _subtitleFetching = true);
    try {
      final fetched = await _fetchOnlineSubtitle(config?.target, run);
      if (!mounted || run != _generation || job != _subtitleJob) return;
      if (fetched == null) {
        showToast(message: '未找到在线字幕');
        return;
      }
      _applySubtitleTrack(fetched.subtitle, language: fetched.language);
    } finally {
      if (mounted && run == _generation) {
        setState(() => _subtitleFetching = false);
      }
    }
  }

  Future<void> _pickFromSubtitleSites() async {
    final run = _generation;
    String? target;
    try {
      target = (await TranslationConfig.load())?.target;
    } catch (_) {}
    if (!mounted || run != _generation) return;
    final fetched = await showSubtitleSitePicker(context,
        code: missAvSubtitleCode(widget.video.brief.id),
        title: widget.video.brief.title,
        target: target);
    if (!mounted || run != _generation || fetched == null) return;
    _applySubtitleTrack(fetched.subtitle, language: fetched.language);
  }

  void _cycleSpeed() {
    final speeds = MissAvPlaybackStore.speeds;
    final idx = speeds.indexWhere((s) => (s - _preferences.speed).abs() < 0.01);
    final next = speeds[(idx + 1) % speeds.length];
    _setSpeed(next);
    showToast(message: '倍速 ${next}x');
  }

  Widget _moreMenu({bool fullscreen = false}) => PopupMenuButton<String>(
      tooltip: '更多',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: (value) {
        if (value == 'playback' || value == 'subtitle') {
          unawaited(_showPlayerOptions(subtitles: value == 'subtitle'));
        } else if (value == 'mute') {
          _toggleMute();
        } else if (value == 'reload') {
          _retry();
        } else if (value == 'fullscreen') {
          _fullscreenChanged(true);
        }
      },
      itemBuilder: (_) => [
            PopupMenuItem(
                value: 'playback',
                child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tune, size: 20),
                    title: Text('播放设置', style: const TextStyle(fontSize: 14)),
                    subtitle: Text(
                        '${_preferences.speed}x · ${_preferences.quality == 0 ? '自动' : '${_preferences.quality}p'}',
                        style: const TextStyle(fontSize: 11)))),
            PopupMenuItem(
                value: 'subtitle',
                child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading:
                        const Icon(Icons.closed_caption_outlined, size: 20),
                    title: Text('字幕设置', style: const TextStyle(fontSize: 14)),
                    subtitle: Text(
                        _subtitle != null ? _subtitle!.name : '未加载字幕',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11)))),
            if (_shared case final shared?)
              PopupMenuItem(
                  value: 'mute',
                  child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                          shared.muted
                              ? Icons.volume_up_outlined
                              : Icons.volume_off_outlined,
                          size: 20),
                      title: Text(shared.muted ? '取消静音' : '静音',
                          style: const TextStyle(fontSize: 14)))),
            const PopupMenuDivider(height: 8),
            if (!fullscreen) ...[
              PopupMenuItem(
                  value: 'fullscreen',
                  child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.fullscreen, size: 20),
                      title: Text('全屏', style: const TextStyle(fontSize: 14)))),
            ],
            const PopupMenuItem(
                value: 'reload',
                child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.refresh, size: 20),
                    title: Text('重载', style: TextStyle(fontSize: 14)))),
          ],
      icon: Icon(Icons.more_vert, color: _fullscreen ? Colors.white : null));

  Future<void> _showPlayerOptions({required bool subtitles}) async {
    final size = MediaQuery.sizeOf(context);
    final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(
            size.width - 48, MediaQuery.paddingOf(context).top + 8, 8, 0),
        items: subtitles ? _subtitleOptions() : _playbackOptions());
    if (!mounted || selected == null) return;
    if (subtitles) {
      _selectSubtitleOption(selected);
    } else {
      _selectPlaybackOption(selected);
    }
  }

  List<PopupMenuEntry<String>> _playbackOptions() => [
        const PopupMenuItem<String>(enabled: false, child: Text('播放速度')),
        for (final speed in MissAvPlaybackStore.speeds)
          PopupMenuItem(
              value: 'speed:$speed',
              child: Text(
                  '${speed == _preferences.speed ? '✓ ' : ''}${speed.toStringAsFixed(speed == 1 ? 1 : 2)}x')),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(enabled: false, child: Text('画质')),
        PopupMenuItem(
            value: 'quality:0',
            child: Text(_preferences.quality == 0 ? '✓ 自动' : '自动')),
        for (final quality in _qualities)
          PopupMenuItem(
              value: 'quality:$quality',
              child: Text(
                  '${_preferences.quality == quality ? '✓ ' : ''}${quality}p')),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(enabled: false, child: Text('全屏方向')),
        for (final entry in const {
          'landscape': '横屏',
          'portrait': '竖屏',
          'system': '跟随系统',
        }.entries)
          CheckedPopupMenuItem<String>(
              value: 'orientation:${entry.key}',
              checked: _preferences.fullscreenOrientation == entry.key,
              child: Text(entry.value)),
      ];

  List<PopupMenuEntry<String>> _subtitleOptions() => [
        PopupMenuItem(
            value: 'load',
            child: ListTile(
                leading: const Icon(Icons.folder_open),
                title: Text(_subtitle?.name ?? '加载本地字幕',
                    maxLines: 2, overflow: TextOverflow.ellipsis))),
        PopupMenuItem(
            value: 'online',
            enabled: !_subtitleFetching,
            child: ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: Text(_subtitleFetching ? '正在加载在线字幕…' : '加载在线字幕',
                    maxLines: 2, overflow: TextOverflow.ellipsis))),
        PopupMenuItem(
            value: 'sites',
            enabled: !_subtitleFetching,
            child: const ListTile(
                leading: Icon(Icons.manage_search_outlined),
                title: Text('从字幕站选择字幕', maxLines: 2, overflow: TextOverflow.ellipsis))),
        if (_subtitle != null && !_subtitleTranslated)
          PopupMenuItem(
              value: 'translate',
              enabled: !_subtitleTranslating,
              child: ListTile(
                  leading: const Icon(Icons.translate),
                  title: Text(
                      _subtitleTranslating
                          ? '正在 AI 翻译字幕…'
                          : _subtitleTranslationFailed
                              ? 'AI 翻译失败，重试'
                              : 'AI 翻译字幕',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis))),
        if (_subtitle != null && _subtitleTranslated)
          const PopupMenuItem(
              enabled: false,
              value: 'translated',
              child: ListTile(
                  leading: Icon(Icons.translate),
                  title: Text('字幕已由 AI 翻译'))),
        if (_subtitle != null) ...[
          PopupMenuItem(
              value: 'offset_back',
              child: Text(
                  '提前 0.5 秒 (${_formatOffset((_subtitleOffsetMs - 500).clamp(-60000, 60000).toInt())})')),
          PopupMenuItem(
              value: 'offset_forward',
              child: Text(
                  '延后 0.5 秒 (${_formatOffset((_subtitleOffsetMs + 500).clamp(-60000, 60000).toInt())})')),
          PopupMenuItem(
              value: 'font_down', child: Text('缩小字幕 ($_subtitleFontSize)')),
          PopupMenuItem(
              value: 'font_up', child: Text('放大字幕 ($_subtitleFontSize)')),
          const PopupMenuItem(
              value: 'clear',
              child: ListTile(
                  leading: Icon(Icons.closed_caption_disabled),
                  title: Text('移除字幕'))),
        ],
      ];

  TextStyle? _videoTitleStyle(BuildContext context) {
    final theme = Theme.of(context);
    final style =
        theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge;
    return style?.copyWith(
        fontSize: 16, fontWeight: FontWeight.w600, height: 1.25);
  }

  String _formatOffset(int milliseconds) {
    final sign = milliseconds < 0 ? '-' : '+';
    return '$sign${(milliseconds.abs() / 1000).toStringAsFixed(1)} 秒';
  }

  static bool _samePicture(Map? a, Map b) =>
      a != null &&
      a['left'] == b['left'] &&
      a['top'] == b['top'] &&
      a['width'] == b['width'] &&
      a['height'] == b['height'];

  /// Visible picture band inside the WebView, reported by the page script.
  /// Falls back to the whole frame when the site has not measured it yet.
  Rect? get _pictureRect {
    final raw = _pictureSnapshot;
    if (raw is! Map) return null;
    final left = (raw['left'] as num?)?.toDouble();
    final top = (raw['top'] as num?)?.toDouble();
    final width = (raw['width'] as num?)?.toDouble();
    final height = (raw['height'] as num?)?.toDouble();
    if (left == null || top == null || width == null || height == null) {
      return null;
    }
    if (width <= 0 || height <= 0) return null;
    return Rect.fromLTWH(left, top, width, height);
  }

  /// Anchors subtitles a little above the bottom of the *visible picture*, so
  /// letterboxed embedded playback and cropped fullscreen both stay readable.
  Widget _buildSubtitleOverlay(String text) {
    final picture = _pictureRect;
    // Fullscreen transport bar slides over the picture; keep clear of it.
    // Embedded playback never hides subtitles.
    final inset = _fullscreen ? 44.0 : 44.0;
    return Positioned(
      left: picture?.left ?? 16,
      right: 16,
      top: picture == null ? null : picture.top,
      bottom: picture == null
          ? (_fullscreen ? 44 : 88)
          : (MediaQuery.of(context).size.height - picture.bottom + inset)
              .clamp(0.0, double.infinity),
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
                              key: const Key('missav-subtitle-overlay'),
                              textAlign: TextAlign.center,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: _subtitleFontSize.toDouble(),
                                  height: 1.2,
                                  shadows: const [
                                    Shadow(color: Colors.black, blurRadius: 4)
                                  ]))))))));
  }

  Widget? get _visibleSubtitleOverlay {
    if (!_ready || !_hasMedia || _error != null) return null;
    final text = _activeSubtitleText;
    // Subtitles sit above the site's transport bar, so they stay readable while
    // the controls are up — never hide them in either mode.
    return text == null ? null : _buildSubtitleOverlay(text);
  }

  Future<void> _restorePlayback(Map<String, dynamic> result, int run) async {
    final duration = (result['duration'] as num?)?.toDouble() ?? 0;
    final checkpoint = _playback?.readCheckpoint(widget.video.brief.id);
    if (checkpoint == null || !duration.isFinite || duration <= 0) {
      _resumeResolved = true;
      return;
    }
    final position =
        checkpoint.canResume() && duration * 1000 > checkpoint.positionMs
            ? checkpoint.positionMs / 1000
            : 0.0;
    await _playerCommand('seekTo', position);
    if (!_current(run)) return;
    _saveCheckpoint(position, duration, force: true);
    await _playerCommand('play');
    if (!_current(run)) return;
    _resumeResolved = true;
  }

  void _saveCheckpoint(double position, double duration, {bool force = false}) {
    final store = _playback;
    if (store == null || position < 0 || duration <= 0) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastCheckpoint) < const Duration(seconds: 10))
      return;
    _lastCheckpoint = now;
    unawaited(store
        .saveCheckpoint(widget.video.brief.id, position * 1000, duration * 1000,
            now: now, played: _playingLogged)
        .catchError((Object _) {}));
  }

  Future<void> _recordHistory() async {
    final history = HistoryManager();
    if (!_playingLogged ||
        _historyRecorded ||
        _historySaving ||
        !history.isOpen) return;
    _historySaving = true;
    try {
      await history.addHistory(
          History.fromModel(model: widget.video.brief, ep: 0, page: 0));
      _historyRecorded = true;
    } catch (error) {
      Log.warning(
          'MissAV', 'Playback history save failed: ${error.runtimeType}');
    } finally {
      _historySaving = false;
    }
  }

  Future<void> _saveCurrentProgress(InAppWebViewController controller) async {
    if (_playback == null || !_resumeResolved) return;
    try {
      final state = decodeMissAvSnapshot(await controller
          .evaluateJavascript(source: missAvReadPlaybackState)
          .timeout(const Duration(seconds: 2)));
      if (state == null) return;
      _saveCheckpoint((state['currentTime'] as num?)?.toDouble() ?? 0,
          (state['duration'] as num?)?.toDouble() ?? 0,
          force: true);
    } catch (_) {}
  }

  Future<void> _saveAndPause() async {
    final controller = _controller;
    if (controller == null) return;
    await Future.wait([_saveCurrentProgress(controller), _pause(controller)]);
  }

  void _attach(InAppWebViewController controller, int key) {
    if (!mounted ||
        key != _webviewKey ||
        _error != null ||
        !_network.available) {
      return;
    }
    _controller = controller;
    ++_generation;
    _reading = false;
    _started = DateTime.now();
    _ready = false;
    _hasMedia = false;
    _playingLogged = false;
    _playbackObserver.reset();
    _playbackInitialized = false;
    _resumeResolved = false;
    _qualityApplied = false;
    _qualities = const [];
    _subtitleTimeMs = 0;
    _subtitleReading = false;
    if (_subtitle == null) _subtitleAutoAttempted = false;
    Log.info('MissAV', 'Player attached: ${widget.video.brief.id}');
    _documentGate = MissAvDocumentGate();
    _poll?.cancel();
    _poll =
        Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_probe()));
  }

  Future<void> _probe() async {
    if (_reading || !_active || _error != null || !_network.available) return;
    final controller = _controller;
    if (controller == null) return;
    final run = _generation;
    _reading = true;
    try {
      final shared = _shared!;
      final previousVolume = shared.volume;
      final result = decodeMissAvSnapshot(await controller
          .evaluateJavascript(
              source: missAvPlayerBootstrap(
                  muted: shared.muted, volume: shared.audibleVolume))
          .timeout(const Duration(seconds: 3)));
      if (!_current(run)) return;
      if (result?['challenge'] == true || result?['widget'] == true) {
        // Verification runs inside this page; do not stack the edge button.
        CloudflareChallengeCenter.instance
            .setPageOwnedChallenge(widget.video.url, true);
        _fail(CloudflareException(widget.video.url).toString());
        return;
      }
      final document = _documentGate.inspect(result ?? {'pending': true});
      if (document == MissAvDocumentState.foreign) {
        _fail('播放器跳转到其他站点');
        return;
      }
      if (document == MissAvDocumentState.ready && result?['error'] is String) {
        _fail(result!['error'] as String);
        return;
      }
      if (document == MissAvDocumentState.ready &&
          result?['initialized'] == true) {
        final userVolume = result?['userVolume'];
        if (userVolume is num &&
            userVolume >= 0 &&
            userVolume <= 1 &&
            shared.volume == previousVolume &&
            userVolume != previousVolume) {
          setState(() => shared.saveVolume(userVolume.toDouble()));
        }
        await controller
            .evaluateJavascript(source: _missAvPlayerUi)
            .timeout(const Duration(seconds: 2));
        if (!_current(run)) return;
      }
      if (document == MissAvDocumentState.ready &&
          result?['initialized'] == true) {
        if (!_ready) {
          await _playerCommand('fullscreen', _fullscreen);
          if (!mounted || !_current(run)) return;
          final primary = Theme.of(context).colorScheme.primary.toARGB32();
          await _playerCommand('color',
              '#${(primary & 0xffffff).toRadixString(16).padLeft(6, '0')}');
          if (!_current(run)) return;
          Log.info('MissAV', 'Player initialized');
          setState(() => _ready = true);
        }
      }
      if (_ready) unawaited(_autoLoadSubtitle());
      final qualities = (result?['qualities'] as List?)
          ?.whereType<num>()
          .map((value) => value.toInt())
          .where((value) => value > 0)
          .toSet()
          .toList()
        ?..sort();
      if (qualities != null && !listEquals(_qualities, qualities)) {
        setState(() => _qualities = qualities);
      }
      if (!_hasMedia && result?['ready'] == true) {
        _hasMedia = true;
        Log.info(
            'MissAV', 'Player media ready; state=${result?['readyState']}');
      }
      final siteControls = result?['controlsVisible'] == true;
      final picture = result?['picture'];
      if (_siteControlsVisible != siteControls ||
          (picture is Map && !_samePicture(_pictureSnapshot, picture))) {
        setState(() {
          _siteControlsVisible = siteControls;
          if (picture is Map) _pictureSnapshot = picture;
        });
      }
      if (result != null && result['ready'] == true) {
        if (result['paused'] == false) {
          _acquireScreenLease();
        } else {
          _releaseScreenLease();
        }
        if (!_playbackInitialized) {
          _playbackInitialized = true;
          await _applyPreferences();
          if (!_current(run)) return;
          await _restorePlayback(result, run);
          if (!_current(run)) return;
          return;
        }
        if (!_qualityApplied && _qualities.isNotEmpty) {
          await _applyPreferences();
          if (!_current(run)) return;
        }
        if (_resumeResolved &&
            !_playingLogged &&
            _playbackObserver.observe(result)) {
          _playingLogged = true;
          Log.info('MissAV',
              'Player progressing; ${result['width']}x${result['height']}');
          _saveCheckpoint((result['currentTime'] as num).toDouble(),
              (result['duration'] as num?)?.toDouble() ?? 0,
              force: true);
        }
        if (_resumeResolved) {
          unawaited(_recordHistory());
          _saveCheckpoint((result['currentTime'] as num?)?.toDouble() ?? 0,
              (result['duration'] as num?)?.toDouble() ?? 0);
        }
      }
      _setSubtitleTime(result?['currentTime']);
      if (result?['ready'] != true) _playbackObserver.reset();
      if (!_hasMedia &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        _fail('播放源加载超时');
      }
    } catch (_) {
      if (mounted &&
          run == _generation &&
          !_hasMedia &&
          DateTime.now().difference(_started) > const Duration(seconds: 30)) {
        _fail('播放器初始化失败');
      }
    } finally {
      if (run == _generation) _reading = false;
    }
  }

  void _fail(String message) {
    ++_generation;
    _poll?.cancel();
    _releaseScreenLease();
    Log.warning('MissAV', 'Player failed: $message');
    if (CloudflareException.fromString(message) != null) {
      unawaited(_controller?.stopLoading().catchError((_) {}));
      _controller = null;
    } else {
      unawaited(_saveAndPause());
    }
    setState(() => _error = message);
  }

  void _fullscreenChanged(bool value) {
    if (!mounted || _fullscreen == value) return;
    setState(() => _fullscreen = value);
    unawaited(_playerCommand('fullscreen', value));
    _updateSystemUi(value);
  }

  void _updateSystemUi(bool value) {
    final orientations =
        !value || _preferences.fullscreenOrientation == 'system'
            ? DeviceOrientation.values
            : _preferences.fullscreenOrientation == 'portrait'
                ? [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]
                : [
                    DeviceOrientation.landscapeLeft,
                    DeviceOrientation.landscapeRight
                  ];
    _systemUi = _systemUi.then((_) async {
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        await SystemChrome.setPreferredOrientations(orientations);
      }
      await SystemChrome.setEnabledSystemUIMode(
          value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    }).catchError((_) {});
  }

  void _exitFullscreen() {
    unawaited(_controller?.evaluateJavascript(
        source: 'document.exitFullscreen?.().catch(()=>{});'));
    _fullscreenChanged(false);
  }

  void _retry() {
    if (!_network.available) return;
    Log.info('MissAV', 'Player reload requested');
    _releaseScreenLease();
    unawaited(_saveAndPause());
    ++_generation;
    _poll?.cancel();
    _cancelSubtitleWork();
    setState(() {
      _error = null;
      _ready = false;
      _hasMedia = false;
      _playingLogged = false;
      _controller = null;
      _browserPrepared = false;
      _subtitleAutoAttempted = false;
      ++_webviewKey;
    });
    unawaited(_prepareBrowser());
  }

  @override
  void dispose() {
    ++_generation;
    _poll?.cancel();
    _subtitlePoll?.cancel();
    _cancelSubtitleWork();
    unawaited(_saveAndPause());
    _releaseScreenLease();
    _network.source?.requestEpoch.removeListener(_sourceChanged);
    MissAvNetwork.sessionChanges.removeListener(_sessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_fullscreen) {
      _systemUi = _systemUi.then((_) async {
        if (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) {
          await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        }
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }).catchError((_) {});
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = _webviewKey;
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_saveAndPause());
        } else if (_fullscreen) {
          _exitFullscreen();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: _fullscreen
            ? null
            : AppBar(
                title: Text(
                    widget.video.brief.title.isEmpty
                        ? widget.video.brief.id.toUpperCase()
                        : widget.video.brief.title,
                    style: _videoTitleStyle(context),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                actions: [
                    if (_ready && _hasMedia) ...[
                      IconButton(
                          key: const Key('missav-player-speed'),
                          tooltip: '切换倍速',
                          icon: Text('${_preferences.speed}x',
                              style: const TextStyle(fontSize: 13)),
                          onPressed: _cycleSpeed),
                      IconButton(
                          key: const Key('missav-player-fullscreen'),
                          tooltip: '全屏',
                          icon: const Icon(Icons.fullscreen),
                          onPressed: () => _fullscreenChanged(true)),
                    ],
                    _moreMenu()
                  ]),
        body: SafeArea(
            top: !_fullscreen,
            bottom: !_fullscreen,
            child: Stack(children: [
              if (_network.available && _browserPrepared && _error == null)
                Positioned.fill(
                    child: AppWebview(
                  key: ValueKey(key),
                  embedded: true,
                  mainFrameNavigationOnly: true,
                  synchronousNavigationPattern:
                      MissAvParser.browserNavigationPattern(
                          videoId: widget.video.brief.id),
                  enableMediaPlayback: true,
                  initialUrl: widget.video.url,
                  userAgent: _browserUserAgent,
                  onStarted: (c) => _attach(c, key),
                  onLoadStop: (_) {
                    if (key == _webviewKey) unawaited(_probe());
                  },
                  onNavigation: (url) => MissAvParser.blocksVideoNavigation(
                      url, widget.video.brief.id),
                  onFullscreenChanged: _fullscreenChanged,
                )),
              if (_error != null)
                Positioned.fill(
                    child: NetworkError(
                        message: _error!,
                        retry: _network.available ? _retry : null,
                        withAppbar: false))
              else if (!_ready)
                const Positioned.fill(
                    child: ColoredBox(
                        color: Colors.black,
                        child: Center(child: CircularProgressIndicator()))),
              if (_visibleSubtitleOverlay case final overlay?) overlay,
              if (_fullscreen)
                Positioned(
                    top: 8,
                    right: 8,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (_ready && _hasMedia) ...[
                        IconButton(
                            key: const Key('missav-fs-rewind'),
                            tooltip: '快退 10 秒',
                            icon: const Icon(Icons.replay_10,
                                color: Colors.white),
                            onPressed: () =>
                                unawaited(_playerCommand('seek', -10.0))),
                        IconButton(
                            key: const Key('missav-fs-forward'),
                            tooltip: '快进 10 秒',
                            icon: const Icon(Icons.forward_10,
                                color: Colors.white),
                            onPressed: () =>
                                unawaited(_playerCommand('seek', 10.0))),
                        TextButton(
                            key: const Key('missav-fs-speed'),
                            onPressed: _cycleSpeed,
                            child: Text('${_preferences.speed}x',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold))),
                      ],
                      _moreMenu(fullscreen: true),
                      IconButton.filledTonal(
                          tooltip: '退出全屏',
                          onPressed: _exitFullscreen,
                          icon: const Icon(Icons.fullscreen_exit))
                    ])),
            ])),
      ),
    );
  }
}

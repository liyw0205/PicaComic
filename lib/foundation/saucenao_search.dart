import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../network/saucenao.dart';
import 'log.dart';
import 'secret_store.dart';

class SauceNaoSettingsSnapshot {
  const SauceNaoSettingsSnapshot(this.config, this.encoded,
      {this.valid = true});
  final SauceNaoConfig config;
  final String? encoded;
  final bool valid;
}

class SauceNaoSettingsStore {
  SauceNaoSettingsStore([SecretStore? store])
      : _store = store ?? SecretStoreRegistry.instance;
  final SecretStore _store;
  static final _writes = Expando<Future<void>>();

  Future<SauceNaoSettingsSnapshot> load() async {
    try {
      await _writes[_store];
      final raw = await _store.read(SauceNaoConfig.storageKey);
      try {
        return SauceNaoSettingsSnapshot(
            raw == null ? SauceNaoConfig() : SauceNaoConfig.decode(raw), raw);
      } on SauceNaoError {
        return SauceNaoSettingsSnapshot(SauceNaoConfig(), raw, valid: false);
      }
    } catch (_) {
      throw const SauceNaoError(SauceNaoFailure.settings);
    }
  }

  Future<SauceNaoSettingsSnapshot> save(
      SauceNaoSettingsSnapshot previous, SauceNaoConfig config,
      {required bool Function() isCurrent}) async {
    final next = config.encode();
    final before = _writes[_store] ?? Future<void>.value();
    final done = Completer<void>();
    _writes[_store] = done.future;
    await before;
    try {
      if (!isCurrent()) throw const SauceNaoError(SauceNaoFailure.cancelled);
      final current = await _store.read(SauceNaoConfig.storageKey);
      if (!isCurrent()) throw const SauceNaoError(SauceNaoFailure.cancelled);
      if (current != previous.encoded)
        throw const SauceNaoError(SauceNaoFailure.settings);
      try {
        await _store.write(SauceNaoConfig.storageKey, next);
      } catch (_) {
        // A backend may report an error after writing. Restore only our value.
        if (await _store.read(SauceNaoConfig.storageKey) == next) {
          if (current == null) {
            await _store.delete(SauceNaoConfig.storageKey);
          } else {
            await _store.write(SauceNaoConfig.storageKey, current);
          }
        }
        throw const SauceNaoError(SauceNaoFailure.settings);
      }
      return SauceNaoSettingsSnapshot(config, next);
    } on SauceNaoError {
      rethrow;
    } catch (_) {
      throw const SauceNaoError(SauceNaoFailure.settings);
    } finally {
      done.complete();
    }
  }
}

enum SauceNaoSearchPhase { idle, searching, results, failed, stopped }

class SauceNaoSearchController extends ChangeNotifier {
  SauceNaoSearchController(
      {SauceNaoClient? client, SauceNaoSettingsStore? settings})
      : _client = client ?? SauceNaoClient(),
        _ownsClient = client == null,
        _settings = settings ?? SauceNaoSettingsStore();
  final SauceNaoClient _client;
  final SauceNaoSettingsStore _settings;
  final bool _ownsClient;
  bool _disposed = false;
  int _generation = 0;
  CancelToken? _token;
  SauceNaoSettingsSnapshot? _snapshot;
  SauceNaoInput? input;
  SauceNaoSearchPhase phase = SauceNaoSearchPhase.idle;
  List<SauceNaoResult> results = const [];
  SauceNaoError? error, settingsError;
  double? uploadProgress;
  bool settingsBusy = false;
  final _thumbnails = <Uri, Future<Uint8List?>>{};
  final _thumbnailTokens = <CancelToken>{};
  final _thumbnailLanes = List.generate(2, (_) => Future<void>.value());
  int _thumbnailLane = 0;

  SauceNaoConfig get config => _snapshot?.config ?? SauceNaoConfig();
  bool get settingsReady => _snapshot?.valid == true;
  bool get searching => phase == SauceNaoSearchPhase.searching;
  int get resultGeneration => _generation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> loadSettings() async {
    if (_disposed || settingsBusy) return;
    settingsBusy = true;
    settingsError = null;
    _notify();
    try {
      final value = await _settings.load();
      if (!_disposed) {
        if (_snapshot != null &&
            (_snapshot!.encoded != value.encoded ||
                _snapshot!.valid != value.valid)) {
          cancel();
        }
        _snapshot = value.valid
            ? value
            : SauceNaoSettingsSnapshot(config, value.encoded, valid: false);
        if (!value.valid)
          settingsError = const SauceNaoError(SauceNaoFailure.settings);
      }
    } catch (_) {
      if (!_disposed)
        settingsError = const SauceNaoError(SauceNaoFailure.settings);
    } finally {
      settingsBusy = false;
      _notify();
    }
  }

  Future<bool> saveConfig(SauceNaoConfig value) async {
    if (_disposed || settingsBusy || _snapshot == null) return false;
    settingsBusy = true;
    settingsError = null;
    _notify();
    try {
      final saved =
          await _settings.save(_snapshot!, value, isCurrent: () => !_disposed);
      if (_disposed) return false;
      _snapshot = saved;
      cancel();
      return true;
    } catch (_) {
      if (!_disposed)
        settingsError = const SauceNaoError(SauceNaoFailure.settings);
      return false;
    } finally {
      settingsBusy = false;
      _notify();
    }
  }

  void setInput(SauceNaoInput? value) {
    if (_disposed) return;
    cancel();
    input = value;
    _notify();
  }

  void cancel({bool stopped = false}) {
    _generation++;
    _token?.cancel();
    _token = null;
    for (final token in _thumbnailTokens) {
      token.cancel();
    }
    _thumbnails.clear();
    results = const [];
    error = null;
    uploadProgress = null;
    phase = stopped ? SauceNaoSearchPhase.stopped : SauceNaoSearchPhase.idle;
    _notify();
  }

  Future<Uint8List?> thumbnail(Uri uri, {bool retry = false}) {
    if (_disposed ||
        phase != SauceNaoSearchPhase.results ||
        !results.any((result) => result.thumbnail == uri)) {
      return Future.value();
    }
    if (retry) _thumbnails.remove(uri);
    return _thumbnails.putIfAbsent(uri, () => _loadThumbnail(uri));
  }

  Future<Uint8List?> _loadThumbnail(Uri uri) async {
    final generation = _generation;
    final token = CancelToken();
    _thumbnailTokens.add(token);
    final lane = _thumbnailLane++ % _thumbnailLanes.length;
    final before = _thumbnailLanes[lane];
    final done = Completer<void>();
    _thumbnailLanes[lane] = done.future;
    bool current() =>
        !_disposed && generation == _generation && !token.isCancelled;
    try {
      await before;
      if (!current()) return null;
      final bytes = await _client.thumbnail(uri, token);
      return current() ? bytes : null;
    } catch (cause) {
      if (current()) {
        final error = cause is SauceNaoError
            ? cause
            : const SauceNaoError(SauceNaoFailure.network);
        LogManager.addLog(
            LogLevel.warning, 'SauceNAO thumbnail', error.toString());
      }
      return null;
    } finally {
      _thumbnailTokens.remove(token);
      done.complete();
    }
  }

  Future<void> search() async {
    if (_disposed || searching || settingsBusy) return;
    final selected = input;
    if (selected == null || !settingsReady) {
      error = SauceNaoError(selected == null
          ? SauceNaoFailure.invalidInput
          : SauceNaoFailure.settings);
      phase = SauceNaoSearchPhase.failed;
      _notify();
      return;
    }
    cancel();
    final generation = _generation;
    final token = _token = CancelToken();
    final snapshot = config;
    phase = SauceNaoSearchPhase.searching;
    _notify();
    bool current() =>
        !_disposed && _generation == generation && identical(_token, token);
    try {
      final value = await _client.search(selected, snapshot, token,
          onSendProgress: (sent, total) {
        if (current()) {
          uploadProgress =
              total > 0 ? (sent / total).clamp(0, 1).toDouble() : null;
          _notify();
        }
      });
      if (current()) {
        results = value;
        phase = SauceNaoSearchPhase.results;
      }
    } catch (cause) {
      if (current()) {
        error = cause is SauceNaoError
            ? cause
            : const SauceNaoError(SauceNaoFailure.network);
        phase = error!.failure == SauceNaoFailure.cancelled
            ? SauceNaoSearchPhase.stopped
            : SauceNaoSearchPhase.failed;
        if (error!.failure != SauceNaoFailure.cancelled) {
          LogManager.addLog(LogLevel.warning, 'SauceNAO', error.toString());
        }
      }
    } finally {
      if (current()) {
        _token = null;
        uploadProgress = null;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}

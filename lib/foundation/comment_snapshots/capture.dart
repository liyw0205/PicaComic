import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

import '../../comic_source/comic_source.dart';
import '../../network/cookie_jar.dart';
import '../../network/jm_network/jm_network.dart';
import '../../network/network_logging.dart';
import '../log.dart';
import 'settings.dart';
import 'store.dart';

// These values only guard in-flight results in memory; they are never saved.
String _session(ComicSource? source, String key) {
  final domains = switch (key) {
    'ehentai' => ['https://e-hentai.org', 'https://exhentai.org'],
    'nhentai' => ['https://nhentai.net'],
    _ => <String>[],
  };
  const names = {
    'ipb_member_id',
    'ipb_pass_hash',
    'sessionid',
    'access_token',
    'refresh_token',
    'api_key',
    'authorization',
    'igneous',
  };
  final cookies = <String>[];
  for (final domain in domains) {
    for (final cookie in SingleInstanceCookieJar.instance
            ?.loadForRequest(Uri.parse(domain)) ??
        const []) {
      if (names.contains(cookie.name)) {
        cookies.add('$domain:${cookie.name}:${cookie.value}');
      }
    }
  }
  cookies.sort();
  String fingerprint(Object? value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();
  return jsonEncode([
    if (source?.data['account'] != null) fingerprint(source!.data['account']),
    if (source?.data['token'] != null) fingerprint(source!.data['token']),
    if (cookies.isNotEmpty) fingerprint(cookies),
  ]);
}

class CommentSnapshotCapture {
  CommentSnapshotCapture({CommentSnapshotStore? store}) : _store = store;
  final CommentSnapshotStore? _store;
  CommentSnapshotWriter? _writer;
  Object? _run;
  CommentSnapshotStore? _activeStore;
  ModalRoute<dynamic>? _route;
  bool _routePopped = false;

  void bindRoute(ModalRoute<dynamic>? route) {
    if (identical(_route, route)) return;
    _route = route;
    _routePopped = false;
    route?.popped.then((_) {
      if (identical(_route, route)) {
        _routePopped = true;
        cancel();
      }
    });
  }

  Object start(CommentSnapshotScope scope,
      {required bool Function() isCurrent,
      String? title,
      String? chapterTitle,
      bool automatic = true}) {
    cancel();
    final run = _run = Object();
    if (automatic && !CommentSnapshotSettings.enabled || !isCurrent())
      return run;
    try {
      final source = ComicSource.find(scope.source);
      final session = _session(source, scope.source);
      final jmNetwork = scope.source == 'jm' ? JmNetwork() : null;
      final jmSessionGeneration = jmNetwork?.commentSessionGeneration;
      final generation = CommentSnapshotSettings.generation;
      final settingsOwner = CommentSnapshotSettings.owner;
      final store = _activeStore = _store ?? CommentSnapshotStore.instance;
      _writer = store.begin(scope,
          title: title ?? scope.comicId,
          sourceName: source?.name ?? scope.source,
          chapterTitle: chapterTitle,
          isCurrent: () =>
              identical(run, _run) &&
              !_routePopped &&
              _route?.isActive != false &&
              isCurrent() &&
              (!automatic || CommentSnapshotSettings.enabled) &&
              generation == CommentSnapshotSettings.generation &&
              identical(settingsOwner, CommentSnapshotSettings.owner) &&
              identical(ComicSource.find(scope.source), source) &&
              (jmNetwork == null ||
                  identical(JmNetwork.cache, jmNetwork) &&
                      jmNetwork.commentSessionGeneration ==
                          jmSessionGeneration) &&
              _session(source, scope.source) == session);
    } catch (error) {
      Log.warning('CommentSnapshots', safeNetworkError(error));
    }
    return run;
  }

  Future<CommentSnapshotSaveResult?> save<T>(Object run, int page,
      Iterable<T> comments, SavedComment Function(T) adapt,
      {int? maxPage, bool endReached = false}) async {
    final writer = _writer;
    if (!accepts(run) || writer == null) return CommentSnapshotSaveResult.stale;
    try {
      return await _activeStore!.savePage(
          writer,
          CommentSnapshotPage(page, comments.map(adapt),
              maxPage: maxPage, endReached: endReached));
    } catch (error) {
      // Persistence is optional and must not turn a successful online page into an error.
      Log.warning('CommentSnapshots', safeNetworkError(error));
      return null;
    }
  }

  Object? get run => _run;

  bool accepts(Object run) =>
      identical(run, _run) &&
      _writer != null &&
      (_writer!.isCurrent?.call() ?? true);

  void cancel() {
    final writer = _writer;
    if (writer != null) _activeStore?.cancel(writer);
    _writer = null;
    _activeStore = null;
    _run = null;
  }
}

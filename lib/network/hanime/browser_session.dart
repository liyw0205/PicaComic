import 'dart:async';

import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';

typedef HanimeBrowserLoader = Future<Res<String>> Function(Uri, CancelToken);
typedef HanimeBrowserSaver = Future<Res<bool>> Function(
    String id, bool saved, CancelToken token);
typedef HanimeBrowserSubscriber = Future<Res<bool>> Function(
    String videoId, String artistId, bool subscribed, CancelToken token);

class HanimeBrowserConnection {
  HanimeBrowserConnection(
      {required this.source,
      required this.isCurrent,
      required this.load,
      this.setSaved,
      this.setSubscribed});
  final ComicSource source;
  final bool Function() isCurrent;
  final HanimeBrowserLoader load;
  final HanimeBrowserSaver? setSaved;
  final HanimeBrowserSubscriber? setSubscribed;
}

/// Only mounted browser hosts own controllers; queued work cannot revive them.
class HanimeBrowserSessions {
  static final shared = HanimeBrowserSessions();
  final _connections = <Object, HanimeBrowserConnection>{};

  void attach(Object owner, HanimeBrowserConnection connection) {
    _connections.remove(owner);
    _connections[owner] = connection;
  }

  void detach(Object owner) => _connections.remove(owner);

  HanimeBrowserConnection? forSource(ComicSource source) {
    for (final entry in _connections.entries.toList().reversed) {
      if (!entry.value.isCurrent()) {
        _connections.remove(entry.key);
      } else if (identical(entry.value.source, source)) {
        return entry.value;
      }
    }
    return null;
  }
}

/// Keep every suite of page requests intact in one WebView navigation at a time.
class HanimeBrowserQueue {
  Future<void> _tail = Future<void>.value();
  bool _closed = false;
  final _closedResult = Completer<void>();

  Future<Res<String>> load(
          Uri uri, CancelToken token, HanimeBrowserLoader navigate) =>
      run(token, () => navigate(uri, token));

  Future<Res<T>> run<T>(CancelToken token, Future<Res<T>> Function() request) {
    final cancelled =
        token.whenCancel.then<Res<T>>((_) => const Res.error('Cancelled'));
    final closed =
        _closedResult.future.then<Res<T>>((_) => const Res.error('Cancelled'));
    final operation = _tail.then((_) async {
      if (_closed || token.isCancelled) {
        return Res<T>.error('Cancelled');
      }
      return Future.any([
        request(),
        cancelled,
        closed,
      ]);
    });
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return Future.any([operation, cancelled, closed]);
  }

  void close() {
    _closed = true;
    if (!_closedResult.isCompleted) {
      _closedResult.complete();
    }
  }
}

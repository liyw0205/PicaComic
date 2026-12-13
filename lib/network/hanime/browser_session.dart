import 'dart:async';

import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';

typedef HanimeBrowserLoader = Future<Res<String>> Function(Uri, CancelToken);

class HanimeBrowserConnection {
  HanimeBrowserConnection(
      {required this.source, required this.isCurrent, required this.load});
  final ComicSource source;
  final bool Function() isCurrent;
  final HanimeBrowserLoader load;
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
  final _closedResult = Completer<Res<String>>();

  Future<Res<String>> load(
      Uri uri, CancelToken token, HanimeBrowserLoader navigate) {
    final cancelled =
        token.whenCancel.then<Res<String>>((_) => const Res.error('Cancelled'));
    final operation = _tail.then((_) async {
      if (_closed || token.isCancelled) {
        return const Res<String>.error('Cancelled');
      }
      return Future.any([
        navigate(uri, token),
        cancelled,
        _closedResult.future,
      ]);
    });
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return Future.any([operation, cancelled, _closedResult.future]);
  }

  void close() {
    _closed = true;
    if (!_closedResult.isCompleted) {
      _closedResult.complete(const Res.error('Cancelled'));
    }
  }
}

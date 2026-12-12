import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/comic_source.dart';

class MissAvBrowserRequest {
  const MissAvBrowserRequest(
      {required this.url,
      required this.method,
      required this.headers,
      required this.cancelToken,
      required this.timeout,
      this.data,
      this.form = false});
  final String url, method;
  final Map<String, String> headers;
  final Object? data;
  final bool form;
  final CancelToken cancelToken;
  final Duration timeout;
}

class MissAvBrowserResponse {
  const MissAvBrowserResponse(
      {required this.url,
      required this.status,
      required this.body,
      this.challenge = false});
  final String url, body;
  final int status;
  final bool challenge;
}

class MissAvBrowserConnection {
  const MissAvBrowserConnection(
      {required this.owner,
      required this.source,
      required this.isCurrent,
      required this.fetch,
      this.invalidate});
  final Object owner;
  final ComicSource source;
  final bool Function() isCurrent;
  final Future<MissAvBrowserResponse> Function(MissAvBrowserRequest) fetch;
  final Future<void> Function()? invalidate;
}

/// Reuse a mounted, received first-party document, never a saved controller.
class MissAvBrowserSessions {
  static final shared = MissAvBrowserSessions();
  final _connections = <Object, MissAvBrowserConnection>{};

  void attach(MissAvBrowserConnection connection) {
    _connections.remove(connection.owner);
    _connections[connection.owner] = connection;
  }

  void detach(Object owner) => _connections.remove(owner);

  Future<void> invalidateSource(ComicSource source) async {
    final removed = _connections.values
        .where((connection) => identical(connection.source, source))
        .toList();
    for (final connection in removed) {
      _connections.remove(connection.owner);
    }
    for (final connection in removed) {
      await connection.invalidate?.call();
    }
  }

  MissAvBrowserConnection? forSource(ComicSource source) {
    for (final connection in _connections.values.toList().reversed) {
      if (!connection.isCurrent()) {
        _connections.remove(connection.owner);
      } else if (identical(connection.source, source)) {
        return connection;
      }
    }
    return null;
  }
}

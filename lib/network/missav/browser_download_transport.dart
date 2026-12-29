import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'models.dart';

/// Transport that issues HLS requests from inside a browser page so Cloudflare
/// and surrit's WAF see a genuine Chrome WebView TLS fingerprint, cookies and UA.
abstract interface class MissAvDownloadTransport {
  /// Bytes received so far for the currently active fetch (in-memory counter).
  int get receivedBytes;
  Future<String> fetchText(Uri url, {CancelToken? cancelToken});
  Future<Uint8List> fetchBytes(Uri url, {CancelToken? cancelToken});
  Future<void> dispose();
}

class WebViewMissAvDownloadTransport implements MissAvDownloadTransport {
  WebViewMissAvDownloadTransport(
      {required this.pageUrl, this.userAgent, HeadlessInAppWebView? headless})
      : _headless = headless;

  final String pageUrl;
  final String? userAgent;
  HeadlessInAppWebView? _headless;
  InAppWebViewController? _controller;
  Future<void>? _ready;
  int _requestSeq = 0;
  bool _disposed = false;
  int _receivedBytes = 0;

  @override
  int get receivedBytes => _receivedBytes;

  Future<void> _ensureReady(CancelToken? token) {
    if (_disposed) {
      return Future.error(StateError('Download transport disposed'));
    }
    return _ready ??= () async {
      final readyCompleter = Completer<void>();
      final headless = _headless ??
          HeadlessInAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(pageUrl)),
            initialSettings: InAppWebViewSettings(
              userAgent: userAgent,
              javaScriptEnabled: true,
              mediaPlaybackRequiresUserGesture: true,
              thirdPartyCookiesEnabled: true,
            ),
            onWebViewCreated: (controller) {
              _controller = controller;
            },
            onLoadStop: (controller, url) {
              if (!readyCompleter.isCompleted) {
                readyCompleter.complete();
              }
            },
            onReceivedError: (controller, request, error) {
              if (request.isForMainFrame == true &&
                  !readyCompleter.isCompleted) {
                readyCompleter.completeError(StateError(
                    'Browser download page failed: ${error.description}'));
              }
            },
          );
      _headless = headless;
      unawaited(headless.run().catchError((Object error) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(error);
        }
      }));
      await readyCompleter.future.timeout(const Duration(seconds: 25),
          onTimeout: () {
        throw TimeoutException('Browser download page load timeout');
      });
      if (token?.isCancelled == true || _disposed) {
        throw DioException(
            requestOptions: RequestOptions(path: pageUrl),
            type: DioExceptionType.cancel);
      }
      // Verify the document origin is the MissAV site so cross-site fetch()
      // automatically carries Origin: https://missav.ai (never 'null').
      final controller = _controller;
      if (controller != null) {
        final originOk = await controller.evaluateJavascript(
                source: "location.origin === 'https://missav.ai'") ==
            true;
        if (!originOk && !_disposed) {
          await controller.loadUrl(
              urlRequest: URLRequest(url: WebUri(pageUrl)));
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
      // Stop site HLS autoplay so background media requests don't compete with
      // the download fetches running on this page.
      try {
        await controller?.evaluateJavascript(source: '''
          try { window.hls?.destroy?.(); } catch (_) {}
          document.querySelectorAll('video').forEach(v => { try { v.pause(); v.removeAttribute('src'); } catch (_) {} });
        ''');
      } catch (_) {}
      Log.info('MissAV', 'Browser download transport ready');
    }();
  }

  Future<Map<String, dynamic>> _fetch(Uri url, bool binary, CancelToken? token,
      {String credentials = 'omit'}) async {
    await _ensureReady(token);
    _receivedBytes = 0;
    final controller = _controller;
    if (controller == null || _disposed) {
      throw StateError('Browser download controller unavailable');
    }
    final id = ++_requestSeq;
    var completed = false;
    Timer? progressTimer;
    if (token != null) {
      unawaited(token.whenCancel.then((_) {
        if (completed) return;
        unawaited(controller.evaluateJavascript(source: '''
          window.__picaMissAvDlAbort?.get($id)?.abort();
        ''').catchError((_) => null));
      }));
    }
    try {
      progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (completed) return;
        unawaited(controller
            .evaluateJavascript(source: 'window.__picaMissAvDlReceived || 0')
            .then((v) {
          if (!completed && v is num) _receivedBytes = v.toInt();
        }).catchError((_) {}));
      });
      final result = await controller.callAsyncJavaScript(functionBody: '''
        const abort = new AbortController();
        window.__picaMissAvDlReceived = 0;
        window.__picaMissAvDlAbort = window.__picaMissAvDlAbort || new Map();
        window.__picaMissAvDlAbort.set(id, abort);
        const timer = setTimeout(() => abort.abort(), timeoutMs);
        try {
          const res = await fetch(url, {
            method: 'GET',
            mode: 'cors',
            credentials: credentials,
            cache: 'no-store',
            signal: abort.signal,
            headers: { 'Accept': '*/*' }
          });
          const type = res.headers.get('content-type') || '';
          if (!res.ok) {
            return { ok: false, status: res.status, type: type, body: await res.text() };
          }
          if (binary) {
            const reader = res.body?.getReader();
            let buf;
            if (reader) {
              const parts = [];
              let total = 0;
              while (true) {
                const item = await reader.read();
                if (item.done) break;
                parts.push(item.value);
                total += item.value.length;
                window.__picaMissAvDlReceived += item.value.length;
              }
              buf = new Uint8Array(total);
              let pos = 0;
              for (const part of parts) { buf.set(part, pos); pos += part.length; }
            } else {
              buf = new Uint8Array(await res.arrayBuffer());
            }
            let out = '';
            const chunk = 0x8000;
            for (let i = 0; i < buf.length; i += chunk) {
              out += String.fromCharCode.apply(null, buf.subarray(i, i + chunk));
            }
            return { ok: true, status: res.status, type: type, b64: btoa(out) };
          }
          return { ok: true, status: res.status, type: type, text: await res.text() };
        } catch (e) {
          return { ok: false, status: 0, error: String(e) };
        } finally {
          clearTimeout(timer);
          window.__picaMissAvDlAbort.delete(id);
        }
      ''', arguments: {
        'url': url.toString(),
        'binary': binary,
        'credentials': credentials,
        'id': id,
        'timeoutMs': 45000,
      }).timeout(const Duration(seconds: 50));
      final value = result?.value;
      if (value is! Map) {
        throw StateError('Invalid browser download response');
      }
      final map = value.map((key, v) => MapEntry('$key', v));
      if (map['ok'] != true) {
        final status = (map['status'] as num?)?.toInt() ?? 0;
        throw DioException(
            requestOptions: RequestOptions(path: url.toString()),
            response: Response(
                requestOptions: RequestOptions(path: url.toString()),
                statusCode: status == 0 ? null : status,
                data: map['body'] as String?),
            type: status == 0
                ? DioExceptionType.connectionError
                : DioExceptionType.badResponse);
      }
      return map;
    } finally {
      completed = true;
      progressTimer?.cancel();
    }
  }

  @override
  Future<String> fetchText(Uri url, {CancelToken? cancelToken}) async {
    return _trackDownload(url, () => _fetchTextOnce(url, cancelToken));
  }

  Future<String> _fetchTextOnce(Uri url, CancelToken? cancelToken) async {
    try {
      final res = await _fetch(url, false, cancelToken);
      final text = res['text'] as String? ?? '';
      if (text.contains('/cdn-cgi/challenge-platform/') ||
          text.contains('cf-chl-')) {
        throw DioException(
            requestOptions: RequestOptions(path: url.toString()),
            response: Response(
                requestOptions: RequestOptions(path: url.toString()),
                statusCode: 403),
            type: DioExceptionType.badResponse);
      }
      return text;
    } on DioException catch (e) {
      if (e.response?.statusCode != 403 || cancelToken?.isCancelled == true)
        rethrow;
      final retry =
          await _fetch(url, false, cancelToken, credentials: 'include');
      return retry['text'] as String? ?? '';
    }
  }

  @override
  Future<Uint8List> fetchBytes(Uri url, {CancelToken? cancelToken}) async {
    return _trackDownload(url, () => _fetchBytesOnce(url, cancelToken));
  }

  Future<Uint8List> _fetchBytesOnce(Uri url, CancelToken? cancelToken) async {
    Map<String, dynamic> res;
    try {
      res = await _fetch(url, true, cancelToken);
    } on DioException catch (e) {
      if (e.response?.statusCode != 403 || cancelToken?.isCancelled == true)
        rethrow;
      res = await _fetch(url, true, cancelToken, credentials: 'include');
    }
    final b64 = res['b64'] as String? ?? '';
    if (b64.isEmpty) throw const FormatException('Empty browser segment');
    return base64Decode(b64);
  }

  Future<T> _trackDownload<T>(Uri url, Future<T> Function() action) async {
    final watch = Stopwatch()..start();
    final policy = SourceNetworkPolicy.instance;
    var outcome = SourceRequestOutcome.network;
    try {
      final value = await action();
      outcome = SourceRequestOutcome.success;
      return value;
    } on DioException catch (error) {
      outcome = error.type == DioExceptionType.cancel
          ? SourceRequestOutcome.cancelled
          : error.response?.statusCode != null
              ? policy.outcomeForStatus(error.response!.statusCode!)
              : policy.outcomeForError(error);
      rethrow;
    } on FormatException {
      outcome = SourceRequestOutcome.parse;
      rethrow;
    } catch (error) {
      outcome = policy.outcomeForError(error);
      rethrow;
    } finally {
      policy.recordRequest(
        sourceKey: missavKey,
        category: url.path.toLowerCase().endsWith('.m3u8')
            ? SourceRequestCategory.play
            : SourceRequestCategory.download,
        transport: SourceRequestTransport.headless,
        fallbackChain: const [SourceRequestTransport.headless],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final headless = _headless;
    _headless = null;
    _controller = null;
    if (headless != null) {
      try {
        await headless.dispose().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }
}

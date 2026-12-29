import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'browser_scripts.dart';
import 'missav_network.dart';
import 'parser.dart';
import 'hls.dart';
import 'models.dart';

Future<String> resolveMissAvMedia(
    MissAvNetwork network, String url, CancelToken token) async {
  final watch = Stopwatch()..start();
  final sourceKey = network.source?.key ?? missavKey;
  var outcome = SourceRequestOutcome.network;
  try {
    final media = await _resolveMissAvMediaOnce(network, url, token);
    outcome = SourceRequestOutcome.success;
    return media;
  } on CloudflareException {
    outcome = SourceRequestOutcome.challenge;
    rethrow;
  } on TimeoutException {
    outcome = SourceRequestOutcome.timeout;
    rethrow;
  } catch (error) {
    if (token.isCancelled || error is StateError) {
      outcome = SourceRequestOutcome.cancelled;
    }
    rethrow;
  } finally {
    SourceNetworkPolicy.instance.recordRequest(
      sourceKey: sourceKey,
      category: SourceRequestCategory.play,
      transport: SourceRequestTransport.headless,
      fallbackChain: const [SourceRequestTransport.headless],
      outcome: outcome,
      duration: watch.elapsed,
    );
  }
}

Future<String> _resolveMissAvMediaOnce(
    MissAvNetwork network, String url, CancelToken token) async {
  if (token.isCancelled || !network.available)
    throw StateError('Request cancelled or source changed');
  if (network.source != null && !token.isCancelled) {
    final connection = network.browserSessions?.forSource(network.source!);
    final id = MissAvParser.idOf(url);
    if (id != null && connection?.readMedia != null) {
      final existing = await connection!.readMedia!(id);
      if (existing != null &&
          connection.isCurrent() &&
          network.available &&
          !token.isCancelled) {
        return hlsUrl(Uri.parse(url), existing).toString();
      }
    }
  }
  final userAgent = await network.browserUserAgent();
  if (token.isCancelled || !network.available)
    throw StateError('Request cancelled or source changed');
  final result = Completer<String>();
  Timer? poll;
  var reading = false;
  final gate = MissAvDocumentGate();
  InAppWebViewController? controller;
  Future<void> read() async {
    if (reading || result.isCompleted || controller == null) return;
    reading = true;
    try {
      final snapshot = decodeMissAvSnapshot(await controller!
          .evaluateJavascript(source: missAvMediaSnapshot)
          .timeout(const Duration(seconds: 3)));
      if (result.isCompleted) return;
      final state = gate.inspect(snapshot ?? {'pending': true});
      if (state == MissAvDocumentState.challenge) {
        result.completeError(CloudflareException(url));
      } else if (snapshot?['error'] is String) {
        result.completeError(StateError('Media page unavailable'));
      } else if (state == MissAvDocumentState.ready &&
          snapshot?['url'] is String &&
          snapshot?['widget'] != true) {
        result.complete(snapshot!['url'] as String);
      }
    } catch (_) {
      // The document may be navigating between challenge and content.
    } finally {
      reading = false;
    }
  }

  final browser = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: InAppWebViewSettings(
          userAgent: userAgent,
          mediaPlaybackRequiresUserGesture: true,
          javaScriptCanOpenWindowsAutomatically: false),
      onWebViewCreated: (value) {
        controller = value;
        poll = Timer.periodic(
            const Duration(seconds: 1), (_) => unawaited(read()));
      },
      onLoadStop: (_, __) => unawaited(read()));
  try {
    // Attach both error handlers before platform callbacks or cancellation run.
    final execution = Future.wait<Object?>([
      Future<void>.sync(browser.run).timeout(const Duration(seconds: 25)),
      result.future.timeout(const Duration(seconds: 25)),
    ], eagerError: true);
    unawaited(token.whenCancel.then((_) {
      if (!result.isCompleted)
        result.completeError(StateError('Request cancelled'));
    }));
    final media = (await execution)[1] as String;
    if (!network.available || token.isCancelled)
      throw StateError('Source changed');
    return media;
  } finally {
    poll?.cancel();
    await browser.dispose();
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/iwara/models.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_coordinator.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';

class IwaraBrowserResult {
  const IwaraBrowserResult(
      {this.body, this.challenge = false, this.budgetBusy = false});

  final String? body;
  final bool challenge;
  final bool budgetBusy;
}

const _snapshotScript = r'''
(() => {
  const body = document.body;
  const text = (document.querySelector('pre')?.textContent || body?.innerText || body?.textContent || '').trim();
  const title = (document.title || '').trim();
  const contentType = (document.contentType || '').toLowerCase();
  const nav = performance.getEntriesByType('navigation')[0];
  const status = nav ? nav.responseStatus : undefined;
  const challenge = /^(?:Just a moment|请稍候|請稍候)/i.test(title) ||
    !!document.querySelector(
      '#challenge-form, #challenge-running, #cf-browser-verification, #challenge-stage'
    ) ||
    (status >= 400 &&
      /cf-chl-|_cf_chl_opt|\/cdn-cgi\/challenge-platform\/|orchestrate\/chl_page/i.test(text));
  return JSON.stringify({
    url: location.href,
    title,
    contentType,
    status,
    text: text.slice(0, 2000000),
    challenge
  });
})()
''';

Map<String, dynamic>? decodeIwaraSnapshot(Object? value) {
  Object? decoded = value;
  for (var i = 0; i < 2 && decoded is String; i++) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  final map = Map<String, dynamic>.from(decoded);
  if (map['text'] is! String || map['contentType'] is! String) return null;
  return map;
}

/// Extracts an API JSON document that Cloudflare let through.
///
/// Some Iwara responses report `cf-mitigated: challenge` on the raw HTTP
/// request while the browser WebView renders the normal JSON without any
/// interactive challenge or clearance cookie. Reading the rendered document
/// directly avoids a verification page that has nothing to verify.
class IwaraBrowserDocument {
  const IwaraBrowserDocument._();

  static bool isJsonBody(String text) {
    final value = text.trim();
    if (value.isEmpty) return false;
    if (!value.startsWith('{') && !value.startsWith('[')) return false;
    try {
      jsonDecode(value);
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool isUsable(IwaraBrowserResult result) =>
      !result.challenge &&
      result.body != null &&
      isJsonBody(result.body!);

  static bool isChallenge(Map<String, dynamic> snapshot) =>
      snapshot['challenge'] == true;

  static Future<IwaraBrowserResult> fetch({
    required Uri uri,
    required String userAgent,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 25),
    int sessionRevision = 0,
    bool Function()? stillValid,
  }) async {
    final watch = Stopwatch()..start();
    var outcome = SourceRequestOutcome.network;
    try {
      final budgeted = await SourceHeadlessBudget.shared.tryRun(
        sessionRevision,
        () => _fetchOnce(
          uri: uri,
          userAgent: userAgent,
          cancelToken: cancelToken,
          timeout: timeout,
        ),
        stillValid: () =>
            cancelToken?.isCancelled != true && (stillValid?.call() ?? true),
      );
      if (budgeted == null) {
        outcome = SourceRequestOutcome.rateLimited;
        return const IwaraBrowserResult(budgetBusy: true);
      }
      final result = budgeted;
      if (cancelToken?.isCancelled == true) {
        outcome = SourceRequestOutcome.cancelled;
      } else if (result.challenge) {
        outcome = SourceRequestOutcome.challenge;
      } else if (result.body != null) {
        outcome = SourceRequestOutcome.success;
      } else {
        outcome = SourceRequestOutcome.timeout;
      }
      return result;
    } catch (_) {
      outcome = SourceRequestOutcome.network;
      rethrow;
    } finally {
      SourceNetworkPolicy.instance.recordRequest(
        sourceKey: iwaraKey,
        category: inferSourceRequestCategory('GET', uri.path),
        transport: SourceRequestTransport.headless,
        fallbackChain: const [
          SourceRequestTransport.dio,
          SourceRequestTransport.headless,
        ],
        outcome: outcome,
        duration: watch.elapsed,
      );
    }
  }

  static Future<IwaraBrowserResult> _fetchOnce({
    required Uri uri,
    required String userAgent,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final result = Completer<IwaraBrowserResult>();
    InAppWebViewController? controller;
    HeadlessInAppWebView? browser;
    Timer? poll;
    Timer? deadline;
    var reading = false;
    var sawChallenge = false;
    var cancelled = false;

    Future<void> inspect() async {
      if (reading || result.isCompleted || controller == null) return;
      reading = true;
      try {
        final value = await controller!
            .evaluateJavascript(source: _snapshotScript)
            .timeout(const Duration(seconds: 2));
        final snapshot = decodeIwaraSnapshot(value);
        if (snapshot == null || result.isCompleted) return;
        sawChallenge = isChallenge(snapshot);
        if (sawChallenge) {
          return;
        }
        final text = snapshot['text'] as String;
        if (isUsable(IwaraBrowserResult(
            body: text, challenge: snapshot['challenge'] == true))) {
          result.complete(IwaraBrowserResult(body: text));
        }
      } catch (_) {
        // Navigating documents can reject evaluation briefly.
      } finally {
        reading = false;
      }
    }

    void finishWith(IwaraBrowserResult value) {
      if (!result.isCompleted) result.complete(value);
    }

    void cancelFetch() {
      if (cancelled) return;
      cancelled = true;
      finishWith(const IwaraBrowserResult());
    }

    browser = HeadlessInAppWebView(
      // A top-level WebView navigation must look like a normal browser
      // navigation. Forwarding Dio's Origin/X-Site/Accept headers makes
      // Cloudflare treat it as a suspicious XHR and serve a challenge, while
      // the same URL opened normally renders the JSON document.
      initialUrlRequest: URLRequest(url: WebUri(uri.toString())),
      initialSettings: InAppWebViewSettings(
        userAgent: userAgent,
        sharedCookiesEnabled: true,
        thirdPartyCookiesEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
      ),
      onWebViewCreated: (value) {
        controller = value;
        poll = Timer.periodic(
            const Duration(milliseconds: 500), (_) => unawaited(inspect()));
      },
      onLoadStop: (_, __) {
        Log.info('Iwara', 'WebView load-stop ${uri.path}');
        unawaited(inspect());
      },
      onReceivedError: (_, request, error) {
        Log.warning('Iwara',
            'WebView error ${uri.path}: ${error.description}');
      },
    );

    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) => cancelFetch()));
    }
    try {
      final running = Future<void>.sync(browser.run);
      deadline = Timer(timeout, () {
        Log.warning('Iwara', 'WebView fetch timed out for ${uri.path}');
        finishWith(IwaraBrowserResult(
            body: null, challenge: sawChallenge && !cancelled));
      });
      await Future.any<void>([
        running.catchError((Object _) {}),
        result.future.then<void>((_) {}),
      ]);
      if (result.isCompleted) return result.future;
      final value = await result.future.timeout(timeout);
      return value;
    } catch (error) {
      Log.warning('Iwara', 'WebView fetch failed: ${error.runtimeType}');
      return IwaraBrowserResult(
          body: null, challenge: sawChallenge && !cancelled);
    } finally {
      poll?.cancel();
      deadline?.cancel();
      // Do not await whenCancel here: when the request is not cancelled that
      // future never completes and the whole fetch would hang forever.
      try {
        await browser.dispose();
      } catch (_) {
        // The platform view may already be gone.
      }
      if (cancelToken?.isCancelled == true) cancelled = true;
    }
  }
}

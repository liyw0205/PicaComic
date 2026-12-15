import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/hanime/hanime_network.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'package:pica_comic/network/hanime/parser.dart';
import 'package:pica_comic/pages/webview.dart';

Future<void> openHanimeLogin(BuildContext context) async {
  final source = ComicSource.find(hanimeKey);
  final navigator = App.navigatorKey.currentState ?? Navigator.of(context);
  if (source == null) return;
  final epoch = source.requestEpoch.value;
  final origin = Uri.parse('$hanimeBaseUrl/');
  final userAgent = await savedCloudflareUserAgent(origin);
  if (!identical(ComicSource.find(hanimeKey), source) ||
      source.requestEpoch.value != epoch) {
    return;
  }
  final accountRevision = HanimeNetwork.beginAccountSessionChange();
  if (accountRevision == null) return;
  final verifiedPageScript = cloudflareVerificationScript(origin);
  Timer? poll;
  InAppWebViewController? activeController;
  var checking = false;
  var completed = false;
  var sessionSaved = false;
  late final AppPageRoute<void> route;
  bool isCurrent() =>
      route.isActive &&
      HanimeNetwork.accountSessionRevision == accountRevision &&
      identical(ComicSource.find(hanimeKey), source) &&
      source.requestEpoch.value == epoch;

  Future<void> probe(InAppWebViewController controller) async {
    bool current() => isCurrent() && identical(activeController, controller);
    if (checking || completed || !current()) {
      return;
    }
    checking = true;
    try {
      final url = Uri.tryParse(
          (await controller.getUrl().timeout(const Duration(seconds: 3)))
                  ?.toString() ??
              '');
      if (url?.origin != origin.origin || !current()) return;
      final verified = await controller
          .evaluateJavascript(source: verifiedPageScript)
          .timeout(const Duration(seconds: 3));
      if (!isCloudflareVerificationResult(verified) || !current()) return;
      final raw = await controller
          .evaluateJavascript(
            source: 'JSON.stringify(document.documentElement.outerHTML)',
          )
          .timeout(const Duration(seconds: 3));
      var html = raw?.toString() ?? '';
      for (var attempt = 0; attempt < 2 && html.startsWith('"'); attempt++) {
        try {
          html = jsonDecode(html) as String;
        } on FormatException {
          break;
        }
      }
      final userId = HanimeParser.accountId(html);
      if (!current() || sessionSaved && userId == null) return;
      final cookies = await controller
          .getHttpCookies(origin.toString())
          .timeout(const Duration(seconds: 3));
      final userAgent =
          await controller.getUA().timeout(const Duration(seconds: 3));
      if (cookies.isEmpty ||
          userAgent?.trim().isNotEmpty != true ||
          !current()) {
        return;
      }
      final jar = SingleInstanceCookieJar.instance;
      if (jar == null) return;
      // CF clearance and Laravel session cookies must retain their browser UA.
      await saveCloudflareUserAgent(origin, userAgent!);
      if (!current()) return;
      jar.saveVerifiedCookies(origin, cookies,
          replaceNames: cookies
              .where((cookie) => cookie.value.isNotEmpty)
              .map((cookie) => cookie.name)
              .toSet());
      if (jar.loadForRequest(origin).isEmpty) return;
      sessionSaved = true;
      if (userId == null) return;
      source.data['account'] = userId;
      await source.saveData();
      if (!current()) return;
      HanimeNetwork.accountChanges.value++;
      completed = true;
      poll?.cancel();
      App.closeRoute(route);
    } catch (error) {
      // Navigation and CF checks can invalidate a probe while it is running.
      Log.warning(
          'Hanime', 'Login session capture failed: ${error.runtimeType}');
    } finally {
      checking = false;
    }
  }

  route = AppPageRoute<void>(
    builder: (_) => AppWebview(
      singlePage: true,
      pageTitle: 'Hanime 登录',
      initialUrl: '$hanimeBaseUrl/login',
      userAgent: userAgent,
      // Keep native navigation so login redirects and CF challenge requests
      // do not get cancelled and replayed by asynchronous URL interception.
      onStarted: (controller) {
        activeController = controller;
        sessionSaved = false;
        poll?.cancel();
        poll = Timer.periodic(
            const Duration(seconds: 1), (_) => unawaited(probe(controller)));
      },
      onLoadStop: (controller) => unawaited(probe(controller)),
      onTitleChange: (_, controller) => unawaited(probe(controller)),
      onClose: () => poll?.cancel(),
    ),
  );
  try {
    await navigator.push(route);
  } finally {
    poll?.cancel();
    HanimeNetwork.endAccountSessionChange(accountRevision);
  }
}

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
import 'package:pica_comic/network/rule34video/models.dart';
import 'package:pica_comic/network/rule34video/parser.dart';
import 'package:pica_comic/network/rule34video/rule34video_network.dart';
import 'package:pica_comic/pages/webview.dart';

Future<void> openRule34VideoLogin(BuildContext context) async {
  final source = ComicSource.find(rule34videoKey);
  final navigator = App.navigatorKey.currentState ?? Navigator.of(context);
  if (source == null) return;
  final epoch = source.requestEpoch.value;
  final origin = Uri.parse('${R34Parser.baseUrl}/');
  final userAgent = await savedCloudflareUserAgent(origin);
  if (!identical(ComicSource.find(rule34videoKey), source) ||
      source.requestEpoch.value != epoch) {
    return;
  }
  final accountRevision = Rule34VideoNetwork.beginAccountSessionChange();
  if (accountRevision == null) return;
  Timer? poll;
  InAppWebViewController? activeController;
  var checking = false;
  var completed = false;
  late final AppPageRoute<void> route;

  bool isCurrent() =>
      route.isActive &&
      Rule34VideoNetwork.accountSessionRevision == accountRevision &&
      identical(ComicSource.find(rule34videoKey), source) &&
      source.requestEpoch.value == epoch;

  Future<void> probe(InAppWebViewController controller) async {
    bool current() => isCurrent() && identical(activeController, controller);
    if (checking || completed || !current()) return;
    checking = true;
    try {
      final url = Uri.tryParse(
          (await controller.getUrl().timeout(const Duration(seconds: 3)))
                  ?.toString() ??
              '');
      if (url?.origin != origin.origin || !current()) return;
      final raw = await controller
          .evaluateJavascript(
              source: 'JSON.stringify(document.documentElement.outerHTML)')
          .timeout(const Duration(seconds: 3));
      var page = raw?.toString() ?? '';
      for (var attempt = 0; attempt < 2 && page.startsWith('"'); attempt++) {
        try {
          page = jsonDecode(page) as String;
        } on FormatException {
          break;
        }
      }
      final userId = R34Parser.userId(page);
      if (userId == null || !current()) return;

      final cookies = await controller
          .getHttpCookies(origin.toString())
          .timeout(const Duration(seconds: 3));
      final browserCookies = cookies.where((cookie) {
        var domain = cookie.domain?.toLowerCase();
        if (domain?.startsWith('.') == true) domain = domain!.substring(1);
        return (domain == null || domain == origin.host) &&
            cookie.value.isNotEmpty;
      }).toList();
      final browserUserAgent =
          await controller.getUA().timeout(const Duration(seconds: 3));
      final jar = SingleInstanceCookieJar.instance;
      final hasAccountCookie = browserCookies.any((cookie) =>
          !const {'cf_clearance', '__cf_bm', '_cfuvid'}.contains(cookie.name));
      if (browserCookies.isEmpty ||
          !hasAccountCookie ||
          browserUserAgent?.trim().isNotEmpty != true ||
          jar == null ||
          !current()) {
        return;
      }

      await saveCloudflareUserAgent(origin, browserUserAgent!);
      if (!current()) return;
      jar.saveVerifiedCookies(origin, browserCookies,
          replaceNames: browserCookies.map((cookie) => cookie.name).toSet());
      if (jar.loadForRequest(origin).isEmpty) return;
      source.data['account'] = userId;
      await source.saveData();
      if (!current()) return;
      Rule34VideoNetwork.accountChanges.value++;
      completed = true;
      poll?.cancel();
      App.closeRoute(route);
    } catch (error) {
      Log.warning('Rule34Video',
          'Browser login session capture failed: ${error.runtimeType}');
    } finally {
      checking = false;
    }
  }

  route = AppPageRoute<void>(
    builder: (_) => AppWebview(
      singlePage: true,
      pageTitle: 'Rule34Video 登录',
      initialUrl: '${R34Parser.baseUrl}/login/',
      userAgent: userAgent,
      onStarted: (controller) {
        activeController = controller;
        poll?.cancel();
        poll = Timer.periodic(
            const Duration(seconds: 2), (_) => unawaited(probe(controller)));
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
    Rule34VideoNetwork.endAccountSessionChange(accountRevision);
  }
}
